-- Assigned-status chain fix (Nitish, 2026-12-30).
--
-- Problem: delivery-created orders landed at order_status='confirmed'
-- with assigned_delivery_person set, but private.start_order_delivery
-- only updates where order_status='assigned' -> 'out_for_delivery'
-- (else it raises "Order must be assigned before dispatch") and
-- complete_delivery_order only accepts assigned/out_for_delivery.
-- So Confirm delivered on order 66 (confirmed + rider Kiran) failed
-- even though the rider was already assigned: once assigned,
-- delivery is already started, there is no separate Start step.
--
-- Fix: future delivery-created orders land at order_status='assigned'
-- when a rider is set. Bodies below are the repo bodies from
-- 202612290001 (confirm_assign_delivery_created_order) and
-- 202612300007 (create_delivery_order_confirmed) with only the
-- landed status changed confirmed -> assigned.
--
-- NO backfill of existing confirmed+assignee orders (e.g. 63-66):
-- the frontend aqEnsureDeliveryStarted chain moves those
-- confirmed -> assigned (same rider) -> out_for_delivery at Confirm
-- time. Backfilling here would fire delivery-push assigned events
-- for old orders in a burst; the frontend chain keeps exactly one
-- customer WhatsApp via the claim dedupe. Public/POS orders are
-- untouched: unassigned orders stay pending/confirmed as before,
-- and only the delivery-create path writes 'assigned' here.
-- Idempotent: safe to run more than once.

begin;

-- Same as 202612290001, landed status 'assigned' instead of 'confirmed'.
create or replace function public.confirm_assign_delivery_created_order(p_order_id bigint,p_employee_id uuid)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_status text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if not exists(select 1 from public.profiles where id=p_employee_id and is_active=true
   and lower(trim(coalesce(role,''))) in ('delivery_boy','delivery_staff')) then
   raise exception 'Selected delivery staff is not active'; end if;
 select order_status into v_status from public.orders where order_id=p_order_id for update;
 if v_status is null then raise exception 'Order not found'; end if;
 if v_status not in ('pending','confirmed','assigned') then
   raise exception 'Order cannot be confirmed/assigned in status %',v_status; end if;
 update public.orders set order_status='assigned',assigned_delivery_person=p_employee_id,updated_at=now()
  where order_id=p_order_id;
 return jsonb_build_object('ok',true,'order_id',p_order_id,'order_status','assigned','assigned_delivery_person',p_employee_id);
end; $$;
revoke all on function public.confirm_assign_delivery_created_order(bigint,uuid) from public,anon;
grant execute on function public.confirm_assign_delivery_created_order(bigint,uuid) to authenticated;

-- Same as 202612300007, returned order_status 'assigned' (the
-- confirm_assign call above now lands the row at 'assigned').
create or replace function public.create_delivery_order_confirmed(
  p_customer_name text,
  p_mobile text,
  p_full_address text,
  p_floor_number integer,
  p_lift_available boolean,
  p_items jsonb,
  p_notes text,
  p_discount numeric,
  p_deposit_quantity integer,
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
  v_order_id bigint;
begin
  v_result := public.create_delivery_order_with_deposit(
    p_customer_name := p_customer_name,
    p_mobile := p_mobile,
    p_full_address := p_full_address,
    p_floor_number := p_floor_number,
    p_lift_available := p_lift_available,
    p_items := p_items,
    p_notes := p_notes,
    p_discount := p_discount,
    p_deposit_quantity := p_deposit_quantity
  );
  v_order_id := nullif(v_result ->> 'order_id', '')::bigint;
  if v_order_id is null then
    raise exception 'Order was created but no order number was returned';
  end if;

  update public.orders
     set created_via = 'delivery_create'
   where order_id = v_order_id;

  perform public.confirm_assign_delivery_created_order(
    p_order_id := v_order_id,
    p_employee_id := p_employee_id
  );

  return v_result || jsonb_build_object(
    'order_id', v_order_id,
    'order_status', 'assigned',
    'assigned_delivery_person', p_employee_id,
    'created_via', 'delivery_create'
  );
end;
$$;
revoke all on function public.create_delivery_order_confirmed(
  text, text, text, integer, boolean, jsonb, text, numeric, integer, uuid)
  from public, anon;
grant execute on function public.create_delivery_order_confirmed(
  text, text, text, integer, boolean, jsonb, text, numeric, integer, uuid)
  to authenticated;

commit;
notify pgrst, 'reload schema';
