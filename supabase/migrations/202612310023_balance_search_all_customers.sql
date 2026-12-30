-- 202612310023: Check balance suggestions for ALL customers (admin + delivery).
-- Was scoped to assigned deliveries + min 2 chars, so suggestions showed none.
begin;
create or replace function public.search_delivery_customer_balance(p_search text)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_term text:=trim(coalesce(p_search,'')); v_pattern text; v_result jsonb;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 v_pattern:='%'||replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_')||'%';
 with scoped as (
   select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
     coalesce((select string_agg(distinct a.full_address,' · ') from public.customer_addresses a where a.customer_id=c.customer_id),'') address,
     coalesce((select sum(o.total_amount-coalesce(o.amount_received,0)) from public.orders o where o.customer_id=c.customer_id and o.order_status='delivered'),0)
     +coalesce((select sum(coalesce(e.debit,0)-coalesce(e.credit,0)) from public.customer_account_entries e where e.customer_id=c.customer_id),0) balance
   from public.customers c
   where (v_term='' or c.customer_name ilike v_pattern escape '\' or coalesce(c.contact_number,'') ilike v_pattern escape '\' or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\' or exists(select 1 from public.customer_addresses a where a.customer_id=c.customer_id and a.full_address ilike v_pattern escape '\'))
   order by c.customer_name limit 50
 )
 select coalesce(jsonb_agg(jsonb_build_object('customer_id',customer_id,'customer_name',customer_name,'contact_number',contact_number,'whatsapp_number',whatsapp_number,'address',address,'balance',balance,'balance_type',case when balance>0 then 'receivable' when balance<0 then 'payable' else 'settled' end) order by customer_name),'[]'::jsonb)
 into v_result from scoped;
 return v_result;
end; $$;
revoke all on function public.search_delivery_customer_balance(text) from public,anon;
grant execute on function public.search_delivery_customer_balance(text) to authenticated;
commit;
notify pgrst,'reload schema';
-- VERIFY: all customers count (function itself needs auth, so count table)
select count(*) as total_customers from public.customers;
