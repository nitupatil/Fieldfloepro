-- ============================================================================
-- Fix: Delivery Create order fails with
--   new row for relation "orders" violates check constraint
--   "orders_payment_status_check"
-- (Nitish, 2026-12-30 01:48 IST, Kiran Pandit Delivery workspace, Billing
-- step, 20L x1, total Rs85 -- no order was created.)
--
-- Root cause: the frontend never sends payment_status. Delivery Create calls
-- create_delivery_order_with_deposit and POS calls
-- create_fieldflow_order_finalized; both delegate to the live-only inner
-- functions public.create_delivery_order / public.create_fieldflow_order
-- (their bodies are not in this repo -- see 202612240001 header), which
-- insert the orders row with a payment_status value the live
-- orders_payment_status_check constraint does not allow. The public order
-- page (public-order edge function) inserts orders the same way.
--
-- Canonical payment_status values used across the app:
--   'pending'  -- finalize/cancel RPCs (202612190001, 202612240001),
--                 Orders filter dropdown + Pending badge
--   'unpaid'   -- admin_set_order_payment (202612280001), Razorpay QR
--                 collections (202612280002), Orders admin dropdown,
--                 paymentStatusOf() default, Unpaid badge
--   'partial'  -- record_order_payment, settlement, QR partial, Partial badge
--   'paid'     -- every payment/settlement writer, Paid badge
-- Orders.html readers (paymentClass/paymentLabel/filter) support all four.
-- The live constraint is missing at least one of them (and/or the inner
-- create functions write a non-canonical synonym), so order creation dies.
--
-- Fix, in one idempotent run:
--   1. Widen orders_payment_status_check to allow all four canonical
--      values, preserving whatever the live constraint already allows
--      (the old expression is OR-ed in, never narrowed).
--   2. A BEFORE INSERT/UPDATE trigger normalises any non-canonical
--      payment_status written by the live-only create functions (or any
--      future writer) to the canonical value derived from the amounts,
--      so order creation can never fail on this constraint again.
--      Canonical values pass through unchanged (only lower/trim), NULL is
--      preserved, and settlement/QR 'partial'/'paid' logic is untouched.
--
-- Apply in Supabase SQL editor, then simply tap "Create order" again --
-- no frontend change, the filled form stays as it is.
-- ============================================================================

begin;

-- 1) Widen the check constraint, preserving existing allowed values.
do $$
declare
  v_def   text;
  v_inner text;
begin
  select pg_get_constraintdef(oid)
    into v_def
    from pg_constraint
   where conrelid = 'public.orders'::regclass
     and conname  = 'orders_payment_status_check'
     and contype  = 'c';

  if v_def is null then
    alter table public.orders
      add constraint orders_payment_status_check
      check (payment_status is null
             or payment_status in ('pending','unpaid','partial','paid'));
  elsif v_def not like '%''pending''%'
     or v_def not like '%''unpaid''%'
     or v_def not like '%''partial''%'
     or v_def not like '%''paid''%' then
    -- pg_get_constraintdef returns e.g.
    --   CHECK ((payment_status = ANY (ARRAY['paid'::text, ...])))
    -- Keep that whole expression and OR the canonical set onto it.
    v_inner := regexp_replace(v_def, '^CHECK\s*', '', 'i');
    alter table public.orders drop constraint orders_payment_status_check;
    execute format(
      'alter table public.orders add constraint orders_payment_status_check '
      || 'check ((%s) or payment_status in '
      || '(''pending'',''unpaid'',''partial'',''paid''))',
      v_inner);
  end if;
end $$;

-- 2) Normalise non-canonical payment_status values on write.
create or replace function public.normalize_order_payment_status()
returns trigger
language plpgsql
as $$
declare
  v text := lower(trim(coalesce(new.payment_status, '')));
begin
  if new.payment_status is null then
    return new;
  end if;

  if v in ('pending', 'unpaid', 'partial', 'paid') then
    new.payment_status := v;
    return new;
  end if;

  new.payment_status := case
    when v in ('part_paid', 'partially_paid', 'partly_paid') then 'partial'
    when v in ('fully_paid', 'complete', 'completed',
               'success', 'successful') then 'paid'
    when coalesce(new.amount_received, 0) > 0
         and coalesce(new.total_amount, 0) > 0
         and new.amount_received >= new.total_amount - 0.009 then 'paid'
    when coalesce(new.amount_received, 0) > 0 then 'partial'
    else 'pending'
  end;
  return new;
end;
$$;

drop trigger if exists orders_normalize_payment_status on public.orders;
create trigger orders_normalize_payment_status
  before insert or update of payment_status on public.orders
  for each row
  execute function public.normalize_order_payment_status();

commit;
