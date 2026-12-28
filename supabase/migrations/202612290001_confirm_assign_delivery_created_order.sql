-- Delivery-created orders: confirm directly + assign (Assign to me / chosen staff).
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
 update public.orders set order_status='confirmed',assigned_delivery_person=p_employee_id,updated_at=now()
  where order_id=p_order_id;
 return jsonb_build_object('ok',true,'order_id',p_order_id,'order_status','confirmed','assigned_delivery_person',p_employee_id);
end; $$;
revoke all on function public.confirm_assign_delivery_created_order(bigint,uuid) from public,anon;
grant execute on function public.confirm_assign_delivery_created_order(bigint,uuid) to authenticated;
notify pgrst,'reload schema';
