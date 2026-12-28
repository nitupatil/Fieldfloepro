-- Razorpay dynamic UPI QR collections (Delivery page: order payment + settlement).
-- Apply in Supabase SQL editor BEFORE deploying the razorpay-qr Edge Function.
-- Secrets live only in Edge Function secrets, never in this file or the frontend:
--   RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET, RAZORPAY_WEBHOOK_SECRET
-- (SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY are provided by Supabase automatically.)

create table if not exists public.razorpay_qr_collections (
  id uuid primary key default gen_random_uuid(),
  context text not null check (context in ('order','settlement')),
  order_id bigint references public.orders(order_id),
  customer_id bigint references public.customers(customer_id),
  amount_paise bigint not null check (amount_paise > 0),
  order_part numeric not null default 0 check (order_part >= 0),
  deposit_part numeric not null default 0 check (deposit_part >= 0),
  razorpay_qr_id text unique,
  razorpay_payment_id text unique,
  image_url text,
  short_url text,
  status text not null default 'created'
    check (status in ('created','paid','recorded','expired','failed')),
  created_by uuid,
  expires_at timestamptz,
  paid_at timestamptz,
  recorded_at timestamptz,
  order_payment_id bigint,
  deposit_entry_id bigint,
  raw jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists razorpay_qr_collections_order_idx
  on public.razorpay_qr_collections(order_id, created_at desc);
create index if not exists razorpay_qr_collections_customer_idx
  on public.razorpay_qr_collections(customer_id, created_at desc);

-- Service-role only: no anon/authenticated policies. The Edge Function is the
-- only reader/writer; the frontend talks to the Edge Function with the
-- staff member's own JWT.
alter table public.razorpay_qr_collections enable row level security;
revoke all on public.razorpay_qr_collections from public, anon, authenticated;

-- Idempotent recorder: called by the Edge Function (service role) from the
-- Razorpay webhook (qr_code.credited) and from status polling. Whichever
-- arrives first records; every later call returns duplicate=true and posts
-- nothing again. Split: order_part -> order_payments + orders.amount_received,
-- deposit_part -> customer_account_entries credit (jar deposit).
-- No delivery_staff_cash_ledger row: Razorpay money lands in the bank, the
-- delivery person does not owe it as cash payable to admin.
create or replace function public.record_razorpay_qr_payment(
  p_qr_id text, p_payment_id text, p_amount_paise bigint, p_raw jsonb default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_row public.razorpay_qr_collections%rowtype;
  v_order record; v_new_received numeric; v_status text;
  v_cols text; v_vals text; v_payment_id bigint; v_entry_id bigint;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Access denied: service role only';
  end if;
  select * into v_row from public.razorpay_qr_collections
   where razorpay_qr_id = p_qr_id for update;
  if not found then raise exception 'QR collection not found'; end if;
  if v_row.status = 'recorded' then
    return jsonb_build_object('duplicate', true, 'collection_id', v_row.id,
      'order_id', v_row.order_id, 'customer_id', v_row.customer_id,
      'amount', v_row.amount_paise / 100.0,
      'order_part', v_row.order_part, 'deposit_part', v_row.deposit_part,
      'razorpay_payment_id', v_row.razorpay_payment_id);
  end if;
  if p_amount_paise is distinct from v_row.amount_paise then
    raise exception 'Amount mismatch: QR was for % paise, payment is % paise',
      v_row.amount_paise, p_amount_paise;
  end if;
  if exists (select 1 from public.razorpay_qr_collections
              where razorpay_payment_id = p_payment_id and id <> v_row.id) then
    raise exception 'Payment % already recorded against another QR', p_payment_id;
  end if;

  if v_row.order_part > 0 and v_row.order_id is not null then
    select * into v_order from public.orders where order_id = v_row.order_id for update;
    if not found then raise exception 'Order not found'; end if;
    v_cols := 'order_id,amount,payment_mode,payment_reference,received_at,notes';
    v_vals := '$1,$2,$3,$4,$5,$6';
    if exists (select 1 from information_schema.columns where table_schema='public'
               and table_name='order_payments' and column_name='customer_id') then
      v_cols := v_cols || ',customer_id';
      v_vals := v_vals || ',' || coalesce(v_order.customer_id::text,'null');
    end if;
    if exists (select 1 from information_schema.columns where table_schema='public'
               and table_name='order_payments'
               and column_name in ('received_by','created_by','collected_by')) then
      select v_cols || ',' || column_name into v_cols from information_schema.columns
       where table_schema='public' and table_name='order_payments'
         and column_name in ('received_by','created_by','collected_by') limit 1;
      v_vals := v_vals || ',' || coalesce('''' || v_row.created_by::text || '''::uuid','null');
    end if;
    execute format('insert into public.order_payments(%s) values(%s) returning payment_id', v_cols, v_vals)
      into v_payment_id
      using v_row.order_id, v_row.order_part, 'upi', p_payment_id, now(),
            'Razorpay QR payment · Order #' || v_row.order_id ||
            ' · QR ' || p_qr_id || ' [idem:razorpay:' || p_payment_id || ']';
    v_new_received := least(round(coalesce(v_order.total_amount,0),2),
                            round(coalesce(v_order.amount_received,0) + v_row.order_part, 2));
    v_status := case when v_new_received >= coalesce(v_order.total_amount,0) - 0.009
                          and v_new_received > 0 then 'paid'
                     when v_new_received > 0 then 'partial' else 'unpaid' end;
    update public.orders
       set amount_received = v_new_received, payment_status = v_status,
           payment_mode = 'upi', payment_received_by = v_row.created_by,
           payment_received_at = now(), updated_at = now()
     where order_id = v_row.order_id;
  end if;

  if v_row.deposit_part > 0 and v_row.customer_id is not null then
    insert into public.customer_account_entries
      (customer_id, entry_date, entry_type, debit, credit, reference, notes, created_by)
    values (v_row.customer_id, now(), 'deposit', 0, v_row.deposit_part,
      'Jar deposit received · Razorpay ' || p_payment_id,
      'Jar deposit collected via Razorpay QR' ||
        case when v_row.order_id is not null then ' with order #' || v_row.order_id else '' end ||
        ' · QR ' || p_qr_id, v_row.created_by)
    returning entry_id into v_entry_id;
  end if;

  update public.razorpay_qr_collections
     set status = 'recorded', razorpay_payment_id = p_payment_id,
         paid_at = coalesce(paid_at, now()), recorded_at = now(),
         order_payment_id = v_payment_id, deposit_entry_id = v_entry_id,
         raw = coalesce(p_raw, raw), updated_at = now()
   where id = v_row.id;

  return jsonb_build_object('duplicate', false, 'collection_id', v_row.id,
    'order_id', v_row.order_id, 'customer_id', v_row.customer_id,
    'amount', v_row.amount_paise / 100.0,
    'order_part', v_row.order_part, 'deposit_part', v_row.deposit_part,
    'razorpay_payment_id', p_payment_id, 'order_payment_id', v_payment_id,
    'deposit_entry_id', v_entry_id);
end $$;
revoke all on function public.record_razorpay_qr_payment(text,text,bigint,jsonb)
  from public, anon, authenticated;
grant execute on function public.record_razorpay_qr_payment(text,text,bigint,jsonb)
  to service_role;

-- Edge Function (service role) must be able to read/write; reload
-- PostgREST schema cache so the new table/columns are visible via REST.
grant all on public.razorpay_qr_collections to service_role;
notify pgrst, 'reload schema';
