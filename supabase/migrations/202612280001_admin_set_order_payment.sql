-- Admin can change an order's payment status from Orders page:
-- mark paid / part payment / mark unpaid / correct received amount,
-- for any order except cancelled/refunded (advance payment allowed).
-- Accounting: every change posts a delta row in order_payments
-- (negative row for a reversal; if a CHECK constraint forbids negative
-- amounts, newest receipt rows are removed instead) and updates
-- orders.amount_received/payment_status atomically. Customer balance
-- formulas only count delivered orders, so an advance payment on a
-- pending order does not distort the ledger before delivery.
create or replace function public.admin_set_order_payment(
  p_order_id bigint, p_amount_received numeric, p_payment_mode text default 'cash',
  p_reference text default null, p_notes text default null,
  p_received_at timestamptz default null, p_idempotency_key text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_name text; v_order record;
  v_paid_rows numeric; v_paid numeric; v_target numeric; v_delta numeric;
  v_payment_id bigint; v_cols text; v_vals text; v_existing bigint;
  v_received timestamptz := coalesce(p_received_at, now());
  v_notes text := nullif(trim(coalesce(p_notes,'')),'');
  v_status text; r record;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin'
           else lower(trim(coalesce(p.role,''))) end, p.full_name
    into v_role, v_name
    from public.profiles p where p.id = v_uid and p.is_active = true;
  if v_role is distinct from 'admin' then
    raise exception 'Access denied: only an active admin can change payment status';
  end if;
  if p_payment_mode is null or p_payment_mode not in ('cash','upi','bank','other') then
    raise exception 'Invalid payment mode';
  end if;
  select * into v_order from public.orders where order_id = p_order_id for update;
  if not found then raise exception 'Order not found'; end if;
  if lower(coalesce(v_order.order_status,'')) in ('cancelled','refunded') then
    raise exception 'Payment status cannot be changed for a % order', v_order.order_status;
  end if;
  v_target := round(coalesce(p_amount_received, -1), 2);
  if v_target < 0 or v_target > round(coalesce(v_order.total_amount,0),2) + 0.009 then
    raise exception 'Received amount must be between 0 and order total %', v_order.total_amount;
  end if;
  v_target := least(v_target, round(coalesce(v_order.total_amount,0),2));

  if nullif(trim(coalesce(p_idempotency_key,'')),'') is not null then
    select payment_id into v_existing from public.order_payments
     where order_id = p_order_id
       and notes like '%[idem:' || trim(p_idempotency_key) || ']%' limit 1;
    if v_existing is not null then
      return jsonb_build_object('payment_id', v_existing, 'order_id', p_order_id,
        'amount_received', coalesce(v_order.amount_received,0),
        'balance', greatest(0, round(coalesce(v_order.total_amount,0) - coalesce(v_order.amount_received,0), 2)),
        'payment_status', v_order.payment_status, 'duplicate', true);
    end if;
    v_notes := coalesce(v_notes || ' ', '') || '[idem:' || trim(p_idempotency_key) || ']';
  end if;

  select coalesce(sum(amount),0) into v_paid_rows from public.order_payments where order_id = p_order_id;
  v_paid := greatest(coalesce(v_order.amount_received,0), v_paid_rows);
  v_delta := round(v_target - v_paid, 2);

  if abs(v_delta) > 0.009 then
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
    begin
      execute format('insert into public.order_payments(%s) values(%s) returning payment_id', v_cols, v_vals)
        into v_payment_id
        using p_order_id, v_delta, p_payment_mode, nullif(trim(coalesce(p_reference,'')),''),
              v_received,
              coalesce(v_notes, (case when v_delta > 0 then 'Payment recorded' else 'Payment reversed' end)
                       || ' by ' || coalesce(v_name,'admin') || ' · Order #' || p_order_id);
    exception when check_violation then
      -- Negative receipt rows are forbidden: remove newest receipts until
      -- the receipt sum no longer exceeds the target, then top up if needed.
      if v_delta > 0 then raise; end if;
      for r in select payment_id, amount from public.order_payments
                where order_id = p_order_id order by payment_id desc loop
        exit when v_paid_rows <= v_target + 0.009;
        delete from public.order_payments where payment_id = r.payment_id;
        v_paid_rows := round(v_paid_rows - r.amount, 2);
      end loop;
      if v_paid_rows < v_target - 0.009 then
        execute format('insert into public.order_payments(%s) values(%s) returning payment_id', v_cols, v_vals)
          into v_payment_id
          using p_order_id, round(v_target - v_paid_rows,2), p_payment_mode,
                nullif(trim(coalesce(p_reference,'')),''), v_received,
                coalesce(v_notes, 'Payment corrected by ' || coalesce(v_name,'admin') || ' · Order #' || p_order_id);
      end if;
    end;
  end if;

  v_status := case when v_target >= coalesce(v_order.total_amount,0) - 0.009 and v_target > 0 then 'paid'
                   when v_target > 0 then 'partial' else 'unpaid' end;
  update public.orders
     set amount_received = v_target,
         payment_status = v_status,
         payment_mode = case when v_target > 0 then p_payment_mode else null end,
         payment_received_by = case when v_target > 0 then v_uid else null end,
         payment_received_at = case when v_target > 0 then v_received else null end,
         updated_at = now()
   where order_id = p_order_id;

  return jsonb_build_object('payment_id', v_payment_id, 'order_id', p_order_id,
    'customer_id', v_order.customer_id, 'amount_received', v_target,
    'balance', greatest(0, round(coalesce(v_order.total_amount,0) - v_target, 2)),
    'payment_status', v_status, 'duplicate', false);
end $$;
revoke all on function public.admin_set_order_payment(bigint,numeric,text,text,text,timestamptz,text) from public, anon;
grant execute on function public.admin_set_order_payment(bigint,numeric,text,text,text,timestamptz,text) to authenticated;
