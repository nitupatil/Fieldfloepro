-- 202612300019: duplicate inventory_reservations on normal order save.
-- 018 made the order_items reserve trigger an upsert, yet saving still
-- hit inventory_reservations_order_item_id_key, so ANOTHER live path
-- inserts a reservation plainly after the trigger already reserved:
-- create_fieldflow_order / assign_order bodies are live-only (not in
-- repo) and predate the reserve-on-create trigger. Same for any
-- confirm/assign/public-order helper.
-- Fix every path at the table: BEFORE INSERT guard converts a second
-- insert for the same order_item_id into an exact update of the
-- existing row and skips the insert. No caller can duplicate, whatever
-- function/trigger/RPC it is. Quantity is set exact (never added),
-- status/order/jar_type follow the latest caller.
begin;

create or replace function private.dedupe_inventory_reservation_insert()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_existing bigint;
begin
  if new.order_item_id is null then return new; end if;
  -- Serialise concurrent inserts for this order_item (same txn re-enters).
  perform pg_advisory_xact_lock(hashtext('inv_res:'||new.order_item_id::text));
  select reservation_id into v_existing
  from public.inventory_reservations
  where order_item_id=new.order_item_id
  limit 1;
  if v_existing is not null then
    update public.inventory_reservations
       set order_id=coalesce(new.order_id,order_id),
           jar_type=coalesce(new.jar_type,jar_type),
           quantity=coalesce(new.quantity,quantity),
           status=coalesce(new.status,status)
     where reservation_id=v_existing;
    return null; -- skip duplicate insert, existing row already exact
  end if;
  return new;
end; $$;
revoke execute on function private.dedupe_inventory_reservation_insert() from public,anon,authenticated;

drop trigger if exists trg_dedupe_inventory_reservation_insert on public.inventory_reservations;
create trigger trg_dedupe_inventory_reservation_insert
  before insert on public.inventory_reservations
  for each row execute function private.dedupe_inventory_reservation_insert();

commit;
notify pgrst,'reload schema';

-- VERIFY 1: guard trigger present
select tg.tgname,p.proname from pg_trigger tg
join pg_class c on c.oid=tg.tgrelid join pg_namespace n on n.oid=c.relnamespace
join pg_proc p on p.oid=tg.tgfoid
where n.nspname='public' and c.relname='inventory_reservations' and not tg.tgisinternal;

-- VERIFY 2: culprit list - every live function inserting reservations,
-- and whether it already has ON CONFLICT (guard covers all regardless)
select n.nspname||'.'||p.proname as function_name,
       (p.prosrc ilike '%on conflict%') as has_on_conflict
from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','private')
  and p.prosrc ilike '%insert into%inventory_reservations%'
order by 1;
