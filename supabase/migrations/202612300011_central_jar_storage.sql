-- ============================================================================
-- 202612300011: central jar storage only (warehouse/company pool)
-- ============================================================================
-- User direction (2026-12-30): "for jar keep storage central means only
-- warehouse dont keep anything such as jar with delivery person".
--
-- State before: migration 010 applied; company/null 20L filled = 169,
-- employee/<Kiran> filled = 0; reserve-on-create trigger already reserves
-- against the company pool; private.mark_order_delivered is the 010 wrapper
-- pre-funding the rider balance (order 64 still failed Available: 0 because
-- it has no reservation row and the wrapper only funds reserved quantity
-- paths that exist).
--
-- This migration replaces the wrapper with a central-storage body:
--   * source is ALWAYS company/null, regardless of assigned rider;
--   * no employee jar balance is read, written, or transferred to;
--   * delivery movement company/null -> customer;
--   * empty_return movement customer -> company/null;
--   * commission, delivered update and reservation fulfilment unchanged
--     from the verified legacy body.
-- It also backfills reservations for all active orders lacking one.
-- No jars are added here (the +20 from 010 is not repeated).
-- Idempotent: re-running redefines the same function and backfill is a
-- no-op once reservations exist.
-- ============================================================================

begin;

-- ----------------------------------------------------------------------------
-- 1) Central mark_order_delivered: identical to the verified legacy body
--    except the source is always the central company/null pool and the
--    availability check subtracts other orders' active reservations.
-- ----------------------------------------------------------------------------
create or replace function private.mark_order_delivered(p_order_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order public.orders%rowtype;
  v_floor integer := 0;
  v_lift boolean := false;
  v_commission numeric := 0;
  item record;
  v_available integer;
  v_balance integer;
  v_reserved_others integer;
begin
  select * into v_order
  from public.orders
  where order_id = p_order_id
  for update;

  if not found then
    raise exception 'Order not found';
  end if;

  if v_order.order_status = 'delivered' then
    return;
  end if;

  if v_order.order_status not in ('assigned', 'out_for_delivery') then
    raise exception 'Order cannot be completed before delivery';
  end if;

  for item in
    select oi.order_item_id, oi.quantity, oi.empty_jars_returned, p.jar_type
    from public.order_items oi
    join public.products p on p.product_id = oi.product_id
    where oi.order_id = p_order_id
  loop
    if item.jar_type is not null and trim(item.jar_type) <> ''
       and item.quantity > 0 then
      -- Central pool only. Serialise against concurrent creates/deliveries
      -- for this jar_type (balances are a view, no row lock possible).
      perform pg_advisory_xact_lock(hashtext('jar_reserve:' || item.jar_type));

      select b.balance into v_balance
      from public.jar_location_balances b
      where b.location_type = 'company' and b.location_id is null
        and b.jar_type = item.jar_type and b.jar_condition = 'filled';
      v_balance := coalesce(v_balance, 0);

      select coalesce(sum(r.quantity), 0)::integer into v_reserved_others
      from public.inventory_reservations r
      where r.status = 'reserved'
        and r.jar_type = item.jar_type
        and r.order_id <> p_order_id;

      v_available := v_balance - v_reserved_others;

      if v_available < item.quantity then
        raise exception 'Insufficient filled % jars at delivery source. Available: %',
          item.jar_type, greatest(v_available, 0);
      end if;

      insert into public.jar_movements
        (movement_type, jar_type, jar_condition, quantity, empty_delta,
         filled_delta, from_location_type, from_location_id,
         to_location_type, to_location_id, order_id, customer_id,
         employee_id, created_by)
      values
        ('delivery', item.jar_type, 'filled', item.quantity, 0,
         item.quantity, 'company', null,
         'customer', v_order.customer_id::text, p_order_id,
         v_order.customer_id, v_order.assigned_delivery_person, auth.uid());
    end if;

    if item.jar_type is not null and trim(item.jar_type) <> ''
       and coalesce(item.empty_jars_returned, 0) > 0 then
      insert into public.jar_movements
        (movement_type, jar_type, jar_condition, quantity, empty_delta,
         filled_delta, from_location_type, from_location_id,
         to_location_type, to_location_id, order_id, customer_id,
         employee_id, created_by)
      values
        ('empty_return', item.jar_type, 'empty', item.empty_jars_returned,
         item.empty_jars_returned, 0, 'customer',
         v_order.customer_id::text, 'company', null, p_order_id,
         v_order.customer_id, v_order.assigned_delivery_person, auth.uid());
    end if;
  end loop;

  select coalesce(ca.floor_number, 0), coalesce(ca.lift_available, false)
    into v_floor, v_lift
  from public.customer_addresses ca
  where ca.address_id = v_order.address_id;

  v_commission := public.calculate_delivery_commission(v_floor, v_lift);

  update public.orders
  set order_status = 'delivered',
      delivered_at = now(),
      delivery_commission_amount = v_commission,
      commission_status = case when v_commission > 0
                               then 'pending' else 'not_earned' end,
      updated_at = now()
  where order_id = p_order_id;

  update public.inventory_reservations
  set status = 'fulfilled'
  where order_id = p_order_id and status = 'reserved';
end;
$$;

revoke execute on function private.mark_order_delivered(bigint)
  from public, anon, authenticated;

-- ----------------------------------------------------------------------------
-- 2) Backfill reservations for ALL active orders lacking one, per order
--    item, against the central company/null pool. Insufficient stock skips
--    that item with a notice instead of failing the migration.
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
      and ir.status = 'reserved';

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
    where ir.status = 'reserved' and ir.jar_type = r.jar_type;

    if v_balance - v_reserved < v_needed then
      raise notice '202612300011: skipping backfill order % % x% (available %)',
        r.order_id, r.jar_type, v_needed,
        greatest(v_balance - v_reserved, 0);
      continue;
    end if;

    if v_existing > 0 then
      update public.inventory_reservations
      set quantity = quantity + v_needed
      where order_item_id = r.order_item_id and jar_type = r.jar_type
        and status = 'reserved';
    else
      insert into public.inventory_reservations
        (order_id, order_item_id, jar_type, quantity, status)
      values
        (r.order_id, r.order_item_id, r.jar_type, v_needed, 'reserved');
    end if;
  end loop;
end $$;

commit;

notify pgrst, 'reload schema';
