-- Admin payment-method toggles + Razorpay Payment Link collections.
-- Run in Supabase SQL editor AFTER 202612280002_razorpay_qr_collections.sql.
--
-- Settings > Payment methods (admin only page) saves toggles in
-- app_settings key 'payment_methods_enabled'. Delivery page hides OFF
-- methods and the razorpay-qr Edge Function re-checks server-side, so an
-- OFF method cannot create a QR/payment link even if the UI is bypassed.
-- Defaults: everything ON until admin changes it.

insert into public.app_settings
  (setting_key, setting_value, setting_category, is_editable)
values (
  'payment_methods_enabled',
  '{"upi_qr":true,"credit_card":true,"debit_card":true,"netbanking":true,"wallet":true,"cod":true}'::jsonb,
  'payment',
  true
)
on conflict (setting_key) do nothing;

-- Collections now cover UPI QR and Payment Links (card/netbanking/wallet).
alter table public.razorpay_qr_collections
  add column if not exists channel text not null default 'qr'
    check (channel in ('qr','link')),
  add column if not exists payment_method text
    check (payment_method in ('upi_qr','credit_card','debit_card','netbanking','wallet')),
  add column if not exists razorpay_link_id text unique;

-- Recorder now stores the actual payment mode (upi/card/netbanking/wallet)
-- instead of always 'upi'. Same idempotency: first caller records, every
-- later webhook/poll returns duplicate=true and posts nothing again.
-- Payment links store their plink_ id in razorpay_qr_id, so this one
-- recorder serves QR and links.
drop function if exists public.record_razorpay_qr_payment(text,text,bigint,jsonb);
create or replace function public.record_razorpay_qr_payment(
  p_qr_id text, p_payment_id text, p_amount_paise bigint,
  p_raw jsonb default null, p_method text default 'upi')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_row public.razorpay_qr_collections%rowtype;
  v_order record; v_new_received numeric; v_status text;
  v_cols text; v_vals text; v_payment_id bigint; v_entry_id bigint;
  v_mode text := case when p_method in ('upi','card','netbanking','wallet')
                      then p_method else 'upi' end;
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
      using v_row.order_id, v_row.order_part, v_mode, p_payment_id, now(),
            'Razorpay ' || v_mode || ' payment · Order #' || v_row.order_id ||
            ' · ' || p_qr_id || ' [idem:razorpay:' || p_payment_id || ']';
    v_new_received := least(round(coalesce(v_order.total_amount,0),2),
                            round(coalesce(v_order.amount_received,0) + v_row.order_part, 2));
    v_status := case when v_new_received >= coalesce(v_order.total_amount,0) - 0.009
                          and v_new_received > 0 then 'paid'
                     when v_new_received > 0 then 'partial' else 'unpaid' end;
    update public.orders
       set amount_received = v_new_received, payment_status = v_status,
           payment_mode = v_mode, payment_received_by = v_row.created_by,
           payment_received_at = now(), updated_at = now()
     where order_id = v_row.order_id;
  end if;

  if v_row.deposit_part > 0 and v_row.customer_id is not null then
    insert into public.customer_account_entries
      (customer_id, entry_date, entry_type, debit, credit, reference, notes, created_by)
    values (v_row.customer_id, now(), 'deposit', 0, v_row.deposit_part,
      'Jar deposit received · Razorpay ' || p_payment_id,
      'Jar deposit collected via Razorpay ' || v_mode ||
        case when v_row.order_id is not null then ' with order #' || v_row.order_id else '' end ||
        ' · ' || p_qr_id, v_row.created_by)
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
revoke all on function public.record_razorpay_qr_payment(text,text,bigint,jsonb,text)
  from public, anon, authenticated;
grant execute on function public.record_razorpay_qr_payment(text,text,bigint,jsonb,text)
  to service_role;

-- Edge Function (service role) must be able to read/write; reload
-- PostgREST schema cache so the new table/columns are visible via REST.
grant all on public.razorpay_qr_collections to service_role;
notify pgrst, 'reload schema';
