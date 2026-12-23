-- ============================================================================
-- RETEST FIXES (2026-12-24) -- apply AFTER 202612240001 + 202612240002
-- ============================================================================
-- NOT applied live by its author. Apply order: 001, 002, then this file.
-- Fixes:
--  A. POS duplicate address, second constraint
--     "customer_addresses_customer_id_address_key" (002 dropped only the
--     ..._address_floor_has_lift_key one). Drops EVERY unique constraint /
--     unique index on customer_addresses that involves an address column
--     (except the primary key), dynamically, and replaces the dedupe
--     trigger with a column-name-tolerant version (full_address or address)
--     that normalises case/whitespace, repoints orders, preserves
--     is_default and deletes the duplicate at commit.
--  B. Admin "Record payment" for a delivered order:
--     public.record_admin_order_payment(...) with active admin/staff role
--     guard (delivery staff only for their assigned order), amount > 0 and
--     <= order balance (overpay rejected), idempotency key, inserts one
--     order_payments row, updates orders.amount_received/payment_status/
--     payment_mode/payment_received_*, staff cash ledger row only when the
--     collector is delivery staff. No customer_account_entries credit is
--     posted: the shared balance definition counts order_payments, so an
--     entry would double-count. Returns new balance as jsonb.
--  C. delivered_at IST: trigger stamps delivered_at on transition to
--     delivered (timestamptz: now(); date column: Asia/Kolkata date), so
--     the dashboard chart buckets by IST calendar day, not UTC.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- A1. Drop all address-blocking unique constraints / indexes dynamically.
-- ----------------------------------------------------------------------------
do $$
declare r record;
begin
  for r in
    select c.conname
      from pg_catalog.pg_constraint c
      join pg_catalog.pg_class t on t.oid = c.conrelid
      join pg_catalog.pg_namespace n on n.oid = t.relnamespace
     where n.nspname = 'public' and t.relname = 'customer_addresses'
       and c.contype = 'u'
       and exists (
         select 1 from unnest(c.conkey) k
         join pg_catalog.pg_attribute a on a.attrelid = t.oid and a.attnum = k
         where a.attname in ('full_address','address','floor_number','lift_available','address_label','google_location_link'))
  loop
    raise notice 'Dropping unique constraint % on customer_addresses', r.conname;
    execute format('alter table public.customer_addresses drop constraint %I', r.conname);
  end loop;

  for r in
    select i.relname as indexname
      from pg_catalog.pg_index x
      join pg_catalog.pg_class t on t.oid = x.indrelid
      join pg_catalog.pg_class i on i.oid = x.indexrelid
      join pg_catalog.pg_namespace n on n.oid = t.relnamespace
     where n.nspname = 'public' and t.relname = 'customer_addresses'
       and x.indisunique and not x.indisprimary
       and not exists (select 1 from pg_catalog.pg_constraint c where c.conindid = x.indexrelid)
       and exists (
         select 1 from unnest(x.indkey) k
         join pg_catalog.pg_attribute a on a.attrelid = t.oid and a.attnum = k
         where a.attname in ('full_address','address','floor_number','lift_available','address_label','google_location_link'))
  loop
    raise notice 'Dropping unique index % on customer_addresses', r.indexname;
    execute format('drop index if exists public.%I', r.indexname);
  end loop;
end $$;

-- A2. Column-tolerant dedupe trigger (replaces 002 version).
create or replace function public.dedupe_customer_address()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_new jsonb := to_jsonb(new);
  v_addr text := lower(regexp_replace(btrim(coalesce(v_new->>'full_address', v_new->>'address', '')), '\s+', ' ', 'g'));
  v_col text; v_keep bigint;
begin
  if v_addr = '' then return null; end if;
  select column_name into v_col from information_schema.columns
   where table_schema='public' and table_name='customer_addresses'
     and column_name in ('full_address','address')
   order by case column_name when 'full_address' then 0 else 1 end limit 1;
  if v_col is null then return null; end if;
  execute format(
    'select address_id from public.customer_addresses
      where customer_id = $1 and address_id < $2
        and lower(regexp_replace(btrim(coalesce(%I,'''')), ''\s+'', '' '', ''g'')) = $3
      order by is_default desc, address_id limit 1', v_col)
    into v_keep using new.customer_id, new.address_id, v_addr;
  if v_keep is null then return null; end if;
  begin
    update public.orders set address_id = v_keep where address_id = new.address_id;
  exception when undefined_column then null; end;
  if coalesce((v_new->>'is_default')::boolean, false) then
    update public.customer_addresses set is_default = false
     where customer_id = new.customer_id and address_id <> v_keep;
    update public.customer_addresses set is_default = true where address_id = v_keep;
  end if;
  delete from public.customer_addresses where address_id = new.address_id;
  return null;
end $$;
revoke all on function public.dedupe_customer_address() from public, anon, authenticated;
drop trigger if exists trg_dedupe_customer_address on public.customer_addresses;
create constraint trigger trg_dedupe_customer_address
  after insert on public.customer_addresses
  deferrable initially deferred
  for each row execute function public.dedupe_customer_address();

-- ----------------------------------------------------------------------------
-- B. Admin record payment for a delivered order.
-- ----------------------------------------------------------------------------
create or replace function public.record_admin_order_payment(
  p_order_id bigint, p_amount numeric, p_payment_mode text default 'cash',
  p_reference text default null, p_notes text default null,
  p_received_at timestamptz default null, p_idempotency_key text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_name text; v_order record;
  v_paid_rows numeric; v_paid numeric; v_balance numeric; v_new_paid numeric;
  v_payment_id bigint; v_cols text; v_vals text; v_existing bigint;
  v_received timestamptz := coalesce(p_received_at, now());
  v_notes text := nullif(trim(coalesce(p_notes,'')),'');
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin'
           when 'delivery_staff' then 'delivery_boy'
           else lower(trim(coalesce(p.role,''))) end, p.full_name
    into v_role, v_name
    from public.profiles p where p.id = v_uid and p.is_active = true;
  if v_role is null or v_role not in ('admin','delivery_boy') then
    raise exception 'Access denied: only active admin or delivery staff can record payments';
  end if;
  if p_amount is null or not (p_amount > 0 and p_amount < 'Infinity'::numeric) then
    raise exception 'Amount must be greater than zero';
  end if;
  if p_payment_mode is null or p_payment_mode not in ('cash','upi','bank','other') then
    raise exception 'Invalid payment mode';
  end if;
  select * into v_order from public.orders where order_id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if v_role = 'delivery_boy' and v_order.assigned_delivery_person is distinct from v_uid then
    raise exception 'You can only record payments for orders assigned to you';
  end if;
  if lower(coalesce(v_order.order_status,'')) <> 'delivered' then
    raise exception 'Payment can be recorded only for a delivered order (current status: %)', v_order.order_status;
  end if;
  -- Idempotent retry: same key returns the original payment, no double post.
  if nullif(trim(coalesce(p_idempotency_key,'')),'') is not null then
    select payment_id into v_existing from public.order_payments
     where order_id = p_order_id
       and notes like '%[idem:' || trim(p_idempotency_key) || ']%' limit 1;
    if v_existing is not null then
      select coalesce(sum(amount),0) into v_paid_rows from public.order_payments where order_id = p_order_id;
      v_paid := greatest(coalesce(v_order.amount_received,0), v_paid_rows);
      return jsonb_build_object('payment_id', v_existing, 'order_id', p_order_id,
        'amount_received', v_paid, 'balance', greatest(0, round(v_order.total_amount - v_paid, 2)),
        'duplicate', true);
    end if;
    v_notes := coalesce(v_notes || ' ', '') || '[idem:' || trim(p_idempotency_key) || ']';
  end if;
  select coalesce(sum(amount),0) into v_paid_rows from public.order_payments where order_id = p_order_id;
  -- Legacy amount_received may exceed payment rows; never collect twice.
  v_paid := greatest(coalesce(v_order.amount_received,0), v_paid_rows);
  v_balance := round(coalesce(v_order.total_amount,0) - v_paid, 2);
  if v_balance <= 0.009 then raise exception 'Order #% is already fully paid', p_order_id; end if;
  if p_amount > v_balance + 0.009 then
    raise exception 'Amount % exceeds order balance %', p_amount, v_balance;
  end if;
  v_new_paid := round(v_paid + p_amount, 2);

  -- Insert payment row, tolerating optional live columns.
  v_cols := 'order_id,amount,payment_mode,payment_reference,received_at,notes';
  v_vals := '$1,$2,$3,$4,$5,$6';
  if exists (select 1 from information_schema.columns where table_schema='public'
             and table_name='order_payments' and column_name='customer_id') then
    v_cols := v_cols || ',customer_id'; v_vals := v_vals || ',' || coalesce(v_order.customer_id::text,'null');
  end if;
  if exists (select 1 from information_schema.columns where table_schema='public'
             and table_name='order_payments' and column_name in ('received_by','created_by','collected_by')) then
    select v_cols || ',' || column_name into v_cols from information_schema.columns
     where table_schema='public' and table_name='order_payments'
       and column_name in ('received_by','created_by','collected_by') limit 1;
    v_vals := v_vals || ',''' || v_uid::text || '''::uuid';
  end if;
  execute format('insert into public.order_payments(%s) values(%s) returning payment_id', v_cols, v_vals)
    into v_payment_id
    using p_order_id, p_amount, p_payment_mode, nullif(trim(coalesce(p_reference,'')),''), v_received,
          coalesce(v_notes, 'Payment recorded by ' || coalesce(v_name,'admin') || ' (' || v_role || ')');

  update public.orders
     set amount_received = v_new_paid,
         payment_status = case when v_new_paid >= coalesce(total_amount,0) - 0.009 then 'paid' else 'partial' end,
         payment_mode = p_payment_mode,
         payment_received_by = v_uid,
         payment_received_at = v_received,
         updated_at = now()
   where order_id = p_order_id;

  if v_role = 'delivery_boy' then
    insert into public.delivery_staff_cash_ledger
      (employee_id, entry_date, entry_type, amount, payment_mode, reference, notes, created_by)
    values (v_uid, v_received, 'customer_collection', p_amount, p_payment_mode,
      coalesce(nullif(trim(coalesce(p_reference,'')),''), 'Order #' || p_order_id),
      'Order payment collected by delivery staff · Order #' || p_order_id, v_uid);
  end if;

  return jsonb_build_object('payment_id', v_payment_id, 'order_id', p_order_id,
    'customer_id', v_order.customer_id, 'amount', p_amount,
    'amount_received', v_new_paid,
    'balance', greatest(0, round(coalesce(v_order.total_amount,0) - v_new_paid, 2)),
    'payment_status', case when v_new_paid >= coalesce(v_order.total_amount,0) - 0.009 then 'paid' else 'partial' end,
    'duplicate', false);
end $$;
revoke all on function public.record_admin_order_payment(bigint,numeric,text,text,text,timestamptz,text) from public, anon;
grant execute on function public.record_admin_order_payment(bigint,numeric,text,text,text,timestamptz,text) to authenticated;

-- ----------------------------------------------------------------------------
-- C. Stamp delivered_at in IST on transition to delivered.
-- ----------------------------------------------------------------------------
create or replace function public.stamp_order_delivered_at()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare v_type text;
begin
  if lower(coalesce(new.order_status,'')) = 'delivered'
     and lower(coalesce(old.order_status,'')) <> 'delivered' then
    select data_type into v_type from information_schema.columns
     where table_schema='public' and table_name='orders' and column_name='delivered_at';
    if v_type = 'date' then
      new.delivered_at := (now() at time zone 'Asia/Kolkata')::date;
    elsif v_type is not null then
      new.delivered_at := now();
    end if;
  end if;
  return new;
end $$;
revoke all on function public.stamp_order_delivered_at() from public, anon, authenticated;
do $$
begin
  if exists (select 1 from information_schema.columns where table_schema='public'
             and table_name='orders' and column_name='delivered_at') then
    drop trigger if exists trg_stamp_order_delivered_at on public.orders;
    create trigger trg_stamp_order_delivered_at
      before update of order_status on public.orders
      for each row execute function public.stamp_order_delivered_at();
  else
    raise warning 'orders.delivered_at missing: dashboard chart will fall back to order_date';
  end if;
end $$;

-- ============================================================================
-- POST-APPLY VERIFICATION (manual, read-only first):
--   select conname from pg_constraint c join pg_class t on t.oid=c.conrelid
--    where t.relname='customer_addresses' and c.contype in ('u','p');
--   select column_name,data_type from information_schema.columns
--    where table_schema='public' and table_name in ('orders','order_payments','customer_addresses')
--    order by table_name,ordinal_position;
--   -- App retest (dummy data):
--   --  1. POS order for TEST QA Customer #10, saved Address 1, twice: both
--   --     succeed, one customer_addresses row for that address.
--   --  2. Orders -> Order #35 (delivered, ₹90 due) -> Record payment ₹90
--   --     cash: balance ₹0, payment_status paid, one order_payments row;
--   --     retry/overpay attempt is rejected; Dashboard/Accounts/Customers
--   --     receivable drops by ₹90 everywhere.
--   --  3. Partial payment on another dummy delivered order, then remainder.
--   --  4. Dashboard chart shows today (IST) bar; Accounts statement for
--   --     customer #10 shows jar deposit held ₹300.
-- ============================================================================
