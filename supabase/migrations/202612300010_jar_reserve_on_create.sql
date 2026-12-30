-- ============================================================================
-- 202612300010: jar reserved when order is created + add 20 filled jars
-- ============================================================================
-- User direction (2026-12-30): "jar should reserve when order is created",
-- "add 20 filled jar in records". Delivered orders' reservations are ignored.
--
-- Verified live state before this migration:
--   * jar_location_balances warehouse/company 20L filled = 149;
--     employee filled = 0; no delivery_person balance rows.
--   * private.assign_order (admin) checks warehouse/company filled and
--     inserts inventory_reservations (warehouse/company, 'reserved') without
--     deducting balance. Delivery-create bypasses assign_order, so no
--     reservation was made at create time.
--   * private.mark_order_delivered checks source delivery_person/<rider uuid>
--     (no such balance row -> "Insufficient filled ... Available: 0"), then
--     inserts jar_movements delivery/empty_return, updates delivered +
--     commission, and marks reservations 'fulfilled'. Its body is NOT in
--     this repo (live-only), so it is preserved untouched below: it is
--     renamed to mark_order_delivered_legacy_202612300010 and wrapped.
--     The wrapper pre-funds the rider balance from the reservation source
--     (warehouse/company) inside the same transaction, so the legacy body
--     deducts rider -> customer and the net effect is warehouse -qty.
--     If the legacy body raises, the pre-funding rolls back with it.
--
-- Idempotent: re-running does not add the 20 jars again (movement marker),
-- does not duplicate reservations, and does not rename the wrapper.
-- ============================================================================

begin;

-- Live fix (apply attempt 2026-12-30 rolled back): inserting the marker
-- jar_movements row fired a live balance-maintenance trigger that updates
-- jar_location_balances.updated_at, but that column does not exist live
-- (ERROR: column "updated_at" of relation "jar_location_balances" does not
-- exist). This file itself never sets updated_at on jar_location_balances.
-- Adding the column idempotently lets the existing live trigger work
-- unchanged; inventory_reservations already has updated_at and
-- jar_movements has none (none is referenced for it here).
alter table public.jar_location_balances
  add column if not exists updated_at timestamptz not null default now();

-- ----------------------------------------------------------------------------
-- 1) Add 20 filled 20L jars to warehouse/company, exactly once.
--    Balance is read before/after the marker movement insert so that if a
--    jar_movements trigger maintains jar_location_balances, the 20 is not
--    counted twice; if no trigger does, the balance is raised manually.
-- ----------------------------------------------------------------------------
do $$
declare
  v_before integer;
  v_after integer;
begin
  if exists (
    select 1 from public.jar_movements
    where movement_type = 'opening_adjustment'
      and notes = '202612300010 add 20 filled jars'
  ) then
    raise notice '202612300010: 20 filled jars already added, skipping';
    return;
  end if;

  select balance into v_before
  from public.jar_location_balances
  where location_type = 'warehouse' and location_id = 'company'
    and jar_type = '20L' and jar_condition = 'filled'
  for update;

  if not found then
    insert into public.jar_location_balances
      (location_type, location_id, jar_type, jar_condition, balance)
    values ('warehouse', 'company', '20L', 'filled', 0);
    v_before := 0;
  end if;

  insert into public.jar_movements
    (movement_type, jar_type, jar_condition, quantity, empty_delta, filled_delta,
     from_location_type, from_location_id, to_location_type, to_location_id,
     created_by, notes)
  values
    ('opening_adjustment', '20L', 'filled', 20, 0, 20,
     null, null, 'warehouse', 'company',
     auth.uid(), '202612300010 add 20 filled jars');

  select balance into v_after
  from public.jar_location_balances
  where location_type = 'warehouse' and location_id = 'company'
    and jar_type = '20L' and jar_condition = 'filled';

  if v_after = v_before then
    update public.jar_location_balances
    set balance = balance + 20
    where location_type = 'warehouse' and location_id = 'company'
      and jar_type = '20L' and jar_condition = 'filled';
  elsif v_after = v_before + 20 then
    null; -- a jar_movements trigger already maintained the balance
  else
    raise exception '202612300010: unexpected warehouse 20L filled balance change % -> %',
      v_before, v_after;
  end if;
end $$;

-- ----------------------------------------------------------------------------
-- 2) Reserve filled jars on order creation, for every order path
--    (delivery create, POS, public, admin): AFTER INSERT on order_items.
--    Available = warehouse/company filled balance - active reservations.
--    Insufficient stock raises, rolling back the whole order creation, and
--    the create screens already show the RPC error message verbatim.
--    Multi-item orders aggregate into one reservation per order + jar_type.
-- ----------------------------------------------------------------------------
create or replace function private.reserve_jars_on_order_item_insert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jar_type text;
  v_status text;
  v_balance integer;
  v_reserved_others integer;
  v_existing integer;
  v_new_total integer;
begin
  if new.quantity is null or new.quantity <= 0 then
    return new;
  end if;

  select p.jar_type into v_jar_type
  from public.products p
  where p.product_id = new.product_id;

  if v_jar_type is null or trim(v_jar_type) = '' then
    return new; -- non-jar product, nothing to reserve
  end if;

  select o.order_status into v_status
  from public.orders o
  where o.order_id = new.order_id;

  if v_status is null or v_status in ('delivered', 'cancelled', 'refunded') then
    return new;
  end if;

  -- Lock the stock row so concurrent creates cannot over-reserve.
  select b.balance into v_balance
  from public.jar_location_balances b
  where b.location_type = 'warehouse' and b.location_id = 'company'
    and b.jar_type = v_jar_type and b.jar_condition = 'filled'
  for update;
  v_balance := coalesce(v_balance, 0);

  select coalesce(sum(r.quantity), 0)::integer into v_reserved_others
  from public.inventory_reservations r
  where r.status = 'reserved'
    and r.jar_type = v_jar_type
    and r.source_location_type = 'warehouse'
    and r.source_location_id = 'company'
    and r.order_id <> new.order_id;

  select coalesce(sum(r.quantity), 0)::integer into v_existing
  from public.inventory_reservations r
  where r.status = 'reserved'
    and r.jar_type = v_jar_type
    and r.source_location_type = 'warehouse'
    and r.source_location_id = 'company'
    and r.order_id = new.order_id;

  v_new_total := v_existing + new.quantity;

  if v_balance - v_reserved_others < v_new_total then
    raise exception 'Insufficient filled % jars. Available: %',
      v_jar_type,
      greatest(v_balance - v_reserved_others - v_existing, 0);
  end if;

  if v_existing > 0 then
    update public.inventory_reservations
    set quantity = v_new_total, updated_at = now()
    where order_id = new.order_id
      and jar_type = v_jar_type
      and status = 'reserved'
      and source_location_type = 'warehouse'
      and source_location_id = 'company';
  else
    insert into public.inventory_reservations
      (order_id, jar_type, quantity, source_location_type, source_location_id,
       status, reserved_by, reserved_at, updated_at)
    values
      (new.order_id, v_jar_type, new.quantity, 'warehouse', 'company',
       'reserved', auth.uid(), now(), now());
  end if;

  return new;
end;
$$;

drop trigger if exists trg_reserve_jars_on_order_item_insert on public.order_items;
create trigger trg_reserve_jars_on_order_item_insert
  after insert on public.order_items
  for each row execute function private.reserve_jars_on_order_item_insert();

-- Release the reservation when an order is cancelled/refunded.
create or replace function private.release_jar_reservations_on_cancel()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.order_status in ('cancelled', 'refunded')
     and coalesce(old.order_status, '') not in ('cancelled', 'refunded') then
    begin
      update public.inventory_reservations
      set status = 'released', updated_at = now()
      where order_id = new.order_id and status = 'reserved';
    exception when check_violation then
      -- 'released' not in the status check constraint: use 'cancelled'.
      update public.inventory_reservations
      set status = 'cancelled', updated_at = now()
      where order_id = new.order_id and status = 'reserved';
    end;
  end if;
  return new;
end;
$$;

drop trigger if exists trg_release_jar_reservations_on_cancel on public.orders;
create trigger trg_release_jar_reservations_on_cancel
  after update of order_status on public.orders
  for each row execute function private.release_jar_reservations_on_cancel();

-- ----------------------------------------------------------------------------
-- 3) Fix the delivered source mismatch without touching the live-only body:
--    rename private.mark_order_delivered to the legacy name (once) and wrap
--    it. The wrapper moves the reserved filled jars from the reservation
--    source (warehouse/company) into the rider's delivery_person balance,
--    then calls the legacy body, which deducts rider -> customer, records
--    movements/empty return/commission and fulfils the reservation.
-- ----------------------------------------------------------------------------
do $$
begin
  if exists (
       select 1 from pg_proc p
       join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'private' and p.proname = 'mark_order_delivered'
         and p.proargtypes::text =
             (select oid::text from pg_type where typname = 'int8')
     )
     and not exists (
       select 1 from pg_proc p
       join pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'private'
         and p.proname = 'mark_order_delivered_legacy_202612300010'
     ) then
    alter function private.mark_order_delivered(bigint)
      rename to mark_order_delivered_legacy_202612300010;
  end if;

  if not exists (
    select 1 from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'private'
      and p.proname = 'mark_order_delivered_legacy_202612300010'
  ) then
    raise exception '202612300010: private.mark_order_delivered(bigint) not found live; aborting so delivery completion is not broken';
  end if;
end $$;

create or replace function private.mark_order_delivered(p_order_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_rider text;
  r record;
  v_source_balance integer;
  v_rider_balance integer;
  v_reserved_others integer;
  v_shortfall integer;
begin
  select * into v_order
  from public.orders
  where order_id = p_order_id
  for update;

  if not found
     or v_order.order_status in ('delivered', 'cancelled', 'refunded')
     or v_order.assigned_delivery_person is null then
    -- Let the legacy body produce its own error / idempotent result.
    perform private.mark_order_delivered_legacy_202612300010(p_order_id);
    return;
  end if;

  v_rider := v_order.assigned_delivery_person::text;

  for r in
    select jar_type, quantity,
           coalesce(source_location_type, 'warehouse') as source_type,
           coalesce(source_location_id, 'company') as source_id
    from public.inventory_reservations
    where order_id = p_order_id and status = 'reserved'
    union all
    select p.jar_type, sum(oi.quantity)::integer, 'warehouse', 'company'
    from public.order_items oi
    join public.products p on p.product_id = oi.product_id
    where oi.order_id = p_order_id
      and p.jar_type is not null and trim(p.jar_type) <> ''
      and not exists (
        select 1 from public.inventory_reservations ir
        where ir.order_id = p_order_id and ir.status = 'reserved'
          and ir.jar_type = p.jar_type
      )
    group by p.jar_type
  loop
    if r.source_type = 'delivery_person' and r.source_id = v_rider then
      continue; -- already in the rider balance the legacy body checks
    end if;

    select b.balance into v_rider_balance
    from public.jar_location_balances b
    where b.location_type = 'delivery_person' and b.location_id = v_rider
      and b.jar_type = r.jar_type and b.jar_condition = 'filled'
    for update;
    v_rider_balance := coalesce(v_rider_balance, 0);

    v_shortfall := r.quantity - v_rider_balance;
    if v_shortfall <= 0 then
      continue;
    end if;

    select b.balance into v_source_balance
    from public.jar_location_balances b
    where b.location_type = r.source_type and b.location_id = r.source_id
      and b.jar_type = r.jar_type and b.jar_condition = 'filled'
    for update;
    v_source_balance := coalesce(v_source_balance, 0);

    select coalesce(sum(ir.quantity), 0)::integer into v_reserved_others
    from public.inventory_reservations ir
    where ir.status = 'reserved'
      and ir.jar_type = r.jar_type
      and ir.source_location_type = r.source_type
      and ir.source_location_id = r.source_id
      and ir.order_id <> p_order_id;

    if v_source_balance - v_reserved_others < v_shortfall then
      raise exception 'Insufficient filled % jars at delivery source. Available: %',
        r.jar_type,
        v_rider_balance + greatest(v_source_balance - v_reserved_others, 0);
    end if;

    update public.jar_location_balances
    set balance = balance - v_shortfall
    where location_type = r.source_type and location_id = r.source_id
      and jar_type = r.jar_type and jar_condition = 'filled';

    update public.jar_location_balances
    set balance = balance + v_shortfall
    where location_type = 'delivery_person' and location_id = v_rider
      and jar_type = r.jar_type and jar_condition = 'filled';
    if not found then
      insert into public.jar_location_balances
        (location_type, location_id, jar_type, jar_condition, balance)
      values ('delivery_person', v_rider, r.jar_type, 'filled', v_shortfall);
    end if;
  end loop;

  perform private.mark_order_delivered_legacy_202612300010(p_order_id);
end;
$$;

-- ----------------------------------------------------------------------------
-- 4) Backfill reservations for existing active orders that have none
--    (e.g. delivery-created orders 62/63/64/65). Delivered/cancelled orders
--    are ignored. If stock is short for an order it is skipped with a
--    notice instead of failing the migration.
-- ----------------------------------------------------------------------------
do $$
declare
  r record;
  v_balance integer;
  v_reserved integer;
  v_existing integer;
  v_needed integer;
begin
  for r in
    select o.order_id, p.jar_type, sum(oi.quantity)::integer as qty
    from public.orders o
    join public.order_items oi on oi.order_id = o.order_id
    join public.products p on p.product_id = oi.product_id
    where o.order_status not in ('delivered', 'cancelled', 'refunded')
      and p.jar_type is not null and trim(p.jar_type) <> ''
      and oi.quantity > 0
    group by o.order_id, p.jar_type
    order by o.order_id, p.jar_type
  loop
    select coalesce(sum(ir.quantity), 0)::integer into v_existing
    from public.inventory_reservations ir
    where ir.order_id = r.order_id and ir.jar_type = r.jar_type
      and ir.status = 'reserved'
      and ir.source_location_type = 'warehouse'
      and ir.source_location_id = 'company';

    v_needed := r.qty - v_existing;
    if v_needed <= 0 then
      continue;
    end if;

    select b.balance into v_balance
    from public.jar_location_balances b
    where b.location_type = 'warehouse' and b.location_id = 'company'
      and b.jar_type = r.jar_type and b.jar_condition = 'filled'
    for update;
    v_balance := coalesce(v_balance, 0);

    select coalesce(sum(ir.quantity), 0)::integer into v_reserved
    from public.inventory_reservations ir
    where ir.status = 'reserved' and ir.jar_type = r.jar_type
      and ir.source_location_type = 'warehouse'
      and ir.source_location_id = 'company';

    if v_balance - v_reserved < v_needed then
      raise notice '202612300010: skipping backfill order % % x% (available %)',
        r.order_id, r.jar_type, v_needed, greatest(v_balance - v_reserved, 0);
      continue;
    end if;

    if v_existing > 0 then
      update public.inventory_reservations
      set quantity = quantity + v_needed, updated_at = now()
      where order_id = r.order_id and jar_type = r.jar_type
        and status = 'reserved'
        and source_location_type = 'warehouse'
        and source_location_id = 'company';
    else
      insert into public.inventory_reservations
        (order_id, jar_type, quantity, source_location_type, source_location_id,
         status, reserved_by, reserved_at, updated_at)
      values
        (r.order_id, r.jar_type, v_needed, 'warehouse', 'company',
         'reserved', auth.uid(), now(), now());
    end if;
  end loop;
end $$;

-- ----------------------------------------------------------------------------
-- 5) Grants: trigger/wrapper functions are internal only.
-- ----------------------------------------------------------------------------
revoke execute on function private.reserve_jars_on_order_item_insert()
  from public, anon, authenticated;
revoke execute on function private.release_jar_reservations_on_cancel()
  from public, anon, authenticated;
revoke execute on function private.mark_order_delivered(bigint)
  from public, anon, authenticated;
revoke execute on function private.mark_order_delivered_legacy_202612300010(bigint)
  from public, anon, authenticated;

commit;

notify pgrst, 'reload schema';
