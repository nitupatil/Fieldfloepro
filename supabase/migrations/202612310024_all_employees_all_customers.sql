-- 202612310024: ALL active employees can access ALL customers everywhere.
-- Removes assigned-delivery customer restrictions from RPCs + RLS.
begin;
create schema if not exists private;
create or replace function private.is_active_employee() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.profiles p where p.id=auth.uid() and p.is_active=true);
$$;
revoke execute on function private.is_active_employee() from public,anon;
grant execute on function private.is_active_employee() to authenticated;
-- RLS: every active employee full access to customer-related tables
do $$
declare t text; pol record;
begin
 foreach t in array array['customers','customer_addresses','customer_account_entries','customer_product_prices','orders','order_items'] loop
  if to_regclass('public.'||t) is not null then
   execute format('alter table public.%I enable row level security',t);
   for pol in select policyname from pg_policies where schemaname='public' and tablename=t loop
     execute format('drop policy if exists %I on public.%I',pol.policyname,t);
   end loop;
   execute format('create policy aquanic_all_employees_all_customers on public.%I for all to authenticated using (private.is_active_employee()) with check (private.is_active_employee())',t);
   execute format('grant select,insert,update,delete on public.%I to authenticated',t);
  end if;
 end loop;
end $$;

create or replace function public.record_delivery_customer_charge(
 p_customer_id bigint,p_charge_type text,p_amount numeric,p_payment_mode text default 'cash',
 p_reference text default null,p_notes text default null,p_direction text default 'received')
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_name text; v_entry_id bigint; v_offset_entry_id bigint; v_staff_entry_id bigint;
 v_label text; v_entry_type text; v_debit numeric:=0; v_credit numeric:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end,p.full_name
   into v_role,v_name from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if p_customer_id is null then raise exception 'Customer is required'; end if;
 if p_charge_type is null or p_charge_type not in ('deposit','water_charge') then raise exception 'Select jar deposit or water charges'; end if;
 if p_direction is null or p_direction not in ('received','given') then raise exception 'Invalid transaction direction'; end if;
 if p_amount is null or not (p_amount>0 and p_amount<'Infinity'::numeric) then raise exception 'Amount must be greater than zero'; end if;
 if p_payment_mode is null or p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 if not exists(select 1 from public.customers where customer_id=p_customer_id) then raise exception 'Customer not found'; end if;
 v_label:=case when p_charge_type='deposit' then 'Jar deposit' else 'Water charges' end;
 if p_direction='received' then v_entry_type:=p_charge_type; v_credit:=p_amount;
 else v_entry_type:=case when p_charge_type='deposit' then 'refund' else 'water_charge_refund' end; v_debit:=p_amount; end if;
 insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
 values(p_customer_id,now(),v_entry_type,v_debit,v_credit,nullif(p_reference,''),
   v_label||case when p_direction='received' then ' received by ' else ' refunded by ' end||coalesce(v_name,'Staff')||' ('||v_role||'). Mode: '||p_payment_mode||
   case when nullif(trim(coalesce(p_notes,'')),'') is not null then '. '||trim(p_notes) else '' end,v_uid)
 returning entry_id into v_entry_id;
 if p_charge_type='deposit' and p_direction='given' then
   insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
   values(p_customer_id,now(),'deposit_return',0,p_amount,
     coalesce(nullif(trim(coalesce(p_reference,'')),''),'Jar deposit return offset'),
     'Offsetting credit for jar deposit refund entry #'||v_entry_id||': cancels the original deposit charge so the deposit cycle nets to zero. Not a second cash payment.',v_uid)
   returning entry_id into v_offset_entry_id;
 end if;
 if v_role='delivery_boy' then
   insert into public.delivery_staff_cash_ledger(employee_id,entry_date,entry_type,amount,payment_mode,reference,notes,created_by)
   values(v_uid,now(),case when p_direction='received' then 'customer_collection' else 'adjustment' end,p_amount,p_payment_mode,
     coalesce(nullif(p_reference,''),v_label||' · Customer #'||p_customer_id),
     v_label||case when p_direction='received' then ' collected from customer #' else ' refund paid to customer #' end||p_customer_id||
     case when nullif(trim(coalesce(p_notes,'')),'') is not null then ' · '||trim(p_notes) else '' end,v_uid)
   returning entry_id into v_staff_entry_id;
 end if;
 return jsonb_build_object('entry_id',v_entry_id,'offset_entry_id',v_offset_entry_id,'staff_entry_id',v_staff_entry_id,'recorded_by',coalesce(v_name,'Staff'),'charge_type',p_charge_type,'direction',p_direction);
end; $$;

create or replace function public.record_delivery_customer_charge(
 p_customer_id bigint,p_charge_type text,p_amount numeric,p_payment_mode text default 'cash',
 p_reference text default null,p_notes text default null)
returns jsonb language sql security definer set search_path=''
as $$ select public.record_delivery_customer_charge(p_customer_id,p_charge_type,p_amount,p_payment_mode,p_reference,p_notes,'received'); $$;

create or replace function public.record_delivery_customer_adjustment(
 p_customer_id bigint,p_direction text,p_amount numeric,p_description text,p_payment_mode text default 'cash')
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_name text; v_entry_id bigint; v_staff_entry_id bigint;
 v_type text; v_debit numeric:=0; v_credit numeric:=0; v_notes text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end,p.full_name
   into v_role,v_name from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if p_customer_id is null then raise exception 'Customer is required'; end if;
 if p_direction is null or p_direction not in ('received','given') then raise exception 'Direction must be received or given'; end if;
 if p_amount is null or not (p_amount>0 and p_amount<'Infinity'::numeric) then raise exception 'Amount must be greater than zero'; end if;
 if length(trim(coalesce(p_description,'')))=0 then raise exception 'Please enter a description'; end if;
 if p_payment_mode is null or p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 if not exists(select 1 from public.customers c where c.customer_id=p_customer_id) then raise exception 'Customer not found'; end if;
 if p_direction='received' then
   v_type:='adjustment_credit'; v_credit:=p_amount;
   v_notes:='Money received from customer by '||coalesce(nullif(trim(v_name),''),v_role)||' ('||v_role||'). Mode: '||p_payment_mode||'. Description: '||trim(p_description);
 else
   v_type:='adjustment_debit'; v_debit:=p_amount;
   v_notes:='Money given to customer by '||coalesce(nullif(trim(v_name),''),v_role)||' ('||v_role||'). Mode: '||p_payment_mode||'. Description: '||trim(p_description);
 end if;
 insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
 values(p_customer_id,now(),v_type,v_debit,v_credit,
   case when p_direction='received' then 'Delivery collection adjustment' else 'Customer advance / payout' end,v_notes,v_uid)
 returning entry_id into v_entry_id;
 if v_role='delivery_boy' then
   insert into public.delivery_staff_cash_ledger(employee_id,entry_date,entry_type,amount,payment_mode,reference,notes,created_by)
   values(v_uid,now(),case when p_direction='received' then 'customer_collection' else 'adjustment' end,p_amount,p_payment_mode,
     'Customer #'||p_customer_id||' · '||p_direction,v_notes,v_uid)
   returning entry_id into v_staff_entry_id;
 end if;
 return jsonb_build_object('entry_id',v_entry_id,'staff_entry_id',v_staff_entry_id,'customer_id',p_customer_id,'direction',p_direction,'amount',p_amount,'recorded_by',coalesce(nullif(trim(v_name),''),v_role),'notes',v_notes);
end; $$;

create or replace function public.get_delivery_finance_dashboard()
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_commissions jsonb; v_customers jsonb; v_cash jsonb;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 with staff as(select id,full_name from public.profiles where (case lower(trim(coalesce(role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(role,''))) end)='delivery_boy' and (v_role='admin' or id=v_uid)),
 earned as(select assigned_delivery_person employee_id,coalesce(sum(delivery_commission_amount),0) earned,count(*) filter(where coalesce(delivery_commission_amount,0)>0) commission_orders from public.orders where order_status='delivered' and assigned_delivery_person in(select id from staff) group by assigned_delivery_person),
 paid as(select employee_id,coalesce(sum(amount),0) paid from public.commission_settlements where employee_id in(select id from staff) group by employee_id)
 select coalesce(jsonb_agg(jsonb_build_object('employee_id',s.id,'employee_name',s.full_name,'earned',coalesce(e.earned,0),'paid',coalesce(p.paid,0),'pending',greatest(coalesce(e.earned,0)-coalesce(p.paid,0),0),'commission_orders',coalesce(e.commission_orders,0)) order by s.full_name),'[]'::jsonb) into v_commissions
 from staff s left join earned e on e.employee_id=s.id left join paid p on p.employee_id=s.id;
 with relevant as(select customer_id from public.customers),
 balances as(select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
 coalesce((select sum(o.total_amount-coalesce(o.amount_received,0)) from public.orders o where o.customer_id=c.customer_id and o.order_status='delivered'),0)
 +coalesce((select sum(coalesce(e.debit,0)-coalesce(e.credit,0)) from public.customer_account_entries e where e.customer_id=c.customer_id),0) balance
 from public.customers c join relevant r on r.customer_id=c.customer_id)
 select coalesce(jsonb_agg(jsonb_build_object('customer_id',customer_id,'customer_name',customer_name,'contact_number',contact_number,'whatsapp_number',whatsapp_number,'balance',balance,'balance_type',case when balance>0 then 'receivable' when balance<0 then 'payable' else 'settled' end) order by customer_name),'[]'::jsonb) into v_customers from balances where abs(balance)>0.009;
 with staff as(select id,full_name from public.profiles where (case lower(trim(coalesce(role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(role,''))) end)='delivery_boy' and (v_role='admin' or id=v_uid)),
 agg as(select l.employee_id,
 sum(amount) filter(where entry_type='customer_collection') collected,
 sum(amount) filter(where entry_type='paid_to_admin') remitted,
 sum(amount) filter(where entry_type='refill_paid_by_staff') refill_paid,
 sum(amount) filter(where entry_type='received_from_admin') received_from_admin,
 sum(amount) filter(where entry_type='adjustment') adjustment_paid,
 count(*) entries from public.delivery_staff_cash_ledger l join staff s on s.id=l.employee_id group by l.employee_id)
 select coalesce(jsonb_agg(jsonb_build_object('employee_id',s.id,'employee_name',s.full_name,'collected',coalesce(a.collected,0),'remitted',coalesce(a.remitted,0),'refill_paid',coalesce(a.refill_paid,0),'received_from_admin',coalesce(a.received_from_admin,0),'adjustment_paid',coalesce(a.adjustment_paid,0),'payable_to_admin',coalesce(a.collected,0)-coalesce(a.remitted,0)-coalesce(a.refill_paid,0)+coalesce(a.received_from_admin,0)-coalesce(a.adjustment_paid,0),'entries',coalesce(a.entries,0)) order by s.full_name),'[]'::jsonb) into v_cash
 from staff s left join agg a on a.employee_id=s.id;
 return jsonb_build_object('role',v_role,'commissions',v_commissions,'customers',v_customers,'cash_ledger',v_cash);
end; $$;

create or replace function public.search_delivery_customers_for_order(p_search text default ''::text)
returns table(customer_id bigint,customer_name text,contact_number text,whatsapp_number text,full_address text,floor_number integer,lift_available boolean)
language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_term text:=trim(coalesce(p_search,'')); v_pattern text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 v_pattern:='%'||replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_')||'%';
 return query
 select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
        a.full_address,coalesce(a.floor_number,0),coalesce(a.lift_available,false)
 from public.customers c
 left join lateral (
   select ca.full_address,ca.floor_number,ca.lift_available
   from public.customer_addresses ca where ca.customer_id=c.customer_id
   order by ca.is_default desc,ca.address_id limit 1
 ) a on true
 where (v_term='' or c.customer_name ilike v_pattern escape '\' or coalesce(c.contact_number,'') ilike v_pattern escape '\' or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\')
 order by c.customer_name limit 10;
end; $$;

commit;
notify pgrst,'reload schema';
-- VERIFY: no function still raises assigned-customer restriction
select n.nspname||'.'||p.proname as restricted_function from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname in ('public','private') and p.prosrc ilike '%only access customers assigned%';
select tablename,policyname from pg_policies where schemaname='public' and policyname='aquanic_all_employees_all_customers' order by tablename;
