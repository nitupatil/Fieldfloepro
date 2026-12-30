-- 202612300018: backdated entry duplicate-key fix
-- Error: duplicate key violates inventory_reservations_order_item_id_key
-- Cause: backdated order went through normal create, whose reserve trigger
-- inserted a reservation (unique per order_item); any second reserve attempt
-- for the same order_item (inner create / duplicate trigger / retry) then
-- violated the unique key, and the old trigger also doubled quantity when a
-- reservation already existed. Backdated must reserve NOTHING.
-- Fix: (1) backdated RPC sets a transaction-local flag, reserve trigger
-- skips entirely; (2) reserve trigger is idempotent upsert with exact
-- quantity; (3) stray duplicate reserve triggers on order_items dropped.
begin;

create or replace function private.reserve_jars_on_order_item_insert()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_jar_type text; v_status text; v_balance integer; v_reserved_others integer;
begin
  -- Backdated entry: no reserve, no stock check, ever.
  if coalesce(current_setting('aquanic.backdated', true),'')='1' then
    return new;
  end if;
  if new.quantity is null or new.quantity<=0 then return new; end if;
  select p.jar_type into v_jar_type from public.products p where p.product_id=new.product_id;
  if v_jar_type is null or trim(v_jar_type)='' then return new; end if;
  select o.order_status into v_status from public.orders o where o.order_id=new.order_id;
  if v_status is null or v_status in ('delivered','cancelled','refunded') then return new; end if;
  perform pg_advisory_xact_lock(hashtext('jar_reserve:'||v_jar_type));
  v_balance:=private.warehouse_filled_balance(v_jar_type);
  select coalesce(sum(r.quantity),0)::integer into v_reserved_others
  from public.inventory_reservations r
  where r.status='reserved' and r.jar_type=v_jar_type
    and r.order_item_id is distinct from new.order_item_id;
  if v_balance - v_reserved_others < new.quantity then
    raise exception 'Insufficient filled % jars. Available: %', v_jar_type,
      greatest(v_balance - v_reserved_others,0);
  end if;
  -- One reservation per order_item (unique key): upsert exact quantity,
  -- never insert a second row, never double-count an existing one.
  insert into public.inventory_reservations(order_id,order_item_id,jar_type,quantity,status)
  values(new.order_id,new.order_item_id,v_jar_type,new.quantity,'reserved')
  on conflict (order_item_id) do update
    set order_id=excluded.order_id, jar_type=excluded.jar_type,
        quantity=excluded.quantity, status='reserved';
  return new;
end; $$;

-- Drop any other reserve trigger on order_items (duplicate firing = duplicate key)
do $$
declare t record;
begin
  for t in
    select tg.tgname from pg_trigger tg
    join pg_class c on c.oid=tg.tgrelid
    join pg_namespace n on n.oid=c.relnamespace
    join pg_proc p on p.oid=tg.tgfoid
    where n.nspname='public' and c.relname='order_items' and not tg.tgisinternal
      and p.proname ilike '%reserve%'
      and tg.tgname<>'trg_reserve_jars_on_order_item_insert'
  loop
    execute format('drop trigger if exists %I on public.order_items', t.tgname);
    raise notice 'dropped duplicate reserve trigger %', t.tgname;
  end loop;
end $$;

drop trigger if exists trg_reserve_jars_on_order_item_insert on public.order_items;
create trigger trg_reserve_jars_on_order_item_insert
  after insert on public.order_items
  for each row execute function private.reserve_jars_on_order_item_insert();

-- Backdated RPC v2: flag set BEFORE inner create so no reservation is made;
-- reservations/jar movements still deleted after as belt-and-braces.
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
 perform set_config('aquanic.backdated','1',true);
 v_result:=public.create_fieldflow_order_finalized(p_customer_name,p_mobile,p_full_address,p_floor_number,p_lift_available,p_items,coalesce(p_notes,'')||' | BACKDATED ENTRY',p_delivery_date,p_financial_items,p_subtotal,p_delivery_charge,p_discount,p_total_amount,p_jar_deposit_amount,p_jar_deposit_quantity,p_empty_jars_received);
 perform set_config('aquanic.backdated','',true);
 v_order_id:=(v_result->>'order_id')::bigint;
 delete from public.inventory_reservations where order_id=v_order_id;
 delete from public.jar_movements where order_id=v_order_id;
 if to_regclass('public.whatsapp_customer_event_claims') is not null then execute 'delete from public.whatsapp_customer_event_claims where order_id=$1' using v_order_id; end if;
 if to_regclass('public.order_whatsapp_notifications') is not null then execute 'delete from public.order_whatsapp_notifications where order_id=$1' using v_order_id; end if;
 if to_regclass('public.whatsapp_receipt_sends') is not null then execute 'delete from public.whatsapp_receipt_sends where order_id=$1' using v_order_id; end if;
 update public.orders set order_status='delivered' where order_id=v_order_id;
 foreach c in array array['order_date','delivery_date','scheduled_date','created_at','updated_at','delivered_at','assigned_at','confirmed_at','out_for_delivery_at'] loop
   if exists(select 1 from information_schema.columns where table_schema='public' and table_name='orders' and column_name=c) then
     if c in ('order_date','delivery_date','scheduled_date') then execute format('update public.orders set %I=$1 where order_id=$2',c) using p_delivery_date,v_order_id; else execute format('update public.orders set %I=$1 where order_id=$2',c) using v_ts,v_order_id; end if;
   end if;
 end loop;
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
-- VERIFY: exactly one reserve trigger; backdated orders have no reservations
select tg.tgname, p.proname from pg_trigger tg
join pg_class c on c.oid=tg.tgrelid join pg_namespace n on n.oid=c.relnamespace
join pg_proc p on p.oid=tg.tgfoid
where n.nspname='public' and c.relname='order_items' and not tg.tgisinternal;
