-- v2: edited rate persists in order_items + order total + customer ledger + default.
-- Robust to missing updated_at on customer_product_prices (dynamic SQL).
create or replace function public.fix_order_item_prices(p_order_id bigint,p_items jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_customer bigint; v_item jsonb; v_delta numeric:=0; v_old numeric; v_new numeric; v_qty integer; v_has_upd boolean;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 select customer_id into v_customer from public.orders where order_id=p_order_id;
 if v_customer is null then raise exception 'Order not found'; end if;
 select exists(select 1 from information_schema.columns where table_schema='public' and table_name='customer_product_prices' and column_name='updated_at') into v_has_upd;
 for v_item in select * from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) loop
   v_new:=(v_item->>'unit_price')::numeric;
   if v_new is null or v_new<0 then continue; end if;
   select unit_price,quantity into v_old,v_qty from public.order_items where order_id=p_order_id and product_id=(v_item->>'product_id')::bigint limit 1;
   if v_old is not null and abs(v_old-v_new)>0.001 then
     v_delta:=v_delta+(v_new-v_old)*coalesce(v_qty,1);
     update public.order_items set unit_price=v_new where order_id=p_order_id and product_id=(v_item->>'product_id')::bigint;
   end if;
   if v_has_upd then
     update public.customer_product_prices set unit_price=v_new,updated_at=now(),is_active=true where customer_id=v_customer and product_id=(v_item->>'product_id')::bigint;
   else
     update public.customer_product_prices set unit_price=v_new,is_active=true where customer_id=v_customer and product_id=(v_item->>'product_id')::bigint;
   end if;
   if not found then insert into public.customer_product_prices(customer_id,product_id,unit_price,is_active) values(v_customer,(v_item->>'product_id')::bigint,v_new,true); end if;
 end loop;
 if abs(v_delta)>0.001 then
   update public.orders set total_amount=greatest(0,coalesce(total_amount,0)+v_delta) where order_id=p_order_id;
   -- customer ledger: order debit must match edited rate, else balance shows old 50
   begin
     update public.customer_account_entries set debit=greatest(0,coalesce(debit,0)+v_delta)
      where customer_id=v_customer and coalesce(debit,0)>0
        and (reference ilike '%Order #'||p_order_id||'%' or reference ilike '%order '||p_order_id||'%' or notes ilike '%Order #'||p_order_id||'%');
   exception when undefined_column then null; end;
 end if;
 return jsonb_build_object('order_id',p_order_id,'delta',v_delta,'customer_id',v_customer);
end; $$;
revoke all on function public.fix_order_item_prices(bigint,jsonb) from public,anon;
grant execute on function public.fix_order_item_prices(bigint,jsonb) to authenticated;
notify pgrst,'reload schema';

-- One-time correction: Tanmay latest order, 1 x 20L at 50 -> 60 (rate/total/ledger/default)
do $$
declare v_order bigint; v_cust bigint; v_prod bigint;
begin
 select o.order_id,o.customer_id,oi.product_id into v_order,v_cust,v_prod
 from public.orders o join public.customers c on c.customer_id=o.customer_id
 join public.order_items oi on oi.order_id=o.order_id
 join public.products pr on pr.product_id=oi.product_id
 where c.customer_name ilike '%tanmay%' and oi.quantity=1 and oi.unit_price=50
   and upper(coalesce(pr.jar_type,''))='20L'
 order by o.order_id desc limit 1;
 if v_order is not null then
   update public.order_items set unit_price=60 where order_id=v_order and product_id=v_prod;
   update public.orders set total_amount=greatest(0,coalesce(total_amount,0)+10) where order_id=v_order;
   begin
     update public.customer_account_entries set debit=greatest(0,coalesce(debit,0)+10)
      where customer_id=v_cust and coalesce(debit,0)>0
        and (reference ilike '%Order #'||v_order||'%' or notes ilike '%Order #'||v_order||'%');
   exception when undefined_column then null; end;
   update public.customer_product_prices set unit_price=60,is_active=true where customer_id=v_cust and product_id=v_prod;
   if not found then insert into public.customer_product_prices(customer_id,product_id,unit_price,is_active) values(v_cust,v_prod,60,true); end if;
   raise notice 'Tanmay order % corrected 50 -> 60', v_order;
 end if;
end $$;

-- Verify Tanmay
select o.order_id,o.created_at,c.customer_name,oi.quantity,oi.unit_price,o.total_amount
from public.orders o join public.customers c on c.customer_id=o.customer_id
left join public.order_items oi on oi.order_id=o.order_id
where c.customer_name ilike '%tanmay%' order by o.order_id desc limit 10;
