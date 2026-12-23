-- ============================================================================
-- ORDER CANCEL FIX (2026-12-24) -- apply AFTER 001..006
-- NOT applied live by its author. Apply order: 001,002,003,004,005,006,this.
--
-- Root cause: Orders.html sent every status change, including 'cancelled',
-- to the live-only Edge Function fieldflow-orders action 'change-status'.
-- That function does not honour 'cancelled': choosing Cancelled for a
-- pending/confirmed order (#38/#39, TEST QA Rs50) left/toasted it as
-- 'confirmed', and further attempts silently did nothing. The frontend
-- option values and handler mapping were correct.
--
-- Fix: Orders.html now calls public.admin_cancel_order below for
-- cancellation. It role-guards (active admin), locks the order, allows
-- pending/confirmed/assigned only (delivered/out_for_delivery/cancelled/
-- refunded rejected with a clear error), delegates to the existing
-- cancel_delivery_order RPC used by Delivery.html (so jar/inventory/
-- deposit reversal stays whatever that RPC already does), and verifies
-- the order really is cancelled afterwards. If cancel_delivery_order is
-- absent or rejects an admin cancel, it falls back to a direct status
-- update + reservation release; paid/deposit settlement remains manual,
-- exactly as the Orders confirm dialog states.
-- Cancelled orders are already excluded from open due / collectable /
-- dashboard pending in Orders/Customers/Accounts/Reports/Dashboard.
-- ============================================================================

create or replace function public.admin_cancel_order(
  p_order_id bigint, p_note text default 'Cancelled by admin from Orders')
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  v_uid uuid := auth.uid(); v_role text; v_order record;
  v_status text; v_note text := nullif(trim(coalesce(p_note,'')),'');
  v_delegated boolean := false; r record;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;
  select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin'
           else lower(trim(coalesce(p.role,''))) end
    into v_role
    from public.profiles p where p.id = v_uid and p.is_active = true;
  if v_role is null or v_role <> 'admin' then
    raise exception 'Access denied: only an active admin can cancel orders from Orders';
  end if;
  if v_note is null then raise exception 'Cancellation note is required'; end if;

  select * into v_order from public.orders where order_id = p_order_id for update;
  if not found then raise exception 'Order #% not found', p_order_id; end if;
  v_status := lower(coalesce(v_order.order_status,''));
  if v_status = 'cancelled' then
    return jsonb_build_object('order_id', p_order_id, 'order_status', 'cancelled', 'already_cancelled', true);
  end if;
  if v_status not in ('pending','confirmed','assigned') then
    raise exception 'Order #% cannot be cancelled from status % (only pending, confirmed or assigned)', p_order_id, v_order.order_status;
  end if;

  -- Preferred path: existing cancellation RPC (jar/inventory/deposit logic).
  if exists (select 1 from pg_catalog.pg_proc pr
             join pg_catalog.pg_namespace n on n.oid = pr.pronamespace
             where n.nspname = 'public' and pr.proname = 'cancel_delivery_order') then
    begin
      perform public.cancel_delivery_order(p_order_id, v_note);
      v_delegated := true;
    exception when others then
      raise notice 'cancel_delivery_order failed for order % (%); falling back to direct cancel', p_order_id, sqlerrm;
    end;
  end if;

  select order_status into v_status from public.orders where order_id = p_order_id;
  if lower(coalesce(v_status,'')) <> 'cancelled' then
    update public.orders
       set order_status = 'cancelled', updated_at = now()
     where order_id = p_order_id
       and lower(coalesce(order_status,'')) in ('pending','confirmed','assigned');
    if not found then
      raise exception 'Order #% could not be cancelled (status changed concurrently)', p_order_id;
    end if;
    -- Release any jar/stock reservations for this order, if such a table
    -- exists live (name/columns are not in this repo).
    for r in
      select c.table_name
        from information_schema.columns c
       where c.table_schema = 'public' and c.column_name = 'order_id'
         and c.table_name like '%reserv%'
         and exists (select 1 from information_schema.columns s
                     where s.table_schema = 'public' and s.table_name = c.table_name
                       and s.column_name = 'status')
    loop
      execute format(
        'update public.%I set status = ''cancelled'' where order_id = $1 and lower(coalesce(status,'''')) not in (''delivered'',''cancelled'',''refunded'')',
        r.table_name) using p_order_id;
    end loop;
    -- Record the note where a suitable column exists.
    for r in
      select column_name from information_schema.columns
       where table_schema = 'public' and table_name = 'orders'
         and column_name in ('cancellation_note','cancel_note','cancelled_reason','cancellation_reason')
       limit 1
    loop
      execute format('update public.orders set %I = $1 where order_id = $2', r.column_name)
        using v_note, p_order_id;
    end loop;
  end if;

  select order_status into v_status from public.orders where order_id = p_order_id;
  if lower(coalesce(v_status,'')) <> 'cancelled' then
    raise exception 'Order #% cancellation did not apply (still %)', p_order_id, v_status;
  end if;
  return jsonb_build_object('order_id', p_order_id, 'order_status', 'cancelled',
                            'delegated_to_cancel_delivery_order', v_delegated,
                            'note', v_note);
end $$;
revoke all on function public.admin_cancel_order(bigint,text) from public, anon;
grant execute on function public.admin_cancel_order(bigint,text) to authenticated;

-- Verification (run after applying, expect 1 row / cancelled):
-- select proname from pg_proc where proname = 'admin_cancel_order';
-- App retest: Orders -> #38 and #39 -> status Cancelled -> confirm + note
-- -> toast 'Order #38 updated to cancelled', status stays cancelled after
-- refresh, TEST QA collectable Rs100 -> Rs0, dashboard pending drops by 2.
