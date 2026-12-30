-- ============================================================================
-- 202612300010: jar reserved when order is created + add 20 filled jars
-- ============================================================================
-- User direction (2026-12-30): "jar should reserve when order is created",
-- "add 20 filled jar in records". Delivered orders' reservations are ignored.
--
-- Verified live state before this migration:
--   * jar_location_balances rows: company/null 20L filled = 149,
--     employee/<Kiran uuid> 20L filled = 0, customer/20 filled = 1,
--     company 5L filled = 0.
--   * Location vocabulary differs per table (verified live):
--     jar_movements from/to types = company, supplier, employee, customer,
--     refill_station, vehicle (company id is null); movement types =
--     opening, refill, delivery, empty_return, transfer, adjustment;
--     empty/filled_delta >= 0, quantity > 0.
--     inventory_reservations source types = warehouse, employee, vehicle,
--     customer, supplier, refill_station (no 'company'), so the reservation
--     source label stays warehouse/company while movements/balances use
--     company/null for the same pool.
--   * Delivery-create bypasses assign_order, so no reservation was made at
--     create time.
--   * private.mark_order_delivered source is employee/<rider uuid>
--     (company/null when unassigned); it checks that balance, inserts
--     jar_movements delivery source->customer and empty_return
--     customer->source, updates delivered + commission
--     (calculate_delivery_commission(floor, lift)), and marks reservations
--     'fulfilled'. Its body is NOT in this repo (live-only), so it is
--     preserved untouched below: it is renamed to
--     mark_order_delivered_legacy_202612300010 and wrapped. The wrapper
--     pre-funds the rider employee balance from company/null inside the
--     same transaction, so the legacy body deducts rider -> customer and
--     the net effect is company -qty.
--     If the legacy body raises, the pre-funding rolls back with it.
--
--     jar_location_balances is a VIEW over jar_movements (verified live):
--     balance = sum(to-location +quantity, from-location -quantity) grouped
--     by location_type/location_id/jar_type/jar_condition. It cannot be
--     inserted into, updated, or locked FOR UPDATE.
--     Balances therefore change ONLY through jar_movements inserts, and
--     concurrent reservation checks are serialised with a transaction
--     advisory lock keyed by jar_type instead of a row lock.
--
-- Idempotent: re-running does not add the 20 jars again (movement marker),
-- does not duplicate reservations, and does not rename the wrapper.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1) Add 20 filled 20L jars to company/null, exactly once.
--    jar_location_balances is a view over jar_movements, so the opening
--    adjustment movement (to company/null, quantity 20,
--    filled_delta +20) is the only write needed; the view balance rises
--    by 20 automatically. movement_type is constrained live to
--    opening/refill/delivery/empty_return/transfer/adjustment,
--    so this uses 'adjustment'; re-runs are a no-op when an
--    identical adjustment row already exists (see marker check below).
-- ----------------------------------------------------------------------------
do $$
begin
  if exists (
    select 1 from public.jar_movements
    where movement_type = 'adjustment'
      and jar_type = '20L' and jar_condition = 'filled'
      and quantity = 20 and filled_delta = 20
      and to_location_type = 'company' and to_location_id is null
  ) then
    raise notice '202612300010: 20 filled jars already added, skipping';
    return;
  end if;

  insert into public.jar_movements
    (movement_type, jar_type, jar_condition, quantity, empty_delta, filled_delta,
     from_location_type, from_location_id, to_location_type, to_location_id,
     created_by)
  values
    ('adjustment', '20L', 'filled', 20, 0, 20,
     null, null, 'company', null,
     auth.uid());
end $$;

-- ----------------------------------------------------------------------------
-- 2) Reserve filled jars on order creation, for every order path
--    (delivery create, POS, public, admin): AFTER INSERT on order_items.
--    Available = company/null filled balance - active reservations
--    (reservation source label warehouse/company).
--    Insufficient stock raises, rolling back the whole order creation, and
--    the create screens already show the RPC error message verbatim.
--    Each order item gets its own reservation (order_item_id FK).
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

  -- jar_location_balances is a view (no row lock possible): serialise
  -- concurrent creates for this jar_type with a transaction advisory lock
  -- so they cannot over-reserve against the same view balance.
  perform pg_advisory_xact_lock(hashtext('jar_reserve:' || v_jar_type));

  select b.balance into v_balance
  from public.jar_location_balances b
  where b.location_type = 'company' and b.location_id is null
    and b.jar_type = v_jar_type and b.jar_condition = 'filled';
  v_balance := coalesce(v_balance, 0);

  select coalesce(sum(r.quantity), 0)::integer into v_reserved_others
  from public.inventory_reservations r
  where r.status = 'reserved'
    and r.jar_type = v_jar_type
    and r.source_location_type = 'warehouse'
    and r.source_location_id = 'company'
    and r.order_item_id is distinct from new.order_item_id;

  select coalesce(sum(r.quantity), 0)::integer into v_existing
  from public.inventory_reservations r
  where r.status = 'reserved'
    and r.jar_type = v_jar_type
    and r.source_location_type = 'warehouse'
    and r.source_location_id = 'company'
    and r.order_item_id = new.order_item_id;

  v_new_total := v_existing + new.quantity;

  if v_balance - v_reserved_others < v_new_total then
    raise exception 'Insufficient filled % jars. Available: %',
      v_jar_type,
      greatest(v_balance - v_reserved_others - v_existing, 0);
  end if;

  if v_existing > 0 then
    update public.inventory_reservations
    set quantity = v_new_total
    where order_item_id = new.order_item_id
      and jar_type = v_jar_type
      and status = 'reserved'
      and source_location_type = 'warehouse'
      and source_location_id = 'company';
  else
    insert into public.inventory_reservations
      (order_id, order_item_id, jar_type, quantity, source_location_type,
       source_location_id, status)
    values
      (new.order_id, new.order_item_id, v_jar_type, new.quantity,
       'warehouse', 'company', 'reserved');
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
    update public.inventory_reservations
    set status = 'released'
    where order_id = new.order_id and status = 'reserved';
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
--    it. The wrapper transfers the reserved filled jars (one jar_movements
--    'transfer' row, since balances are a view over movements) from
--    company/null (reservation source label warehouse/company) to the
--    rider's employee location,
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
  v_mov_source_type text;
  v_mov_source_id text;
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
    if r.source_type = 'employee' and r.source_id = v_rider then
      continue; -- already in the rider balance the legacy body checks
    end if;

    -- Map reservation source vocabulary to jar_movements/balance
    -- vocabulary: warehouse/company label = company/null pool.
    if r.source_type = 'warehouse' then
      v_mov_source_type := 'company';
      v_mov_source_id := null;
    else
      v_mov_source_type := r.source_type;
      v_mov_source_id := r.source_id;
    end if;

    -- Same advisory lock as the reserve trigger: the balances view cannot
    -- be row-locked, so serialise balance reads/transfers per jar_type.
    perform pg_advisory_xact_lock(hashtext('jar_reserve:' || r.jar_type));

    select b.balance into v_rider_balance
    from public.jar_location_balances b
    where b.location_type = 'employee' and b.location_id = v_rider
      and b.jar_type = r.jar_type and b.jar_condition = 'filled';
    v_rider_balance := coalesce(v_rider_balance, 0);

    v_shortfall := r.quantity - v_rider_balance;
    if v_shortfall <= 0 then
      continue;
    end if;

    select b.balance into v_source_balance
    from public.jar_location_balances b
    where b.location_type = v_mov_source_type
      and b.location_id is not distinct from v_mov_source_id
      and b.jar_type = r.jar_type and b.jar_condition = 'filled';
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

    -- Balances are a view over jar_movements: one transfer movement moves
    -- the shortfall source -> rider (view: from -quantity, to +quantity).
    -- filled_delta stays 0: no jars are created or filled, only relocated.
    insert into public.jar_movements
      (movement_type, jar_type, jar_condition, quantity, empty_delta,
       filled_delta, from_location_type, from_location_id,
       to_location_type, to_location_id, order_id, created_by)
    values
      ('transfer', r.jar_type, 'filled', v_shortfall, 0,
       0, v_mov_source_type, v_mov_source_id,
       'employee', v_rider, p_order_id, auth.uid());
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
    select o.order_id, oi.order_item_id, p.jar_type,
           oi.quantity::integer as qty
    from public.orders o
    join public.order_items oi on oi.order_id = o.order_id
    join public.products p on p.product_id = oi.product_id
    where o.order_status not in ('delivered', 'cancelled', 'refunded')
      and p.jar_type is not null and trim(p.jar_type) <> ''
      and oi.quantity > 0
    order by o.order_id, oi.order_item_id
  loop
    select coalesce(sum(ir.quantity), 0)::integer into v_existing
    from public.inventory_reservations ir
    where ir.order_item_id = r.order_item_id and ir.jar_type = r.jar_type
      and ir.status = 'reserved'
      and ir.source_location_type = 'warehouse'
      and ir.source_location_id = 'company';

    v_needed := r.qty - v_existing;
    if v_needed <= 0 then
      continue;
    end if;

    perform pg_advisory_xact_lock(hashtext('jar_reserve:' || r.jar_type));

    select b.balance into v_balance
    from public.jar_location_balances b
    where b.location_type = 'company' and b.location_id is null
      and b.jar_type = r.jar_type and b.jar_condition = 'filled';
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
      set quantity = quantity + v_needed
      where order_item_id = r.order_item_id and jar_type = r.jar_type
        and status = 'reserved'
        and source_location_type = 'warehouse'
        and source_location_id = 'company';
    else
      insert into public.inventory_reservations
        (order_id, order_item_id, jar_type, quantity, source_location_type,
         source_location_id, status)
      values
        (r.order_id, r.order_item_id, r.jar_type, v_needed,
         'warehouse', 'company', 'reserved');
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
