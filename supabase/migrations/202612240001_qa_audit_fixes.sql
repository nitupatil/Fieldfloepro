-- ============================================================================
-- QA AUDIT FIXES -- MUST APPLY (Supabase SQL editor / migration runner)
-- ============================================================================
-- This file has NOT been applied to the live database by the author of this
-- fix pass. The frontend QA fixes that accompany it assume these RPC bodies:
-- in particular POS must cap p_discount (manual discount + empty-jar return
-- credit) at subtotal + delivery charge before calling
-- create_fieldflow_order_finalized, otherwise finalize_fieldflow_order below
-- will reject the order. Apply this migration together with that frontend.
--
-- What changes versus 202612190001-003:
--   * Every recreated RPC normalises profile roles
--     (administrator -> admin, delivery_staff -> delivery_boy, case/space
--     insensitive) and treats a missing/inactive profile (NULL role) as
--     access denied. Previously `v_role not in (...)` / `v_role <> 'admin'`
--     evaluated to NULL for a missing profile and did NOT raise.
--   * NULL parameter guards: charge type/direction, payment mode, jar type,
--     customer/order ids, amounts (including NaN/Infinity) no longer slip
--     past `not in (...)` / `< 0` checks via three-valued logic.
--   * Customer balance = DELIVERED orders only (total_amount -
--     amount_received) + all customer_account_entries (debit - credit).
--     Pending/assigned orders no longer inflate the balance. Deposit
--     entries are deliberately NOT excluded: a POS deposit charge is a
--     debit, recording the receipt is a credit, and a refund now posts the
--     refund debit PLUS an offsetting 'deposit_return' credit (non-cash, no
--     staff-ledger row), so the full charge -> receipt -> refund cycle nets
--     to zero instead of leaving the original deposit debit outstanding.
--   * complete_delivery_order caps empty jars at what the customer can
--     plausibly hold, applies the empty-jar return credit to total_amount,
--     and posts any credit beyond the bill as an idempotent
--     adjustment_credit entry. See that function for the exact formula.
--   * finalize_fieldflow_order validates the money maths server-side and
--     no longer wipes amount_received/payment fields when a payment already
--     exists on the order.
--   * search_delivery_customers_for_order scopes delivery staff to their
--     assigned customers; both customer searches escape LIKE wildcards.
--   * order_items cost snapshot trigger fires on INSERT only, so editing an
--     item later cannot rewrite historical COGS.
--
-- Dummy-data / unseen-live-schema assumptions (verify before applying):
--   1. public.orders has jar_return_credit_amount and
--      jar_return_credit_applied (selected by Delivery.html/WhatsApp.html),
--      and orders.total_amount is already NET of jar_return_credit_applied
--      while orders.discount includes that credit (POS sends
--      p_discount = manual discount + return credit). There is no separate
--      credit parameter in the finalize signature and adding one would
--      create an ambiguous overload, so finalize can only attribute
--      least(p_discount, computed credit) of the discount to jar returns;
--      if a manual discount and a capped credit are combined, that
--      attribution is approximate. Excess credit beyond the bill is NOT
--      posted by finalize; it is recovered by complete_delivery_order.
--   2. public.customer_account_entries has the columns used in
--      202612190001 (entry_id, customer_id, entry_date, entry_type, debit,
--      credit, reference, notes, created_by) and entry_type accepts the
--      values 'deposit_return' and 'adjustment_credit' (i.e. no CHECK
--      constraint rejects them). Function creation succeeds either way; a
--      restrictive constraint would only fail at insert time.
--   3. app_settings 'extended_settings' -> inventory ->
--      empty_jar_return_credit_per_jar holds the per-jar return credit rate
--      (as read by POS.html/Delivery.html); missing/non-numeric means 0.
--      'jar_deposit_enabled' is a JSON boolean and inventory ->
--      jar_deposit_amount is numeric, as in 202612190001.
--   4. The empty-jar cap is computed from order history only (filled 20L
--      quantity on previously DELIVERED orders minus empty_jars_received
--      on those orders, plus filled on the current order). The schema and
--      semantics of jar_location_balances were not verified, so opening
--      balances / manual jar movements recorded only there are NOT counted
--      and could make the cap too strict for such customers.
--   5. The deposit-refund offset assumes the deposit was first recorded as
--      a debit (POS/finalize deposit charge) and then as a receipt credit.
--      A standalone receipt-then-refund with no original debit will
--      over-credit the customer by the refund amount.
--   6. private.mark_order_delivered, public.create_fieldflow_order and
--      public.create_delivery_order are not defined in the migrations in
--      this repo. They may enforce raw (un-normalised) roles internally or
--      overwrite total_amount/payment_status; complete_delivery_order sets
--      the adjusted total and credit fields BEFORE calling
--      mark_order_delivered so it sees the adjusted figures.
--   7. Payment preservation in finalize is detected from
--      orders.amount_received / payment_received_at / payment_status only;
--      public.order_payments is not referenced because its live schema is
--      unverified here.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Cost snapshot: INSERT only (was INSERT OR UPDATE, rewriting history).
-- ----------------------------------------------------------------------------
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
create trigger trg_snapshot_order_item_cost before insert on public.order_items
for each row execute function public.snapshot_order_item_cost();

-- ----------------------------------------------------------------------------
-- Balance search. Balance = delivered orders only + account entries.
-- ----------------------------------------------------------------------------
create or replace function public.search_delivery_customer_balance(p_search text)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_term text:=trim(coalesce(p_search,'')); v_pattern text; v_result jsonb;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if v_role='delivery_boy' and length(v_term)<2 then raise exception 'Enter at least 2 characters to search assigned customers'; end if;
 v_pattern:='%'||replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_')||'%';
 with scoped as (
   select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
     coalesce((select string_agg(distinct a.full_address,' · ') from public.customer_addresses a where a.customer_id=c.customer_id),'') address,
     coalesce((select sum(o.total_amount-coalesce(o.amount_received,0)) from public.orders o where o.customer_id=c.customer_id and o.order_status='delivered'),0)
     +coalesce((select sum(coalesce(e.debit,0)-coalesce(e.credit,0)) from public.customer_account_entries e where e.customer_id=c.customer_id),0) balance
   from public.customers c
   where (v_role='admin' or exists(select 1 from public.orders o where o.customer_id=c.customer_id and o.assigned_delivery_person=v_uid and o.order_status not in ('cancelled','refunded')))
     and (v_term='' or c.customer_name ilike v_pattern escape '\' or coalesce(c.contact_number,'') ilike v_pattern escape '\' or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\' or exists(select 1 from public.customer_addresses a where a.customer_id=c.customer_id and a.full_address ilike v_pattern escape '\'))
   order by c.customer_name limit 50
 )
 select coalesce(jsonb_agg(jsonb_build_object('customer_id',customer_id,'customer_name',customer_name,'contact_number',contact_number,'whatsapp_number',whatsapp_number,'address',address,'balance',balance,'balance_type',case when balance>0 then 'receivable' when balance<0 then 'payable' else 'settled' end) order by customer_name),'[]'::jsonb)
 into v_result from scoped;
 return v_result;
end; $$;

-- ----------------------------------------------------------------------------
-- Record a jar-deposit / water-charge receipt or refund.
-- Deposit refund ('given') additionally posts an offsetting deposit_return
-- credit so charge(debit) + receipt(credit) + refund(debit) + offset(credit)
-- nets to zero; the offset is non-cash and gets no staff-ledger row.
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- Generic money received / given adjustment.
-- ----------------------------------------------------------------------------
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

-- ----------------------------------------------------------------------------
-- Finance dashboard. Customer balances use the same delivered-only
-- definition as search_delivery_customer_balance; staff lists include the
-- delivery_staff role alias.
-- ----------------------------------------------------------------------------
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
 with relevant as(select distinct customer_id from public.orders where customer_id is not null and (v_role='admin' or assigned_delivery_person=v_uid)),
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

-- ----------------------------------------------------------------------------
-- Complete a delivery: cap empty jars, apply empty-jar return credit.
--
-- Cap: empty <= filled 20L on this order + filled 20L on the customer's
-- previously delivered orders - empty already returned on those orders
-- (floored at 0). Opening/manual jar balances are not counted (header #4).
--
-- Credit: rate from extended_settings.inventory.
-- empty_jar_return_credit_per_jar. new_credit = max(0, empty - filled) *
-- rate. orders.total_amount is already net of the previously applied credit
-- (jar_return_credit_applied, e.g. from POS), so only the delta moves the
-- total: total = max(0, old_total - (new_credit - old_applied)).
-- jar_return_credit_amount stores the full new_credit;
-- jar_return_credit_applied stores the part actually absorbed by the bill,
-- old_applied + (old_total - new_total), clamped to [0, new_credit]. Any
-- remainder is excess credit owed to the customer and is posted as a single
-- adjustment_credit entry referenced 'Empty jar return credit · Order #<id>'
-- (prior entry with that reference is deleted first, so re-running or
-- correcting the empty count cannot double-post).
-- ----------------------------------------------------------------------------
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
 if v_order.order_status is null or v_order.order_status not in ('assigned','out_for_delivery') then raise exception 'Order must be assigned or out for delivery'; end if;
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

-- ----------------------------------------------------------------------------
-- Finalize a POS order: validate the maths, preserve existing payments.
-- p_discount includes any empty-jar return credit (POS behaviour) and must
-- already be capped at subtotal + delivery charge by the caller; the credit
-- portion is attributed as least(p_discount, computed credit) because the
-- signature has no separate credit parameter (header assumption #1).
-- ----------------------------------------------------------------------------
create or replace function public.finalize_fieldflow_order(
 p_order_id bigint,p_items jsonb,p_subtotal numeric,p_delivery_charge numeric,p_discount numeric,
 p_total_amount numeric,p_jar_deposit_amount numeric,p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_order public.orders%rowtype; v_item jsonb; v_customer bigint;
 v_deposit_ref text; v_entry bigint; v_deposit_enabled boolean; v_deposit_rate numeric:=0; v_20l_qty integer:=0;
 v_items_subtotal numeric:=0; v_unit_price numeric; v_quantity integer;
 v_has_payments boolean:=false; v_payment_status text;
 v_credit_rate numeric:=0; v_credit_amount numeric:=0; v_credit_applied numeric:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_order_id is null then raise exception 'Order is required'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Order items are required'; end if;
 if p_subtotal is null or not (p_subtotal>=0 and p_subtotal<'Infinity'::numeric)
    or p_delivery_charge is null or not (p_delivery_charge>=0 and p_delivery_charge<'Infinity'::numeric)
    or p_discount is null or not (p_discount>=0 and p_discount<'Infinity'::numeric)
    or p_total_amount is null or not (p_total_amount>=0 and p_total_amount<'Infinity'::numeric)
    or p_jar_deposit_amount is null or not (p_jar_deposit_amount>=0 and p_jar_deposit_amount<'Infinity'::numeric)
    or p_jar_deposit_quantity is null or p_jar_deposit_quantity<0
    or p_empty_jars_received is null or p_empty_jars_received<0
 then raise exception 'Invalid order amounts or quantities'; end if;
 if p_discount>p_subtotal+p_delivery_charge+0.01 then
   raise exception 'Discount (%) cannot exceed subtotal + delivery charge (%); cap the discount including empty-jar credit before saving',
     p_discount,p_subtotal+p_delivery_charge;
 end if;
 if abs(p_total_amount-greatest(0,p_subtotal+p_delivery_charge-p_discount))>0.01 then
   raise exception 'Order total (%) does not match subtotal + delivery charge - discount (%)',
     p_total_amount,greatest(0,p_subtotal+p_delivery_charge-p_discount);
 end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
   if jsonb_typeof(v_item)<>'object'
      or coalesce(v_item->>'product_id','') !~ '^-?[0-9]+$'
      or coalesce(v_item->>'quantity','') !~ '^-?[0-9]+$'
      or coalesce(v_item->>'unit_price','') !~ '^-?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$'
   then raise exception 'Each order item requires a product, quantity and unit price'; end if;
   v_quantity:=(v_item->>'quantity')::integer;
   v_unit_price:=(v_item->>'unit_price')::numeric;
   if v_quantity<=0 then raise exception 'Order item quantity must be positive'; end if;
   if v_unit_price<0 then raise exception 'Order item unit price cannot be negative'; end if;
   v_items_subtotal:=v_items_subtotal+v_unit_price*v_quantity;
 end loop;
 if exists(select 1 from (select (value->>'product_id')::bigint id from jsonb_array_elements(p_items) group by 1 having count(*)>1) d) then
   raise exception 'Duplicate product in order items; refresh the POS and try again';
 end if;
 if abs(p_subtotal-v_items_subtotal)>0.01 then
   raise exception 'Subtotal (%) does not match the sum of order items (%)',p_subtotal,round(v_items_subtotal,2);
 end if;
 select * into v_order from public.orders where order_id=p_order_id for update;
 if not found then raise exception 'Order not found'; end if;
 if v_order.created_by is distinct from v_uid then raise exception 'You can only finalize an order created by your account'; end if;
 if v_order.order_status is null or v_order.order_status in ('delivered','cancelled','refunded') then raise exception 'This order can no longer be edited'; end if;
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
 select case when (s.setting_value->'inventory'->>'empty_jar_return_credit_per_jar') ~ '^[0-9]+(\.[0-9]+)?$'
             then (s.setting_value->'inventory'->>'empty_jar_return_credit_per_jar')::numeric else 0 end
   into v_credit_rate from public.app_settings s where s.setting_key='extended_settings';
 v_credit_rate:=greatest(0,coalesce(v_credit_rate,0));
 v_credit_amount:=round(greatest(0,p_empty_jars_received-v_20l_qty)*v_credit_rate,2);
 v_credit_applied:=least(p_discount,v_credit_amount);
 v_has_payments:=coalesce(v_order.amount_received,0)>0
   or v_order.payment_received_at is not null
   or coalesce(v_order.payment_status,'') in ('paid','partial');
 v_payment_status:=case when not v_has_payments then 'pending'
                        when coalesce(v_order.amount_received,0)>=p_total_amount-0.009 then 'paid'
                        else 'partial' end;
 update public.orders set subtotal=p_subtotal,delivery_charge=p_delivery_charge,discount=p_discount,total_amount=p_total_amount,
   jar_deposit_amount=p_jar_deposit_amount,jar_deposit_quantity=p_jar_deposit_quantity,empty_jars_received=p_empty_jars_received,
   jar_return_credit_amount=v_credit_amount,jar_return_credit_applied=v_credit_applied,
   amount_received=case when v_has_payments then coalesce(amount_received,0) else 0 end,
   payment_status=v_payment_status,
   payment_mode=case when v_has_payments then payment_mode else null end,
   payment_received_by=case when v_has_payments then payment_received_by else null end,
   payment_received_at=case when v_has_payments then payment_received_at else null end,
   updated_at=now()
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
 return jsonb_build_object('ok',true,'order_id',p_order_id,'total_amount',p_total_amount,
   'jar_deposit_amount',p_jar_deposit_amount,'jar_return_credit_amount',v_credit_amount,
   'jar_return_credit_applied',v_credit_applied,'payments_preserved',v_has_payments);
end; $$;

-- ----------------------------------------------------------------------------
-- Create + finalize wrapper. Admin guard runs before the order is created;
-- finalize re-checks everything inside the same transaction, so a rejected
-- finalize rolls the created order back too.
-- ----------------------------------------------------------------------------
create or replace function public.create_fieldflow_order_finalized(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text,p_delivery_date date,p_financial_items jsonb,p_subtotal numeric,
 p_delivery_charge numeric,p_discount numeric,p_total_amount numeric,p_jar_deposit_amount numeric,
 p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_result jsonb; v_final jsonb; v_order_id bigint;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role<>'admin' then raise exception 'Active admin access required'; end if;
 v_result:=public.create_fieldflow_order(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,p_notes,p_delivery_date);
 v_order_id:=(v_result->>'order_id')::bigint;
 if v_order_id is null then raise exception 'Order creation did not return an order ID'; end if;
 v_final:=public.finalize_fieldflow_order(v_order_id,p_financial_items,p_subtotal,p_delivery_charge,p_discount,p_total_amount,p_jar_deposit_amount,p_jar_deposit_quantity,p_empty_jars_received);
 return v_result||v_final||jsonb_build_object('finalized',true,'jar_deposit_amount',p_jar_deposit_amount);
end; $$;

-- ----------------------------------------------------------------------------
-- Delivery-staff order creation with optional jar deposit.
-- ----------------------------------------------------------------------------
create or replace function public.create_delivery_order_with_deposit(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text default null,p_discount numeric default 0,p_deposit_quantity integer default 0)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_result jsonb; v_order_id bigint; v_customer_id bigint; v_address_id bigint; v_role text; v_enabled boolean;
 v_rate numeric:=0; v_amount numeric:=0; v_20l_qty integer:=0; v_ref text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Order items are required'; end if;
 if p_discount is null or not (p_discount>=0 and p_discount<'Infinity'::numeric) then raise exception 'Discount cannot be negative'; end if;
 if p_deposit_quantity is null or p_deposit_quantity<0 then raise exception 'Deposit quantity cannot be negative'; end if;
 select coalesce((select (setting_value#>>'{}')::boolean from public.app_settings where setting_key='jar_deposit_enabled'),false),
   coalesce((select (setting_value->'inventory'->>'jar_deposit_amount')::numeric from public.app_settings where setting_key='extended_settings'),0)
 into v_enabled,v_rate;
 if p_deposit_quantity>0 and not v_enabled then raise exception 'Jar deposits are disabled in Settings'; end if;
 if p_deposit_quantity>0 and v_rate<=0 then raise exception 'Set the jar deposit amount in Settings first'; end if;
 select coalesce(sum((e.value->>'quantity')::integer),0)::integer into v_20l_qty
 from jsonb_array_elements(p_items) as e(value)
 join public.products p on p.product_id=(e.value->>'product_id')::bigint where p.jar_type='20L';
 if p_deposit_quantity>v_20l_qty then raise exception 'Deposit quantity cannot exceed the 20L jars in this order'; end if;
 v_result:=public.create_delivery_order(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,p_notes,p_discount);
 v_order_id:=(v_result->>'order_id')::bigint; v_customer_id:=(v_result->>'customer_id')::bigint; v_address_id:=(v_result->>'address_id')::bigint;
 if v_order_id is null or v_customer_id is null then raise exception 'Order creation did not return the expected IDs'; end if;
 update public.customer_addresses set is_default=false where customer_id=v_customer_id and address_id<>v_address_id;
 update public.customer_addresses set is_default=true where address_id=v_address_id;
 v_amount:=round(v_rate*p_deposit_quantity,2); v_ref:='Delivery POS jar deposit · Order #'||v_order_id;
 update public.orders set jar_deposit_amount=v_amount,jar_deposit_quantity=p_deposit_quantity where order_id=v_order_id;
 if v_amount>0 then
   insert into public.customer_account_entries(customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
   values(v_customer_id,now(),'deposit',v_amount,0,v_ref,'Refundable jar deposit due for '||p_deposit_quantity||' new jar(s).',v_uid);
 end if;
 return v_result||jsonb_build_object('jar_deposit_amount',v_amount,'jar_deposit_quantity',p_deposit_quantity);
end; $$;

-- ----------------------------------------------------------------------------
-- Save selling prices for every active product (admin only).
-- ----------------------------------------------------------------------------
create or replace function public.save_product_selling_prices(p_prices jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_item jsonb; v_id bigint; v_price numeric; v_updated integer:=0;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_prices is null or jsonb_typeof(p_prices)<>'array' then raise exception 'Price list must be an array'; end if;
 if jsonb_array_length(p_prices)=0 then raise exception 'No product prices supplied'; end if;
 for v_item in select value from jsonb_array_elements(p_prices) loop
   if jsonb_typeof(v_item)<>'object'
      or coalesce(v_item->>'product_id','') !~ '^-?[0-9]+$'
      or coalesce(v_item->>'selling_price','') !~ '^-?([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?$'
   then raise exception 'Each product requires a valid non-negative selling price'; end if;
 end loop;
 if exists(select 1 from (select (value->>'product_id')::bigint id,count(*) n from jsonb_array_elements(p_prices) group by 1 having count(*)>1) d) then raise exception 'Duplicate product in price list'; end if;
 for v_item in select value from jsonb_array_elements(p_prices) loop
   v_id:=(v_item->>'product_id')::bigint; v_price:=(v_item->>'selling_price')::numeric;
   if v_id is null or v_price is null or not (v_price>=0 and v_price<'Infinity'::numeric) then raise exception 'Each product requires a valid non-negative selling price'; end if;
   update public.products set selling_price=v_price where product_id=v_id and is_active=true;
   if not found then raise exception 'Active product % not found',v_id; end if;
   v_updated:=v_updated+1;
 end loop;
 if v_updated<>(select count(*) from public.products where is_active=true) then raise exception 'Price list must include every active product'; end if;
 return jsonb_build_object('ok',true,'updated',v_updated);
end; $$;

-- ----------------------------------------------------------------------------
-- Customer search for order creation. Delivery staff only see customers
-- assigned to their (non-cancelled/refunded) deliveries; LIKE wildcards in
-- the search term are escaped. Role is read directly from profiles instead
-- of private.current_user_role() so aliases/NULL are handled the same way
-- as every other RPC here.
-- ----------------------------------------------------------------------------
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
 if v_role='delivery_boy' and length(v_term)<2 then
   raise exception 'Enter at least 2 characters to search customers';
 end if;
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
 where (v_role='admin' or exists(select 1 from public.orders o where o.customer_id=c.customer_id and o.assigned_delivery_person=v_uid and o.order_status not in ('cancelled','refunded')))
   and (v_term='' or c.customer_name ilike v_pattern escape '\' or coalesce(c.contact_number,'') ilike v_pattern escape '\' or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\')
 order by c.customer_name limit 10;
end; $$;

-- ----------------------------------------------------------------------------
-- Delivery-staff refill completion (202612190003 body + role/NULL guards).
-- ----------------------------------------------------------------------------
create or replace function public.delivery_staff_complete_refill(
 p_jar_type text,p_quantity integer,p_cost_per_refill numeric default null,
 p_paid_by_staff boolean default false,p_payment_mode text default 'cash',p_remarks text default null)
returns bigint language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_refill bigint; v_cost numeric; v_total numeric; v_config_key text;
 v_paid_by_staff boolean:=coalesce(p_paid_by_staff,false);
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
   into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role is null or v_role<>'delivery_boy' then raise exception 'Active delivery staff access required'; end if;
 if p_jar_type is null or p_jar_type not in ('20L','5L') then raise exception 'Invalid jar type'; end if;
 if p_quantity is null or p_quantity<=0 then raise exception 'Quantity must be positive'; end if;
 if p_payment_mode is null or p_payment_mode not in ('cash','upi','bank','other') then raise exception 'Invalid payment mode'; end if;
 v_config_key:=case when p_jar_type='20L' then 'refill_cost_per_jar_20L' else 'refill_cost_per_jar_5L' end;
 select (setting_value#>>'{}')::numeric into v_cost from public.app_settings where setting_key=v_config_key and is_editable=true;
 if v_cost is null or not (v_cost>0 and v_cost<'Infinity'::numeric) then raise exception 'Set a positive % refill cost in Settings before recording refills',p_jar_type; end if;
 if p_cost_per_refill is not null and abs(p_cost_per_refill-v_cost)>0.005 then
   raise exception 'Refill cost is controlled by Settings. Current % rate is %',p_jar_type,v_cost;
 end if;
 v_total:=v_cost*p_quantity;
 v_refill:=private.create_refill(p_jar_type,p_quantity,v_uid,'employee',v_uid::text,v_cost,p_remarks);
 perform private.complete_refill(v_refill);
 if v_paid_by_staff and v_total>0 then
  insert into public.delivery_staff_cash_ledger(employee_id,entry_type,amount,payment_mode,reference,notes,related_refill_id,created_by)
  values(v_uid,'refill_paid_by_staff',v_total,p_payment_mode,'Refill #'||v_refill,
   coalesce(p_remarks,'Refill expense paid personally by delivery staff'),v_refill,v_uid);
 end if;
 return v_refill;
end; $$;

-- ----------------------------------------------------------------------------
-- Grants/revokes repeated for every recreated function (same posture as
-- 202612190001-003: authenticated only, finalize not directly callable).
-- ----------------------------------------------------------------------------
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
revoke all on function public.search_delivery_customers_for_order(text) from public,anon;
revoke all on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) from public,anon;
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
grant execute on function public.search_delivery_customers_for_order(text) to authenticated;
grant execute on function public.delivery_staff_complete_refill(text,integer,numeric,boolean,text,text) to authenticated;
revoke execute on function public.finalize_fieldflow_order(bigint,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from authenticated;
