
create or replace function public.search_delivery_customers_for_order(p_search text default ''::text)
returns table(customer_id bigint,customer_name text,contact_number text,whatsapp_number text,full_address text,floor_number integer,lift_available boolean)
language plpgsql security definer set search_path=''
as $$
declare v_role text; v_term text:=trim(coalesce(p_search,''));
begin
 if auth.uid() is null then raise exception 'Authentication required'; end if;
 v_role:=private.current_user_role();
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if v_role='delivery_boy' and length(v_term)<2 then
   raise exception 'Enter at least 2 characters to search customers';
 end if;
 return query
 select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
        a.full_address,coalesce(a.floor_number,0),coalesce(a.lift_available,false)
 from public.customers c
 left join lateral (
   select ca.full_address,ca.floor_number,ca.lift_available
   from public.customer_addresses ca where ca.customer_id=c.customer_id
   order by ca.is_default desc,ca.address_id limit 1
 ) a on true
 where (v_term='' or c.customer_name ilike '%'||v_term||'%' or coalesce(c.contact_number,'') ilike '%'||v_term||'%' or coalesce(c.whatsapp_number,'') ilike '%'||v_term||'%')
 order by c.customer_name limit 10;
end; $$;

create or replace function public.delivery_staff_complete_refill(
 p_jar_type text,p_quantity integer,p_cost_per_refill numeric default null,
 p_paid_by_staff boolean default false,p_payment_mode text default 'cash',p_remarks text default null)
returns bigint language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_refill bigint; v_cost numeric; v_total numeric; v_config_key text;
begin
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role<>'delivery_boy' then raise exception 'Active delivery staff access required'; end if;
 if p_jar_type not in ('20L','5L') then raise exception 'Invalid jar type'; end if;
 if coalesce(p_quantity,0)<=0 then raise exception 'Quantity must be positive'; end if;
 if p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 v_config_key:=case when p_jar_type='20L' then 'refill_cost_per_jar_20L' else 'refill_cost_per_jar_5L' end;
 select (setting_value#>>'{}')::numeric into v_cost from public.app_settings where setting_key=v_config_key and is_editable=true;
 if v_cost is null then raise exception 'Set the % rate in Settings before recording refills',p_jar_type; end if;
 if p_cost_per_refill is not null and abs(p_cost_per_refill-v_cost)>0.005 then
   raise exception 'Refill cost is controlled by Settings. Current % rate is %',p_jar_type,v_cost;
 end if;
 v_total:=v_cost*p_quantity;
 v_refill:=private.create_refill(p_jar_type,p_quantity,v_uid,'employee',v_uid::text,v_cost,p_remarks);
 perform private.complete_refill(v_refill);
 if p_paid_by_staff and v_total>0 then
  insert into public.delivery_staff_cash_ledger(employee_id,entry_type,amount,payment_mode,reference,notes,related_refill_id,created_by)
  values(v_uid,'refill_paid_by_staff',v_total,p_payment_mode,'Refill #'||v_refill,
   coalesce(p_remarks,'Refill expense paid personally by delivery staff'),v_refill,v_uid);
 end if;
 return v_refill;
end; $$;

revoke all on function public.search_delivery_customers_for_order(text) from public,anon;
grant execute on function public.search_delivery_customers_for_order(text) to authenticated;
revoke all on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) from public,anon;
grant execute on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) to authenticated;
