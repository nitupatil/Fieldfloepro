-- Exact customer settlement: an amount may close only whole unpaid
-- transactions. Allocations are recorded atomically and idempotently.
create table if not exists public.customer_settlements (
  settlement_id bigint generated always as identity primary key,
  customer_id bigint not null references public.customers(customer_id),
  amount numeric not null check (amount > 0),
  payment_mode text not null,
  reference text,
  notes text,
  idempotency_key text unique,
  received_at timestamptz not null default now(),
  recorded_by uuid,
  created_at timestamptz not null default now()
);
create table if not exists public.customer_settlement_allocations (
  allocation_id bigint generated always as identity primary key,
  settlement_id bigint not null references public.customer_settlements(settlement_id) on delete cascade,
  order_id bigint not null references public.orders(order_id),
  order_part numeric not null default 0 check (order_part >= 0),
  deposit_part numeric not null default 0 check (deposit_part >= 0),
  order_payment_id bigint,
  deposit_entry_id bigint,
  unique (settlement_id, order_id)
);
alter table public.customer_settlements enable row level security;
alter table public.customer_settlement_allocations enable row level security;
grant all on public.customer_settlements, public.customer_settlement_allocations to service_role;
grant select on public.customer_settlements, public.customer_settlement_allocations to authenticated;
drop policy if exists customer_settlements_read on public.customer_settlements;
create policy customer_settlements_read on public.customer_settlements for select to authenticated using (true);
drop policy if exists customer_settlement_allocations_read on public.customer_settlement_allocations;
create policy customer_settlement_allocations_read on public.customer_settlement_allocations for select to authenticated using (true);

alter table public.razorpay_qr_collections
  add column if not exists allocations jsonb;

create or replace function public.record_customer_settlement(
  p_customer_id bigint,
  p_allocations jsonb,
  p_amount numeric,
  p_payment_mode text default 'cash',
  p_reference text default null,
  p_notes text default null,
  p_idempotency_key text default null,
  p_received_at timestamptz default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_name text;
  v_existing public.customer_settlements%rowtype;
  v_settlement_id bigint; v_alloc jsonb; v_order record;
  v_order_part numeric; v_deposit_part numeric; v_due numeric;
  v_sum numeric := 0; v_payment_id bigint; v_entry_id bigint;
  v_cols text; v_vals text; v_result jsonb := '[]'::jsonb;
  v_received timestamptz := coalesce(p_received_at, now());
  v_ref text := nullif(trim(coalesce(p_reference,'')),'');
  v_notes text := nullif(trim(coalesce(p_notes,'')),'');
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin'
           when 'delivery_staff' then 'delivery_boy'
           else lower(trim(coalesce(p.role,''))) end, p.full_name
    into v_role, v_name from public.profiles p
   where p.id = v_uid and p.is_active = true;
  if v_role is null or v_role not in ('admin','delivery_boy') then
    raise exception 'Access denied: only active admin or delivery staff can record settlement';
  end if;
  if p_payment_mode not in ('cash','upi','bank','other') then
    raise exception 'Invalid payment mode';
  end if;
  if p_allocations is null or jsonb_typeof(p_allocations) <> 'array'
     or jsonb_array_length(p_allocations) = 0 then
    raise exception 'Select at least one unpaid transaction';
  end if;
  if nullif(trim(coalesce(p_idempotency_key,'')),'') is not null then
    select * into v_existing from public.customer_settlements
     where idempotency_key = trim(p_idempotency_key);
    if found then
      return jsonb_build_object('settlement_id', v_existing.settlement_id,
        'customer_id', v_existing.customer_id, 'amount', v_existing.amount,
        'duplicate', true);
    end if;
  end if;

  -- Lock in order-id order to avoid deadlocks; validate exact whole dues.
  for v_alloc in
    select value from jsonb_array_elements(p_allocations)
     order by (value->>'order_id')::bigint
  loop
    v_order_part := round(coalesce((v_alloc->>'order_part')::numeric,0),2);
    v_deposit_part := round(coalesce((v_alloc->>'deposit_part')::numeric,0),2);
    if v_order_part < 0 or v_deposit_part < 0 or v_order_part + v_deposit_part <= 0 then
      raise exception 'Invalid settlement allocation';
    end if;
    select * into v_order from public.orders
     where order_id = (v_alloc->>'order_id')::bigint for update;
    if not found then raise exception 'Order not found'; end if;
    if v_order.customer_id is distinct from p_customer_id then
      raise exception 'Order #% does not belong to this customer', v_order.order_id;
    end if;
    if lower(coalesce(v_order.order_status,'')) in ('cancelled','refunded') then
      raise exception 'Order #% is cancelled', v_order.order_id;
    end if;
    if v_role = 'delivery_boy' and v_order.assigned_delivery_person is distinct from v_uid then
      raise exception 'Order #% is not assigned to you', v_order.order_id;
    end if;
    v_due := round(greatest(0, coalesce(v_order.total_amount,0)
      - greatest(coalesce(v_order.amount_received,0),
          coalesce((select sum(amount) from public.order_payments where order_id=v_order.order_id),0))),2);
    -- Exact rule: a selected receivable closes fully, never partially.
    if abs(v_order_part - v_due) > 0.009 then
      raise exception 'Order #% due is %, settlement allocation must be exactly % (no random/partial amount)',
        v_order.order_id, v_due, v_due;
    end if;
    if v_deposit_part > coalesce(v_order.jar_deposit_amount,0) + 0.009 then
      raise exception 'Deposit allocation exceeds jar deposit on order #%', v_order.order_id;
    end if;
    v_sum := v_sum + v_order_part + v_deposit_part;
  end loop;
  if abs(round(p_amount,2) - round(v_sum,2)) > 0.009 then
    raise exception 'Settlement amount % must exactly equal selected transactions total %', p_amount, v_sum;
  end if;

  insert into public.customer_settlements
    (customer_id, amount, payment_mode, reference, notes, idempotency_key, received_at, recorded_by)
  values (p_customer_id, round(p_amount,2), p_payment_mode, v_ref, v_notes,
          nullif(trim(coalesce(p_idempotency_key,'')),''), v_received, v_uid)
  returning settlement_id into v_settlement_id;

  for v_alloc in
    select value from jsonb_array_elements(p_allocations)
     order by (value->>'order_id')::bigint
  loop
    v_order_part := round(coalesce((v_alloc->>'order_part')::numeric,0),2);
    v_deposit_part := round(coalesce((v_alloc->>'deposit_part')::numeric,0),2);
    select * into v_order from public.orders
     where order_id = (v_alloc->>'order_id')::bigint;
    v_payment_id := null; v_entry_id := null;
    if v_order_part > 0 then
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
        v_vals := v_vals || ',''' || v_uid::text || '''::uuid';
      end if;
      execute format('insert into public.order_payments(%s) values(%s) returning payment_id', v_cols, v_vals)
        into v_payment_id
        using v_order.order_id, v_order_part, p_payment_mode, v_ref, v_received,
              'Customer settlement #' || v_settlement_id || ' · Order #' || v_order.order_id ||
              coalesce(' · ' || v_notes,'') ||
              coalesce(' [idem:' || trim(p_idempotency_key) || ']','');
    end if;
    update public.orders
       set amount_received = round(coalesce(total_amount,0),2),
           payment_status = 'paid', payment_mode = p_payment_mode,
           payment_received_by = v_uid, payment_received_at = v_received,
           updated_at = now()
     where order_id = v_order.order_id;
    if v_deposit_part > 0 then
      insert into public.customer_account_entries
        (customer_id, entry_date, entry_type, debit, credit, reference, notes, created_by)
      values (p_customer_id, v_received, 'deposit', 0, v_deposit_part,
        'Jar deposit received · Order #' || v_order.order_id,
        'Customer settlement #' || v_settlement_id || ' · Jar deposit collected with order #' ||
          v_order.order_id || coalesce(' · Ref: ' || v_ref,''), v_uid)
      returning entry_id into v_entry_id;
    end if;
    insert into public.customer_settlement_allocations
      (settlement_id, order_id, order_part, deposit_part, order_payment_id, deposit_entry_id)
    values (v_settlement_id, v_order.order_id, v_order_part, v_deposit_part, v_payment_id, v_entry_id);
    v_result := v_result || jsonb_build_object('order_id',v_order.order_id,
      'order_part',v_order_part,'deposit_part',v_deposit_part,
      'order_payment_id',v_payment_id,'deposit_entry_id',v_entry_id,
      'payment_status','paid');
  end loop;

  if v_role = 'delivery_boy' then
    insert into public.delivery_staff_cash_ledger
      (employee_id, entry_date, entry_type, amount, payment_mode, reference, notes, created_by)
    values (v_uid, v_received, 'customer_collection', round(p_amount,2), p_payment_mode,
      coalesce(v_ref, 'Settlement #' || v_settlement_id),
      'Customer settlement #' || v_settlement_id || ' collected from customer #' || p_customer_id, v_uid);
  end if;
  return jsonb_build_object('settlement_id',v_settlement_id,'customer_id',p_customer_id,
    'amount',round(p_amount,2),'allocations',v_result,'duplicate',false);
end $$;
revoke all on function public.record_customer_settlement(bigint,jsonb,numeric,text,text,text,text,timestamptz) from public, anon;
grant execute on function public.record_customer_settlement(bigint,jsonb,numeric,text,text,text,text,timestamptz) to authenticated;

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
    insert into public.customer_settlements
      (customer_id, amount, payment_mode, reference, notes, idempotency_key, received_at, recorded_by)
    values (v_row.customer_id, v_row.amount_paise/100.0, v_mode, p_payment_id,
      'Razorpay settlement · ' || p_qr_id, 'razorpay:' || p_payment_id, now(), v_row.created_by)
    on conflict (idempotency_key) do update set reference = excluded.reference
    returning settlement_id into v_settlement_id;
    for v_alloc in select value from jsonb_array_elements(v_row.allocations)
                    order by (value->>'order_id')::bigint loop
      v_order_part := round(coalesce((v_alloc->>'order_part')::numeric,0),2);
      v_deposit_part := round(coalesce((v_alloc->>'deposit_part')::numeric,0),2);
      select * into v_order from public.orders
       where order_id=(v_alloc->>'order_id')::bigint for update;
      if not found then raise exception 'Order not found'; end if;
      v_payment_id := null; v_entry_id := null;
      if v_order_part > 0 then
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
          into v_payment_id using v_order.order_id,v_order_part,v_mode,p_payment_id,now(),
            'Customer settlement #' || v_settlement_id || ' · Razorpay ' || v_mode ||
            ' payment · Order #' || v_order.order_id || ' · ' || p_qr_id ||
            ' [idem:razorpay:' || p_payment_id || ']';
        v_first_payment := coalesce(v_first_payment,v_payment_id);
      end if;
      update public.orders set amount_received=round(coalesce(total_amount,0),2),
        payment_status='paid',payment_mode=v_mode,
        payment_received_by=v_row.created_by,payment_received_at=now(),updated_at=now()
       where order_id=v_order.order_id;
      if v_deposit_part > 0 then
        insert into public.customer_account_entries
          (customer_id,entry_date,entry_type,debit,credit,reference,notes,created_by)
        values (v_row.customer_id,now(),'deposit',0,v_deposit_part,
          'Jar deposit received · Razorpay ' || p_payment_id,
          'Customer settlement #' || v_settlement_id || ' · Jar deposit with order #' ||
            v_order.order_id || ' · ' || p_qr_id,v_row.created_by)
        returning entry_id into v_entry_id;
        v_first_entry := coalesce(v_first_entry,v_entry_id);
      end if;
      insert into public.customer_settlement_allocations
        (settlement_id,order_id,order_part,deposit_part,order_payment_id,deposit_entry_id)
      values (v_settlement_id,v_order.order_id,v_order_part,v_deposit_part,v_payment_id,v_entry_id)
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
