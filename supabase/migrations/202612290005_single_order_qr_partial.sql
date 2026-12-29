-- Single-order QR part payment with credit applied.
-- Recorder only: allocation gross may be below order due; remaining
-- order/deposit balance stays receivable. Exact multi-order settlement
-- validation remains in the razorpay-qr Edge Function (partial_single
-- is accepted for one allocation on the same order only).
-- Razorpay recorder: multi-order settlement allocations, same idempotency.
create or replace function public.record_razorpay_qr_payment(
  p_qr_id text, p_payment_id text, p_amount_paise bigint,
  p_raw jsonb default null, p_method text default 'upi')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_row public.razorpay_qr_collections%rowtype;
  v_alloc jsonb; v_order record; v_order_part numeric; v_deposit_part numeric;
  v_payment_id bigint; v_entry_id bigint; v_first_payment bigint; v_first_entry bigint;
  v_cols text; v_vals text; v_settlement_id bigint;
  v_credit_part numeric; v_credit_sum numeric := 0; v_credit_available numeric;
  v_credit_entry_id bigint; v_cash_order numeric; v_cash_deposit numeric; v_credit_order numeric; v_gross numeric := 0;
  v_mode text := case when p_method in ('upi','card','netbanking','wallet') then p_method else 'upi' end;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Access denied: service role only';
  end if;
  select * into v_row from public.razorpay_qr_collections
   where razorpay_qr_id = p_qr_id for update;
  if not found then raise exception 'QR collection not found'; end if;
  if v_row.status = 'recorded' then
    return jsonb_build_object('duplicate',true,'collection_id',v_row.id,
      'order_id',v_row.order_id,'customer_id',v_row.customer_id,
      'amount',v_row.amount_paise/100.0,'order_part',v_row.order_part,
      'deposit_part',v_row.deposit_part,'razorpay_payment_id',v_row.razorpay_payment_id);
  end if;
  if p_amount_paise is distinct from v_row.amount_paise then
    raise exception 'Amount mismatch: QR was for % paise, payment is % paise', v_row.amount_paise, p_amount_paise;
  end if;
  if exists (select 1 from public.razorpay_qr_collections
              where razorpay_payment_id = p_payment_id and id <> v_row.id) then
    raise exception 'Payment % already recorded against another QR', p_payment_id;
  end if;

  if v_row.allocations is not null and jsonb_typeof(v_row.allocations)='array'
     and jsonb_array_length(v_row.allocations) > 0 then
    select coalesce(sum(round(coalesce((a->>'credit_part')::numeric,0),2)),0),
           coalesce(sum(round(coalesce((a->>'order_part')::numeric,0),2)
                      + round(coalesce((a->>'deposit_part')::numeric,0),2)),0)
      into v_credit_sum, v_gross
      from jsonb_array_elements(v_row.allocations) a;
    if abs(round(v_gross - v_credit_sum,2) - round(v_row.amount_paise/100.0,2)) > 0.009 then
      raise exception 'QR amount % must equal selected total % minus credit %',
        v_row.amount_paise/100.0, v_gross, v_credit_sum;
    end if;
    perform 1 from public.customers where customer_id = v_row.customer_id for update;
    select greatest(0, -coalesce(sum(coalesce(debit,0)-coalesce(credit,0)),0))
      into v_credit_available from public.customer_account_entries
     where customer_id = v_row.customer_id;
    if round(v_credit_sum,2) > round(v_credit_available,2) + 0.009 then
      raise exception 'Credit applied % exceeds credit available %', v_credit_sum, v_credit_available;
    end if;
    if v_credit_sum > 0 then
      insert into public.customer_account_entries
        (customer_id, entry_date, entry_type, debit, credit, reference, notes, created_by)
      values (v_row.customer_id, now(), 'credit_adjustment', round(v_credit_sum,2), 0,
        'Credit applied · Razorpay ' || p_payment_id,
        'Ledger credit adjusted against selected unpaid transactions · ' || p_qr_id, v_row.created_by)
      returning entry_id into v_credit_entry_id;
    end if;
    insert into public.customer_settlements
      (customer_id, amount, gross_amount, credit_applied, credit_entry_id, payment_mode, reference, notes, idempotency_key, received_at, recorded_by)
    values (v_row.customer_id, v_row.amount_paise/100.0, round(v_gross,2), round(v_credit_sum,2), v_credit_entry_id, v_mode, p_payment_id,
      'Razorpay settlement · ' || p_qr_id, 'razorpay:' || p_payment_id, now(), v_row.created_by)
    on conflict (idempotency_key) do update set reference = excluded.reference
    returning settlement_id into v_settlement_id;
    for v_alloc in select value from jsonb_array_elements(v_row.allocations)
                    order by (value->>'order_id')::bigint loop
      v_order_part := round(coalesce((v_alloc->>'order_part')::numeric,0),2);
      v_deposit_part := round(coalesce((v_alloc->>'deposit_part')::numeric,0),2);
      v_credit_part := round(coalesce((v_alloc->>'credit_part')::numeric,0),2);
      v_credit_order := least(v_credit_part, v_order_part);
      v_cash_order := round(v_order_part - v_credit_order,2);
      v_cash_deposit := round(v_deposit_part - greatest(0, v_credit_part - v_order_part),2);
      select * into v_order from public.orders
       where order_id=(v_alloc->>'order_id')::bigint for update;
      if not found then raise exception 'Order not found'; end if;
      v_payment_id := null; v_entry_id := null;
      if v_credit_order > 0 then
        v_cols := 'order_id,amount,payment_mode,payment_reference,received_at,notes';
        v_vals := '$1,$2,$3,$4,$5,$6';
        if exists (select 1 from information_schema.columns where table_schema='public'
                   and table_name='order_payments' and column_name='customer_id') then
          v_cols := v_cols || ',customer_id'; v_vals := v_vals || ',' || coalesce(v_order.customer_id::text,'null');
        end if;
        execute format('insert into public.order_payments(%s) values(%s)', v_cols, v_vals)
          using v_order.order_id, v_credit_order, 'credit', 'Credit adjustment', now(),
            'Customer settlement #' || v_settlement_id || ' · Ledger credit applied · Order #' || v_order.order_id || ' · ' || p_qr_id;
      end if;
      if v_cash_order > 0 then
        v_cols := 'order_id,amount,payment_mode,payment_reference,received_at,notes';
        v_vals := '$1,$2,$3,$4,$5,$6';
        if exists (select 1 from information_schema.columns where table_schema='public'
                   and table_name='order_payments' and column_name='customer_id') then
          v_cols := v_cols || ',customer_id'; v_vals := v_vals || ',' || coalesce(v_order.customer_id::text,'null');
        end if;
        if exists (select 1 from information_schema.columns where table_schema='public'
                   and table_name='order_payments'
                   and column_name in ('received_by','created_by','collected_by')) then
          select v_cols || ',' || column_name into v_cols from information_schema.columns
           where table_schema='public' and table_name='order_payments'
             and column_name in ('received_by','created_by','collected_by') limit 1;
          v_vals := v_vals || ',' || coalesce('''' || v_row.created_by::text || '''::uuid','null');
        end if;
        execute format('insert into public.order_payments(%s) values(%s) returning payment_id',v_cols,v_vals)
          into v_payment_id using v_order.order_id,v_cash_order,v_mode,p_payment_id,now(),
            'Customer settlement #' || v_settlement_id || ' · Razorpay ' || v_mode ||
            ' payment · Order #' || v_order.order_id || ' · ' || p_qr_id ||
            ' [idem:razorpay:' || p_payment_id || ']';
        v_first_payment := coalesce(v_first_payment,v_payment_id);
      end if;
      -- Full settlement allocation covers whole due -> paid. Single-order
      -- part payment covers less -> amount_received grows by gross covered
      -- (cash + credit), status stays partial, remainder stays due.
      update public.orders set
        amount_received=least(round(coalesce(total_amount,0),2),
          round(coalesce(amount_received,0)+v_order_part,2)),
        payment_status=case when coalesce(amount_received,0)+v_order_part
                              >= coalesce(total_amount,0)-0.009
                            then 'paid' else 'partial' end,
        payment_mode=v_mode,
        payment_received_by=v_row.created_by,payment_received_at=now(),updated_at=now()
       where order_id=v_order.order_id;
      if v_cash_deposit > 0 then
        insert into public.customer_account_entries
          (customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
        values (v_row.customer_id,now(),'deposit',0,v_cash_deposit,
          'Jar deposit received · Razorpay ' || p_payment_id,
          'Customer settlement #' || v_settlement_id || ' · Jar deposit with order #' ||
            v_order.order_id || ' · ' || p_qr_id,v_row.created_by)
        returning entry_id into v_entry_id;
        v_first_entry := coalesce(v_first_entry,v_entry_id);
      end if;
      insert into public.customer_settlement_allocations
        (settlement_id,order_id,order_part,deposit_part,credit_part,order_payment_id,deposit_entry_id)
      values (v_settlement_id,v_order.order_id,v_order_part,v_deposit_part,v_credit_part,v_payment_id,v_entry_id)
      on conflict (settlement_id,order_id) do nothing;
    end loop;
    update public.razorpay_qr_collections set status='recorded',
      razorpay_payment_id=p_payment_id,paid_at=coalesce(paid_at,now()),
      recorded_at=now(),order_payment_id=v_first_payment,deposit_entry_id=v_first_entry,
      raw=coalesce(p_raw,raw),updated_at=now() where id=v_row.id;
    return jsonb_build_object('duplicate',false,'collection_id',v_row.id,
      'settlement_id',v_settlement_id,'order_id',v_row.order_id,
      'customer_id',v_row.customer_id,'amount',v_row.amount_paise/100.0,
      'order_part',v_row.order_part,'deposit_part',v_row.deposit_part,
      'razorpay_payment_id',p_payment_id,'allocations',v_row.allocations);
  end if;

  -- Legacy single-order path (unchanged behaviour).
  if v_row.order_part > 0 and v_row.order_id is not null then
    select * into v_order from public.orders where order_id=v_row.order_id for update;
    if not found then raise exception 'Order not found'; end if;
    v_cols := 'order_id,amount,payment_mode,payment_reference,received_at,notes';
    v_vals := '$1,$2,$3,$4,$5,$6';
    if exists (select 1 from information_schema.columns where table_schema='public'
               and table_name='order_payments' and column_name='customer_id') then
      v_cols := v_cols || ',customer_id'; v_vals := v_vals || ',' || coalesce(v_order.customer_id::text,'null');
    end if;
    if exists (select 1 from information_schema.columns where table_schema='public'
               and table_name='order_payments'
               and column_name in ('received_by','created_by','collected_by')) then
      select v_cols || ',' || column_name into v_cols from information_schema.columns
       where table_schema='public' and table_name='order_payments'
         and column_name in ('received_by','created_by','collected_by') limit 1;
      v_vals := v_vals || ',' || coalesce('''' || v_row.created_by::text || '''::uuid','null');
    end if;
    execute format('insert into public.order_payments(%s) values(%s) returning payment_id',v_cols,v_vals)
      into v_payment_id using v_row.order_id,v_row.order_part,v_mode,p_payment_id,now(),
        'Razorpay ' || v_mode || ' payment · Order #' || v_row.order_id || ' · ' || p_qr_id ||
        ' [idem:razorpay:' || p_payment_id || ']';
    update public.orders set
      amount_received=least(round(coalesce(total_amount,0),2),
        round(coalesce(amount_received,0)+v_row.order_part,2)),
      payment_status=case when coalesce(amount_received,0)+v_row.order_part >= coalesce(total_amount,0)-0.009
                           then 'paid' else 'partial' end,
      payment_mode=v_mode,payment_received_by=v_row.created_by,
      payment_received_at=now(),updated_at=now()
     where order_id=v_row.order_id;
  end if;
  if v_row.deposit_part > 0 and v_row.customer_id is not null then
    insert into public.customer_account_entries
      (customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
    values (v_row.customer_id,now(),'deposit',0,v_row.deposit_part,
      'Jar deposit received · Razorpay ' || p_payment_id,
      'Jar deposit collected via Razorpay ' || v_mode ||
        case when v_row.order_id is not null then ' with order #'||v_row.order_id else '' end ||
        ' · ' || p_qr_id,v_row.created_by)
    returning entry_id into v_entry_id;
  end if;
  update public.razorpay_qr_collections set status='recorded',
    razorpay_payment_id=p_payment_id,paid_at=coalesce(paid_at,now()),
    recorded_at=now(),order_payment_id=v_payment_id,deposit_entry_id=v_entry_id,
    raw=coalesce(p_raw,raw),updated_at=now() where id=v_row.id;
  return jsonb_build_object('duplicate',false,'collection_id',v_row.id,
    'order_id',v_row.order_id,'customer_id',v_row.customer_id,
    'amount',v_row.amount_paise/100.0,'order_part',v_row.order_part,
    'deposit_part',v_row.deposit_part,'razorpay_payment_id',p_payment_id,
    'order_payment_id',v_payment_id,'deposit_entry_id',v_entry_id);
end $$;
revoke all on function public.record_razorpay_qr_payment(text,text,bigint,jsonb,text) from public, anon, authenticated;
grant execute on function public.record_razorpay_qr_payment(text,text,bigint,jsonb,text) to service_role;
notify pgrst, 'reload schema';
