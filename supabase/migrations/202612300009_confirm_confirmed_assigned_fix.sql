-- Confirm confirmed+assigned fix (Nitish, 2026-12-30).
--
-- Problem: order 66 is order_status='confirmed' with rider Kiran
-- assigned, but Confirm delivered still failed with "assign update
-- blocked (current status: confirmed)". Verified live: orders RLS
-- gives delivery staff SELECT on assigned orders only (no UPDATE),
-- and assign_delivery_order / assign_order_to_delivery do not
-- exist, so the frontend confirmed->assigned transition in
-- 73f834d cannot work for a delivery_boy. Once assigned, delivery
-- is already started; there is no separate Start step.
--
-- Fix (server-side, smallest change):
-- 1. private.start_order_delivery: identical live body except the
--    dispatch update also accepts order_status='confirmed' when
--    assigned_delivery_person is not null. Role/assignee auth and
--    the "Order must be assigned before dispatch" error for every
--    other state are unchanged.
-- 2. public.complete_delivery_order: identical body from repo
--    migration 202612240001 (jar cap/credit, excess-credit ledger,
--    payment_status recompute, private.mark_order_delivered,
--    jsonb return) except the status guard also accepts
--    'confirmed' when a rider is assigned. Confirmed WITHOUT an
--    assignee still raises. No payment_status='paid' check added.
-- Grants / security definer / search_path preserved.
-- Idempotent: safe to run more than once.

begin;

create or replace function private.start_order_delivery(p_order_id bigint)
returns void language plpgsql security definer set search_path=''
as $$
declare o public.orders%rowtype; v_role text;
begin
select role into v_role from public.profiles where id=auth.uid() and is_active=true;
select * into o from public.orders where order_id=p_order_id for update;
if not found then raise exception 'Order not found'; end if;
if v_role='admin' then null;
elsif v_role='delivery_boy' and o.assigned_delivery_person=auth.uid() then null;
else raise exception 'Not authorized for this order'; end if;
update public.orders set order_status='out_for_delivery',updated_at=now(),updated_by=auth.uid()
where order_id=p_order_id
  and assigned_delivery_person is not null
  and order_status in ('assigned','confirmed');
if not found then raise exception 'Order must be assigned before dispatch'; end if;
end;
$$;

create or replace function public.complete_delivery_order(p_order_id bigint,p_empty_jars_received integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_order public.orders%rowtype;
 v_filled integer:=0; v_hist_filled integer:=0; v_hist_returned integer:=0; v_max_empty integer:=0;
 v_rate numeric:=0; v_old_total numeric:=0; v_old_applied numeric:=0;
 v_new_credit numeric:=0; v_new_total numeric:=0; v_applied numeric:=0; v_excess numeric:=0;
 v_due numeric:=0; v_excess_ref text; v_excess_posted boolean:=false;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if p_order_id is null then raise exception 'Order is required'; end if;
 if p_empty_jars_received is null or p_empty_jars_received<0 then raise exception 'Empty jar collection cannot be negative'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 select * into v_order from public.orders where order_id=p_order_id for update;
 if not found then raise exception 'Order not found'; end if;
 if v_role='delivery_boy' and v_order.assigned_delivery_person is distinct from v_uid then raise exception 'Not assigned to this order'; end if;
 if v_order.order_status is null
    or v_order.order_status not in ('assigned','out_for_delivery','confirmed')
    or (v_order.order_status='confirmed' and v_order.assigned_delivery_person is null)
 then raise exception 'Order must be assigned or out for delivery'; end if;
 select coalesce(sum(oi.quantity),0)::integer into v_filled
 from public.order_items oi join public.products p on p.product_id=oi.product_id
 where oi.order_id=p_order_id and p.jar_type='20L';
 if p_empty_jars_received>0 and v_filled=0 then raise exception 'This order has no 20L jars for empty-jar collection'; end if;
 if v_order.customer_id is not null then
   select coalesce(sum(oi.quantity),0)::integer into v_hist_filled
   from public.orders o
   join public.order_items oi on oi.order_id=o.order_id
   join public.products p on p.product_id=oi.product_id
   where o.customer_id=v_order.customer_id and o.order_id<>p_order_id
     and o.order_status='delivered' and p.jar_type='20L';
   select coalesce(sum(coalesce(o.empty_jars_received,0)),0)::integer into v_hist_returned
   from public.orders o
   where o.customer_id=v_order.customer_id and o.order_id<>p_order_id
     and o.order_status='delivered';
 end if;
 v_max_empty:=greatest(0,v_filled+v_hist_filled-v_hist_returned);
 if p_empty_jars_received>v_max_empty then
   raise exception 'Empty jars received (%) exceed the jars this customer can hold (maximum %: % filled on this order + % previously delivered - % previously returned)',
     p_empty_jars_received,v_max_empty,v_filled,v_hist_filled,v_hist_returned;
 end if;
 select case when (s.setting_value->'inventory'->>'empty_jar_return_credit_per_jar') ~ '^[0-9]+(\.[0-9]+)?$'
             then (s.setting_value->'inventory'->>'empty_jar_return_credit_per_jar')::numeric else 0 end
   into v_rate from public.app_settings s where s.setting_key='extended_settings';
 v_rate:=greatest(0,coalesce(v_rate,0));
 v_old_total:=greatest(0,coalesce(v_order.total_amount,0));
 v_old_applied:=greatest(0,coalesce(v_order.jar_return_credit_applied,0));
 v_new_credit:=round(greatest(0,p_empty_jars_received-v_filled)*v_rate,2);
 v_new_total:=greatest(0,round(v_old_total-(v_new_credit-v_old_applied),2));
 v_applied:=least(v_new_credit,greatest(0,round(v_old_applied+(v_old_total-v_new_total),2)));
 v_excess:=greatest(0,round(v_new_credit-v_applied,2));
 v_due:=greatest(0,round(v_new_total-coalesce(v_order.amount_received,0),2));
 update public.order_items oi set empty_jars_received=0 from public.products p
 where oi.product_id=p.product_id and oi.order_id=p_order_id and p.jar_type='20L';
 if p_empty_jars_received>0 then
   update public.order_items oi set empty_jars_received=p_empty_jars_received
   from public.products p where p.product_id=oi.product_id and oi.order_id=p_order_id and p.jar_type='20L'
   and oi.order_item_id=(select min(oi2.order_item_id) from public.order_items oi2 join public.products p2 on p2.product_id=oi2.product_id where oi2.order_id=p_order_id and p2.jar_type='20L');
 end if;
 update public.orders set empty_jars_received=p_empty_jars_received,
   total_amount=v_new_total,
   jar_return_credit_amount=v_new_credit,
   jar_return_credit_applied=v_applied,
   payment_status=case when v_due<=0.009 then 'paid'
                       when coalesce(amount_received,0)>0 then 'partial'
                       else 'pending' end,
   updated_at=now()
 where order_id=p_order_id;
 if v_order.customer_id is not null then
   v_excess_ref:='Empty jar return credit · Order #'||p_order_id;
   delete from public.customer_account_entries
    where customer_id=v_order.customer_id and entry_type='adjustment_credit' and reference=v_excess_ref;
   if v_excess>0.009 then
     insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
     values(v_order.customer_id,now(),'adjustment_credit',0,v_excess,v_excess_ref,
       'Empty-jar return credit beyond the bill for order #'||p_order_id||' ('||p_empty_jars_received||' empty returned, '||v_filled||' filled delivered, rate '||v_rate||' per extra jar).',v_uid);
     v_excess_posted:=true;
   end if;
 end if;
 perform private.mark_order_delivered(p_order_id);
 return jsonb_build_object('ok',true,'order_id',p_order_id,'empty_jars_received',p_empty_jars_received,
   'filled_20l',v_filled,'max_empty_jars',v_max_empty,'jar_return_credit_rate',v_rate,
   'jar_return_credit_amount',v_new_credit,'jar_return_credit_applied',v_applied,
   'excess_credit',v_excess,'excess_credit_posted',v_excess_posted,
   'total_amount',v_new_total,'amount_received',coalesce(v_order.amount_received,0),
   'amount_due',v_due,'order_status','delivered');
end; $$;

revoke all on function public.complete_delivery_order(bigint,integer) from public,anon;
grant execute on function public.complete_delivery_order(bigint,integer) to authenticated;

commit;

notify pgrst, 'reload schema';
