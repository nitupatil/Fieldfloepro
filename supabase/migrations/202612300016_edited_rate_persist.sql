-- Edited rate (e.g. 60) must persist in order_items, order total and customer default,
-- not fall back to catalogue 50. Called by POS + Delivery after create.
create or replace function public.fix_order_item_prices(p_order_id bigint,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_customer bigint; v_item jsonb; v_delta numeric:=0; v_old numeric; v_new numeric; v_qty integer;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 select customer_id into v_customer from public.orders where order_id=p_order_id;
 if v_customer is null then raise exception 'Order not found'; end if;
 for v_item in select * from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) loop
   v_new:=(v_item->>'unit_price')::numeric;
   if v_new is null or v_new<0 then continue; end if;
   select unit_price,quantity into v_old,v_qty from public.order_items where order_id=p_order_id and product_id=(v_item->>'product_id')::bigint limit 1;
   if v_old is not null and abs(v_old-v_new)>0.001 then
     v_delta:=v_delta+(v_new-v_old)*coalesce(v_qty,1);
     update public.order_items set unit_price=v_new where order_id=p_order_id and product_id=(v_item->>'product_id')::bigint;
   end if;
   -- customer default = last edited amount
   update public.customer_product_prices set unit_price=v_new,updated_at=now(),is_active=true where customer_id=v_customer and product_id=(v_item->>'product_id')::bigint;
   if not found then insert into public.customer_product_prices(customer_id,product_id,unit_price,is_active) values(v_customer,(v_item->>'product_id')::bigint,v_new,true); end if;
 end loop;
 if abs(v_delta)>0.001 then update public.orders set total_amount=greatest(0,coalesce(total_amount,0)+v_delta) where order_id=p_order_id; end if;
 return jsonb_build_object('order_id',p_order_id,'delta',v_delta,'customer_id',v_customer);
end; $$;
revoke all on function public.fix_order_item_prices(bigint,jsonb) from public,anon;
grant execute on function public.fix_order_item_prices(bigint,jsonb) to authenticated;
notify pgrst,'reload schema';
-- Tanay check (read only): latest orders + item rate + default
select o.order_id,o.created_at,c.customer_name,oi.product_id,oi.quantity,oi.unit_price,o.total_amount
from public.orders o join public.customers c on c.customer_id=o.customer_id
left join public.order_items oi on oi.order_id=o.order_id
where c.customer_name ilike '%tanay%' order by o.order_id desc limit 10;
