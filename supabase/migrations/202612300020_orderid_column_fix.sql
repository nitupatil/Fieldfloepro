-- 202612300020: column "order_id" does not exist while saving (backdated).
-- Cause: create_backdated_order_finalized (015/018) deletes by order_id from
-- tables that have NO order_id column:
--   * public.jar_movements        (movement_type,jar_type,jar_condition,
--     quantity,empty_delta,filled_delta,from/to_location_*,remarks,created_by)
--   * public.whatsapp_receipt_sends (id,idempotency_key,customer_id,
--     template_name,recipient_number,status,detail,error_message,...)
-- and assumed order_id on whatsapp_customer_event_claims /
-- order_whatsapp_notifications / order_events without checking.
-- Fix: backdated RPC v3 - every optional cleanup runs ONLY if that table
-- actually has an order_id column (dynamic SQL), ledger date update only
-- if entry_date+reference/notes exist. Reserve-skip flag (018) and dedupe
-- guard (019) unchanged. Backdated still: no reserve, no stock deduction,
-- delivered, all dates = selected date, no WhatsApp.
begin;

create or replace function public.create_backdated_order_finalized(
 p_customer_name text,p_mobile text,p_full_address text,p_floor_number integer,p_lift_available boolean,
 p_items jsonb,p_notes text,p_delivery_date date,p_financial_items jsonb,p_subtotal numeric,
 p_delivery_charge numeric,p_discount numeric,p_total_amount numeric,p_jar_deposit_amount numeric,
 p_jar_deposit_quantity integer,p_empty_jars_received integer)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_result jsonb; v_order_id bigint; v_ts timestamptz; c text; t text;
begin
 if v_uid is null then raise exception 'Authentication required'; end if;
 select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' else lower(trim(coalesce(p.role,''))) end into v_role from public.profiles p where p.id=v_uid and p.is_active=true;
 if v_role<>'admin' then raise exception 'Active admin access required'; end if;
 if p_delivery_date is null or p_delivery_date > (now() at time zone 'Asia/Kolkata')::date then raise exception 'Select a past date for backdated entry'; end if;
 v_ts:=(p_delivery_date::timestamp + interval '12 hours') at time zone 'Asia/Kolkata';
 perform set_config('aquanic.backdated','1',true);
 v_result:=public.create_fieldflow_order_finalized(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,coalesce(p_notes,'')||' | BACKDATED ENTRY',p_delivery_date,p_financial_items,p_subtotal,p_delivery_charge,p_discount,p_total_amount,p_jar_deposit_amount,p_jar_deposit_quantity,p_empty_jars_received);
 perform set_config('aquanic.backdated','',true);
 v_order_id:=(v_result->>'order_id')::bigint;
 -- Cleanup ONLY where the table really has order_id (jar_movements and
 -- whatsapp_receipt_sends do not - that was the error).
 foreach t in array array['inventory_reservations','jar_movements','whatsapp_customer_event_claims','order_whatsapp_notifications','whatsapp_receipt_sends'] loop
   if exists(select 1 from information_schema.columns where table_schema='public' and table_name=t and column_name='order_id') then
     execute format('delete from public.%I where order_id=$1',t) using v_order_id;
   end if;
 end loop;
 update public.orders set order_status='delivered' where order_id=v_order_id;
 foreach c in array array['order_date','delivery_date','scheduled_date','created_at','updated_at','delivered_at','assigned_at','confirmed_at','out_for_delivery_at'] loop
   if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name=c) then
     if c in ('order_date','delivery_date','scheduled_date') then execute format('update public.orders set %I=$1 where order_id=$2',c) using p_delivery_date,v_order_id; else execute format('update public.orders set %I=$1 where order_id=$2',c) using v_ts,v_order_id; end if;
   end if;
 end loop;
 if exists(select 1 from information_schema.columns where table_schema='public' and table_name='customer_account_entries' and column_name='entry_date')
    and exists(select 1 from information_schema.columns where table_schema='public' and table_name='customer_account_entries' and column_name='reference') then
   update public.customer_account_entries set entry_date=v_ts where reference ilike '%Order #'||v_order_id||'%';
 end if;
 if exists(select 1 from information_schema.columns where table_schema='public' and table_name='order_events' and column_name='created_at')
    and exists(select 1 from information_schema.columns where table_schema='public' and table_name='order_events' and column_name='order_id') then
   execute 'update public.order_events set created_at=$1 where order_id=$2' using v_ts,v_order_id;
 end if;
 return v_result||jsonb_build_object('backdated',true,'order_status','delivered','order_date',p_delivery_date,'jar_reserved',false,'whatsapp_sent',false);
end; $$;
revoke all on function public.create_backdated_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) from public,anon;
grant execute on function public.create_backdated_order_finalized(text,text,text,integer,boolean,jsonb,text,date,jsonb,numeric,numeric,numeric,numeric,numeric,integer,integer) to authenticated;
commit;
notify pgrst,'reload schema';

-- VERIFY: which cleanup tables actually have order_id (expect jar_movements
-- and whatsapp_receipt_sends = false, inventory_reservations = true)
select t as table_name,
  exists(select 1 from information_schema.columns c where c.table_schema='public' and c.table_name=t and c.column_name='order_id') as has_order_id
from unnest(array['inventory_reservations','jar_movements','whatsapp_customer_event_claims','order_whatsapp_notifications','whatsapp_receipt_sends','order_events','customer_account_entries']) t;
