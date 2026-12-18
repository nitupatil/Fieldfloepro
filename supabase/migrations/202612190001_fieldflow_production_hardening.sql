
-- Aquanic / Fieldflow production hardening.
-- No product selling prices, delivery charges, refill costs or deposit rates are seeded or changed here.

alter table public.order_items add column if not exists unit_cost_at_sale numeric(12,2);
comment on column public.order_items.unit_cost_at_sale is 'Historical product cost captured when the order item is first written; used for accurate historical COGS.';

create or replace function public.snapshot_order_item_cost()
returns trigger language plpgsql set search_path=''
as $$
begin
 if new.unit_cost_at_sale is null then
   select p.cost_price into new.unit_cost_at_sale from public.products p where p.product_id=new.product_id;
   new.unit_cost_at_sale:=coalesce(new.unit_cost_at_sale,0);
 end if;
 return new;
end; $$;
drop trigger if exists trg_snapshot_order_item_cost on public.order_items;
create trigger trg_snapshot_order_item_cost before insert or update on public.order_items
for each row execute function public.snapshot_order_item_cost();

create or replace function public.search_delivery_customer_balance(p_search text)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_term text:=trim(coalesce(p_search,'')); v_result jsonb;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if v_role='delivery_boy' and length(v_term)<2 then raise exception 'Enter at least 2 characters to search assigned customers'; end if;
 with scoped as (
   select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
     coalesce((select string_agg(distinct a.full_address,' · ') from public.customer_addresses a where a.customer_id=c.customer_id),'') address,
     coalesce((select sum(o.total_amount-coalesce(o.amount_received,0)) from public.orders o where o.customer_id=c.customer_id and o.order_status not in ('cancelled','refunded')),0)
     +coalesce((select sum(coalesce(e.debit,0)-coalesce(e.credit,0)) from public.customer_account_entries e where e.customer_id=c.customer_id),0) balance
   from public.customers c
   where (v_role='admin' or exists(select 1 from public.orders o where o.customer_id=c.customer_id and o.assigned_delivery_person=v_uid and o.order_status not in ('cancelled','refunded')))
     and (v_term='' or c.customer_name ilike '%'||v_term||'%' or coalesce(c.contact_number,'') ilike '%'||v_term||'%' or coalesce(c.whatsapp_number,'') ilike '%'||v_term||'%' or exists(select 1 from public.customer_addresses a where a.customer_id=c.customer_id and a.full_address ilike '%'||v_term||'%'))
   order by c.customer_name limit 50
 )
 select coalesce(jsonb_agg(jsonb_build_object('customer_id',customer_id,'customer_name',customer_name,'contact_number',contact_number,'whatsapp_number',whatsapp_number,'address',address,'balance',balance,'balance_type',case when balance>0 then 'receivable' when balance<0 then 'payable' else 'settled' end) order by customer_name),'[]'::jsonb)
 into v_result from scoped;
 return v_result;
end; $$;

create or replace function public.record_delivery_customer_charge(
 p_customer_id bigint,p_charge_type text,p_amount numeric,p_payment_mode text default 'cash',
 p_reference text default null,p_notes text default null,p_direction text default 'received')
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_name text; v_entry_id bigint; v_staff_entry_id bigint;
 v_label text; v_entry_type text; v_debit numeric:=0; v_credit numeric:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select role,full_name into v_role,v_name from public.profiles where id=v_uid and is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if p_charge_type not in ('deposit','water_charge') then raise exception 'Select jar deposit or water charges'; end if;
 if p_direction not in ('received','given') then raise exception 'Invalid transaction direction'; end if;
 if p_amount is null or p_amount<=0 then raise exception 'Amount must be greater than zero'; end if;
 if p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 if not exists(select 1 from public.customers where customer_id=p_customer_id) then raise exception 'Customer not found'; end if;
 if v_role='delivery_boy' and not exists(select 1 from public.orders o where o.customer_id=p_customer_id and o.assigned_delivery_person=v_uid and o.order_status not in ('cancelled','refunded')) then
   raise exception 'You can only access customers assigned to your deliveries';
 end if;
 v_label:=case when p_charge_type='deposit' then 'Jar deposit' else 'Water charges' end;
 if p_direction='received' then v_entry_type:=p_charge_type; v_credit:=p_amount;
 else v_entry_type:=case when p_charge_type='deposit' then 'refund' else 'water_charge_refund' end; v_debit:=p_amount; end if;
 insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
 values(p_customer_id,now(),v_entry_type,v_debit,v_credit,nullif(p_reference,''),
   v_label||case when p_direction='received' then ' received by ' else ' refunded by ' end||coalesce(v_name,'Staff')||' ('||v_role||'). Mode: '||p_payment_mode||
   case when nullif(trim(coalesce(p_notes,'')),'') is not null then '. '||trim(p_notes) else '' end,v_uid)
 returning entry_id into v_entry_id;
 if v_role='delivery_boy' then
   insert into public.delivery_staff_cash_ledger(employee_id,entry_date,entry_type,amount,payment_mode,reference,notes,created_by)
   values(v_uid,now(),case when p_direction='received' then 'customer_collection' else 'adjustment' end,p_amount,p_payment_mode,
     coalesce(nullif(p_reference,''),v_label||' · Customer #'||p_customer_id),
     v_label||case when p_direction='received' then ' collected from customer #' else ' refund paid to customer #' end||p_customer_id||
     case when nullif(trim(coalesce(p_notes,'')),'') is not null then ' · '||trim(p_notes) else '' end,v_uid)
   returning entry_id into v_staff_entry_id;
 end if;
 return jsonb_build_object('entry_id',v_entry_id,'staff_entry_id',v_staff_entry_id,'recorded_by',coalesce(v_name,'Staff'),'charge_type',p_charge_type,'direction',p_direction);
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
 select p.role,p.full_name into v_role,v_name from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if p_direction not in ('received','given') then raise exception 'Direction must be received or given'; end if;
 if p_amount is null or p_amount<=0 then raise exception 'Amount must be greater than zero'; end if;
 if length(trim(coalesce(p_description,'')))=0 then raise exception 'Please enter a description'; end if;
 if p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 if not exists(select 1 from public.customers c where c.customer_id=p_customer_id) then raise exception 'Customer not found'; end if;
 if v_role='delivery_boy' and not exists(select 1 from public.orders o where o.customer_id=p_customer_id and o.assigned_delivery_person=v_uid and o.order_status not in ('cancelled','refunded')) then
   raise exception 'You can only access customers assigned to your deliveries';
 end if;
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
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 with staff as(select id,full_name from public.profiles where role='delivery_boy' and (v_role='admin' or id=v_uid)),
 earned as(select assigned_delivery_person employee_id,coalesce(sum(delivery_commission_amount),0) earned,count(*) filter(where coalesce(delivery_commission_amount,0)>0) commission_orders from public.orders where order_status='delivered' and assigned_delivery_person in(select id from staff) group by assigned_delivery_person),
 paid as(select employee_id,coalesce(sum(amount),0) paid from public.commission_settlements where employee_id in(select id from staff) group by employee_id)
 select coalesce(jsonb_agg(jsonb_build_object('employee_id',s.id,'employee_name',s.full_name,'earned',coalesce(e.earned,0),'paid',coalesce(p.paid,0),'pending',greatest(coalesce(e.earned,0)-coalesce(p.paid,0),0),'commission_orders',coalesce(e.commission_orders,0)) order by s.full_name),'[]'::jsonb) into v_commissions
 from staff s left join earned e on e.employee_id=s.id left join paid p on p.employee_id=s.id;
 with relevant as(select distinct customer_id from public.orders where customer_id is not null and (v_role='admin' or assigned_delivery_person=v_uid)),
 balances as(select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
 coalesce((select sum(o.total_amount-coalesce(o.amount_received,0)) from public.orders o where o.customer_id=c.customer_id and o.order_status not in ('cancelled','refunded')),0)
 +coalesce((select sum(coalesce(e.debit,0)-coalesce(e.credit,0)) from public.customer_account_entries e where e.customer_id=c.customer_id),0) balance
 from public.customers c join relevant r on r.customer_id=c.customer_id)
 select coalesce(jsonb_agg(jsonb_build_object('customer_id',customer_id,'customer_name',customer_name,'contact_number',contact_number,'whatsapp_number',whatsapp_number,'balance',balance,'balance_type',case when balance>0 then 'receivable' when balance<0 then 'payable' else 'settled' end) order by customer_name),'[]'::jsonb) into v_customers from balances where abs(balance)>0.009;
 with staff as(select id,full_name from public.profiles where role='delivery_boy' and (v_role='admin' or id=v_uid)),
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

create or replace function public.complete_delivery_order(p_order_id bigint,p_empty_jars_received integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_order public.orders%rowtype; v_20l_exists boolean;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 if p_empty_jars_received is null or p_empty_jars_received<0 then raise exception 'Empty jar collection cannot be negative'; end if;
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 select * into v_order from public.orders where order_id=p_order_id for update;
 if not found then raise exception 'Order not found'; end if;
 if v_role='delivery_boy' and v_order.assigned_delivery_person<>v_uid then raise exception 'Not assigned to this order'; end if;
 if v_order.order_status not in ('assigned','out_for_delivery') then raise exception 'Order must be assigned or out for delivery'; end if;
 select exists(select 1 from public.order_items oi join public.products p on p.product_id=oi.product_id where oi.order_id=p_order_id and p.jar_type='20L') into v_20l_exists;
 if p_empty_jars_received>0 and not v_20l_exists then raise exception 'This order has no 20L jars for empty-jar collection'; end if;
 update public.order_items oi set empty_jars_received=0 from public.products p
 where oi.product_id=p.product_id and oi.order_id=p_order_id and p.jar_type='20L';
 if p_empty_jars_received>0 then
   update public.order_items oi set empty_jars_received=p_empty_jars_received
   from public.products p where p.product_id=oi.product_id and oi.order_id=p_order_id and p.jar_type='20L'
   and oi.order_item_id=(select min(oi2.order_item_id) from public.order_items oi2 join public.products p2 on p2.product_id=oi2.product_id where oi2.order_id=p_order_id and p2.jar_type='20L');
 end if;
 update public.orders set empty_jars_received=p_empty_jars_received,updated_at=now() where order_id=p_order_id;
 perform private.mark_order_delivered(p_order_id);
 return jsonb_build_object('ok',true,'order_id',p_order_id,'empty_jars_received',p_empty_jars_received,'order_status','delivered');
end; $$;

create or replace function public.finalize_fieldflow_order(
 p_order_id bigint,p_items jsonb,p_subtotal numeric,p_delivery_charge numeric,p_discount numeric,
 p_total_amount numeric,p_jar_deposit_amount numeric,p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_order public.orders%rowtype; v_item jsonb; v_customer bigint;
 v_deposit_ref text; v_entry bigint; v_deposit_enabled boolean; v_deposit_rate numeric:=0; v_20l_qty integer:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Order items are required'; end if;
 if coalesce(p_subtotal,-1)<0 or coalesce(p_delivery_charge,-1)<0 or coalesce(p_discount,-1)<0 or coalesce(p_total_amount,-1)<0 or coalesce(p_jar_deposit_amount,-1)<0 or coalesce(p_jar_deposit_quantity,-1)<0 or coalesce(p_empty_jars_received,-1)<0 then raise exception 'Invalid order amounts or quantities'; end if;
 select * into v_order from public.orders where order_id=p_order_id for update;
 if not found then raise exception 'Order not found'; end if;
 if v_order.created_by is distinct from v_uid then raise exception 'You can only finalize an order created by your account'; end if;
 if v_order.order_status in ('delivered','cancelled','refunded') then raise exception 'This order can no longer be edited'; end if;
 v_customer:=v_order.customer_id;
 for v_item in select value from jsonb_array_elements(p_items) loop
   update public.order_items oi set unit_price=(v_item->>'unit_price')::numeric,line_total=(v_item->>'unit_price')::numeric*oi.quantity,
     filled_jars_delivered=oi.quantity,
     empty_jars_received=case when (v_item->>'product_id')::bigint=(select min(oi2.product_id) from public.order_items oi2 join public.products p2 on p2.product_id=oi2.product_id where oi2.order_id=p_order_id and p2.jar_type='20L') then p_empty_jars_received else 0 end
   where oi.order_id=p_order_id and oi.product_id=(v_item->>'product_id')::bigint and oi.quantity=(v_item->>'quantity')::integer;
   if not found then raise exception 'Order item mismatch; refresh the POS and try again'; end if;
 end loop;
 if (select count(*) from public.order_items where order_id=p_order_id)<>jsonb_array_length(p_items) then raise exception 'Order items changed; refresh the POS and try again'; end if;
 select coalesce((select (setting_value#>>'{}')::boolean from public.app_settings where setting_key='jar_deposit_enabled'),false),
        coalesce((select (setting_value->'inventory'->>'jar_deposit_amount')::numeric from public.app_settings where setting_key='extended_settings'),0)
 into v_deposit_enabled,v_deposit_rate;
 select coalesce(sum(oi.quantity),0)::integer into v_20l_qty
 from public.order_items oi join public.products p on p.product_id=oi.product_id where oi.order_id=p_order_id and p.jar_type='20L';
 if p_jar_deposit_quantity>v_20l_qty then raise exception 'Deposit quantity cannot exceed 20L jars in this order'; end if;
 if p_jar_deposit_quantity>0 and not v_deposit_enabled then raise exception 'Jar deposits are disabled in Settings'; end if;
 if abs(p_jar_deposit_amount-round(v_deposit_rate*p_jar_deposit_quantity,2))>0.01 then raise exception 'Jar deposit amount must match the current Settings rate'; end if;
 update public.orders set subtotal=p_subtotal,delivery_charge=p_delivery_charge,discount=p_discount,total_amount=p_total_amount,
   jar_deposit_amount=p_jar_deposit_amount,jar_deposit_quantity=p_jar_deposit_quantity,empty_jars_received=p_empty_jars_received,
   amount_received=0,payment_status='pending',payment_mode=null,payment_received_by=null,payment_received_at=null,updated_at=now()
 where order_id=p_order_id;
 v_deposit_ref:='POS jar deposit · Order #'||p_order_id;
 select entry_id into v_entry from public.customer_account_entries where customer_id=v_customer and reference=v_deposit_ref and entry_type='deposit' order by entry_id limit 1 for update;
 if p_jar_deposit_amount>0 then
   if v_entry is null then
     insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
     values(v_customer,now(),'deposit',p_jar_deposit_amount,0,v_deposit_ref,'Refundable jar deposit due for '||p_jar_deposit_quantity||' jar(s).',v_uid);
   else
     update public.customer_account_entries set debit=p_jar_deposit_amount,credit=0,notes='Refundable jar deposit due for '||p_jar_deposit_quantity||' jar(s).' where entry_id=v_entry;
   end if;
 elsif v_entry is not null then delete from public.customer_account_entries where entry_id=v_entry;
 end if;
 return jsonb_build_object('ok',true,'order_id',p_order_id,'jar_deposit_amount',p_jar_deposit_amount);
end; $$;

create or replace function public.create_fieldflow_order_finalized(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text,p_delivery_date date,p_financial_items jsonb,p_subtotal numeric,
 p_delivery_charge numeric,p_discount numeric,p_total_amount numeric,p_jar_deposit_amount numeric,
 p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_result jsonb; v_order_id bigint;
begin
 v_result:=public.create_fieldflow_order(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,p_notes,p_delivery_date);
 v_order_id:=(v_result->>'order_id')::bigint;
 perform public.finalize_fieldflow_order(v_order_id,p_financial_items,p_subtotal,p_delivery_charge,p_discount,p_total_amount,p_jar_deposit_amount,p_jar_deposit_quantity,p_empty_jars_received);
 return v_result||jsonb_build_object('finalized',true,'jar_deposit_amount',p_jar_deposit_amount);
end; $$;

create or replace function public.create_delivery_order_with_deposit(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text default null,p_discount numeric default 0,p_deposit_quantity integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_result jsonb; v_order_id bigint; v_customer_id bigint; v_address_id bigint; v_role text; v_enabled boolean;
 v_rate numeric:=0; v_amount numeric:=0; v_20l_qty integer:=0; v_ref text;
begin
 if coalesce(p_deposit_quantity,0)<0 then raise exception 'Deposit quantity cannot be negative'; end if;
 select role into v_role from public.profiles where id=auth.uid() and is_active=true;
 if v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 select coalesce((select (setting_value#>>'{}')::boolean from public.app_settings where setting_key='jar_deposit_enabled'),false),
   coalesce((select (setting_value->'inventory'->>'jar_deposit_amount')::numeric from public.app_settings where setting_key='extended_settings'),0)
 into v_enabled,v_rate;
 if p_deposit_quantity>0 and not v_enabled then raise exception 'Jar deposits are disabled in Settings'; end if;
 if p_deposit_quantity>0 and v_rate<=0 then raise exception 'Set the jar deposit amount in Settings first'; end if;
 select coalesce(sum((e.value->>'quantity')::integer),0)::integer into v_20l_qty
 from jsonb_array_elements(coalesce(p_items,'[]'::jsonb)) as e(value)
 join public.products p on p.product_id=(e.value->>'product_id')::bigint where p.jar_type='20L';
 if p_deposit_quantity>v_20l_qty then raise exception 'Deposit quantity cannot exceed the 20L jars in this order'; end if;
 v_result:=public.create_delivery_order(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,p_notes,p_discount);
 v_order_id:=(v_result->>'order_id')::bigint; v_customer_id:=(v_result->>'customer_id')::bigint; v_address_id:=(v_result->>'address_id')::bigint;
 update public.customer_addresses set is_default=false where customer_id=v_customer_id and address_id<>v_address_id;
 update public.customer_addresses set is_default=true where address_id=v_address_id;
 v_amount:=round(v_rate*p_deposit_quantity,2); v_ref:='Delivery POS jar deposit · Order #'||v_order_id;
 update public.orders set jar_deposit_amount=v_amount,jar_deposit_quantity=p_deposit_quantity where order_id=v_order_id;
 if v_amount>0 then
   insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
   values(v_customer_id,now(),'deposit',v_amount,0,v_ref,'Refundable jar deposit due for '||p_deposit_quantity||' new jar(s).',auth.uid());
 end if;
 return v_result||jsonb_build_object('jar_deposit_amount',v_amount,'jar_deposit_quantity',p_deposit_quantity);
end; $$;

create or replace function public.save_product_selling_prices(p_prices jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_item jsonb; v_id bigint; v_price numeric; v_updated integer:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select role into v_role from public.profiles where id=v_uid and is_active=true;
 if v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_prices is null or jsonb_typeof(p_prices)<>'array' then raise exception 'Price list must be an array'; end if;
 if jsonb_array_length(p_prices)=0 then raise exception 'No product prices supplied'; end if;
 if exists(select 1 from (select (value->>'product_id')::bigint id,count(*) n from jsonb_array_elements(p_prices) group by 1 having count(*)>1) d) then raise exception 'Duplicate product in price list'; end if;
 for v_item in select value from jsonb_array_elements(p_prices) loop
   v_id:=(v_item->>'product_id')::bigint; v_price:=(v_item->>'selling_price')::numeric;
   if v_id is null or v_price is null or v_price<0 then raise exception 'Each product requires a valid non-negative selling price'; end if;
   update public.products set selling_price=v_price where product_id=v_id and is_active=true;
   if not found then raise exception 'Active product % not found',v_id; end if;
   v_updated:=v_updated+1;
 end loop;
 if v_updated<>(select count(*) from public.products where is_active=true) then raise exception 'Price list must include every active product'; end if;
 return jsonb_build_object('ok',true,'updated',v_updated);
end; $$;

revoke all on function public.search_delivery_customer_balance(text) from public,anon;
revoke all on function public.record_delivery_customer_charge(bigint,text,numeric,text,text,text) from public,anon;
revoke all on function public.record_delivery_customer_charge(bigint,text,numeric,text,text,text,text) from public,anon;
revoke all on function public.record_delivery_customer_adjustment(bigint,text,numeric,text,text) from public,anon;
revoke all on function public.get_delivery_finance_dashboard() from public,anon;
revoke all on function public.complete_delivery_order(bigint,integer) from public,anon;
revoke all on function public.finalize_fieldflow_order(bigint,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from public,anon;
revoke all on function public.create_fieldflow_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from public,anon;
revoke all on function public.create_delivery_order_with_deposit(text,text,text,integer,boolean,jsonb,text,numeric,integer) from public,anon;
revoke all on function public.save_product_selling_prices(jsonb) from public,anon;
revoke all on function public.snapshot_order_item_cost() from public,anon,authenticated;
grant execute on function public.search_delivery_customer_balance(text) to authenticated;
grant execute on function public.record_delivery_customer_charge(bigint,text,numeric,text,text,text) to authenticated;
grant execute on function public.record_delivery_customer_charge(bigint,text,numeric,text,text,text,text) to authenticated;
grant execute on function public.record_delivery_customer_adjustment(bigint,text,numeric,text,text) to authenticated;
grant execute on function public.get_delivery_finance_dashboard() to authenticated;
grant execute on function public.complete_delivery_order(bigint,integer) to authenticated;
grant execute on function public.create_fieldflow_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) to authenticated;
grant execute on function public.create_delivery_order_with_deposit(text,text,text,integer,boolean,jsonb,text,numeric,integer) to authenticated;
grant execute on function public.save_product_selling_prices(jsonb) to authenticated;
revoke execute on function public.mark_order_delivered(bigint) from public,anon,authenticated;
revoke execute on function public.create_delivery_order(text,text,text,integer,boolean,jsonb,text,numeric) from public,anon,authenticated;
revoke execute on function public.create_fieldflow_order(text,text,text,integer,boolean,jsonb,text,date) from public,anon,authenticated;
revoke execute on function public.finalize_fieldflow_order(bigint,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from authenticated;

drop index if exists public.jar_location_opening_balances_location_key;

do $$
declare v_job bigint;
begin
 select jobid into v_job from cron.job where jobname='fieldflow-whatsapp-outbox';
 if v_job is not null then perform cron.alter_job(v_job,null,null,null,null,false); end if;
end $$;
