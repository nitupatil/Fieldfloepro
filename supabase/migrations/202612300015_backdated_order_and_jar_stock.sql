-- 202612300015: jar stock 150 total (27 filled + 123 empty, central warehouse)
-- + admin backdated delivered order (no reserve, no jar movement, all dates = selected date, no WhatsApp claims)
begin;
-- Inventory: balances are view over jar_movements; set exactly once via marker remarks
do $$
begin
  if not exists(select 1 from public.jar_movements where remarks='AQ_STOCK_20261230_150_27') then
    insert into public.jar_movements(movement_type,jar_type,jar_condition,quantity,empty_delta,filled_delta,from_location_type,from_location_id,to_location_type,to_location_id,remarks)
    values('opening','20L','filled',27,0,27,null,null,'company',null,'AQ_STOCK_20261230_150_27'),
          ('opening','20L','empty',123,123,0,null,null,'company',null,'AQ_STOCK_20261230_150_27');
  end if;
  update public.jar_inventory set opening_filled_jars=27,opening_empty_jars=123 where jar_type='20L';
  if not found then insert into public.jar_inventory(jar_type,opening_filled_jars,opening_empty_jars) values('20L',27,123); end if;
end $$;

create or replace function public.create_backdated_order_finalized(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text,p_delivery_date date,p_financial_items jsonb,p_subtotal numeric,
 p_delivery_charge numeric,p_discount numeric,p_total_amount numeric,p_jar_deposit_amount numeric,
 p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_result jsonb; v_order_id bigint; v_ts timestamptz; c text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' else lower(trim(coalesce(p.role,''))) end into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_delivery_date is null or p_delivery_date > (now() at time zone 'Asia/Kolkata')::date then raise exception 'Select a past date for backdated entry'; end if;
 v_ts:=(p_delivery_date::timestamp + interval '12 hours') at time zone 'Asia/Kolkata';
 v_result:=public.create_fieldflow_order_finalized(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,coalesce(p_notes,'')||' | BACKDATED ENTRY',p_delivery_date,p_financial_items,p_subtotal,p_delivery_charge,p_discount,p_total_amount,p_jar_deposit_amount,p_jar_deposit_quantity,p_empty_jars_received);
 v_order_id:=(v_result->>'order_id')::bigint;
 -- No jar reserve / no stock deduction for backdated
 delete from public.inventory_reservations where order_id=v_order_id;
 delete from public.jar_movements where order_id=v_order_id;
 -- No WhatsApp for backdated: remove any claims/notifications created by triggers
 if to_regclass('public.whatsapp_customer_event_claims') is not null then execute 'delete from public.whatsapp_customer_event_claims where order_id=$1' using v_order_id; end if;
 if to_regclass('public.order_whatsapp_notifications') is not null then execute 'delete from public.order_whatsapp_notifications where order_id=$1' using v_order_id; end if;
 if to_regclass('public.whatsapp_receipt_sends') is not null then execute 'delete from public.whatsapp_receipt_sends where order_id=$1' using v_order_id; end if;
 -- Delivered + all order dates = selected date (dynamic optional columns)
 update public.orders set order_status='delivered' where order_id=v_order_id;
 foreach c in array array['order_date','delivery_date','scheduled_date','created_at','updated_at','delivered_at','assigned_at','confirmed_at','out_for_delivery_at'] loop
   if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name=c) then
     if c in ('order_date','delivery_date','scheduled_date') then execute format('update public.orders set %I=$1 where order_id=$2',c) using p_delivery_date,v_order_id; else execute format('update public.orders set %I=$1 where order_id=$2',c) using v_ts,v_order_id; end if;
   end if;
 end loop;
 -- Ledger / events dates = selected date
 if to_regclass('public.customer_account_entries') is not null then
   update public.customer_account_entries set entry_date=v_ts where reference ilike '%Order #'||v_order_id||'%' or notes ilike '%Order #'||v_order_id||'%';
 end if;
 if to_regclass('public.order_events') is not null and exists(select 1 from information_schema.columns where table_schema='public' and table_name='order_events' and column_name='created_at') then
   execute 'update public.order_events set created_at=$1 where order_id=$2' using v_ts,v_order_id;
 end if;
 return v_result||jsonb_build_object('backdated',true,'order_status','delivered','order_date',p_delivery_date,'jar_reserved',false,'whatsapp_sent',false);
end; $$;
revoke all on function public.create_backdated_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from public,anon;
grant execute on function public.create_backdated_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) to authenticated;
commit;
notify pgrst,'reload schema';
-- VERIFY
select location_type,jar_type,jar_condition,balance from public.jar_location_balances where location_type='company' order by jar_type,jar_condition;
select jar_type,opening_filled_jars,opening_empty_jars,opening_filled_jars+opening_empty_jars total from public.jar_inventory;
