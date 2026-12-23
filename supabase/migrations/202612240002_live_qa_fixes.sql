-- ============================================================================
-- LIVE QA FIXES (2026-12-24) -- apply AFTER 202612240001_qa_audit_fixes.sql
-- ============================================================================
-- This file has NOT been applied to the live database by its author.
-- Apply in the Supabase SQL editor / migration runner, in order:
--   1. 202612240001_qa_audit_fixes.sql
--   2. this file
-- Then re-run the live QA checks listed at the bottom. Nothing here sends
-- WhatsApp messages or touches templates/secrets.
--
-- Fixes:
--   A. POS / Delivery-POS "duplicate key value violates unique constraint
--      customer_addresses_customer_id_address_floor_has_lift_key" when
--      ordering for an existing customer with a saved address selected.
--      Root cause: the frontend sends address TEXT (no address_id) and the
--      live-only public.create_fieldflow_order / public.create_delivery_order
--      re-insert the address unconditionally. Their bodies are not in this
--      repo, so instead of redefining unknown functions this migration:
--        * drops the unique constraint that makes reuse impossible, and
--        * installs a DEFERRABLE AFTER INSERT trigger that, at commit,
--          repoints any orders from a duplicate address row to the oldest
--          identical row (same customer + trimmed address + floor + lift),
--          copies is_default across, and deletes the duplicate.
--      Net effect: ordering to a saved address reuses it (one row), edited
--      address text/floor/lift still creates a genuinely new address, and
--      no duplicate rows accumulate. The deferred timing matters: the
--      order row referencing the new address_id is inserted inside the same
--      transaction before the trigger fires at commit.
--      VERIFY after applying: place a POS order for an existing customer
--      with the saved address selected (twice); both must succeed and
--      customer_addresses must still hold ONE row for that address.
--      Long term, dump pg_get_functiondef for both inner functions into
--      the repo and replace this trigger with select-or-insert inside them.
--   B. "permission denied for function mark_order_delivered" when a
--      Workspace admin completes delivery. Delivery.html calls
--      complete_delivery_order (SECURITY DEFINER, role + assignment +
--      status guard inside, recreated by 202612240001), which performs
--      private.mark_order_delivered(p_order_id). That function (and a
--      public variant revoked in 202612190001) is defined only in the live
--      DB. This migration grants EXECUTE on every mark_order_delivered
--      overload in private/public to authenticated (never anon/public),
--      revokes PUBLIC execute on other private functions first (so schema
--      USAGE does not expose them), and warns instead of failing if the
--      function is missing.
--      SECURITY NOTE / VERIFY: a public.mark_order_delivered grant makes it
--      directly RPC-callable by any logged-in user. Before relying on this,
--      read its live body (diagnostic query at the bottom) and confirm it
--      contains its own role + assignment + status guard; if it does not,
--      prefer applying 202612240001 as postgres (DEFINER owner executes the
--      nested call) and revoking the authenticated grant again.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- A. Customer-address dedupe.
-- ----------------------------------------------------------------------------
alter table public.customer_addresses
  drop constraint if exists customer_addresses_customer_id_address_floor_has_lift_key;

create or replace function public.dedupe_customer_address()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_keep bigint;
begin
  select a.address_id into v_keep
    from public.customer_addresses a
   where a.customer_id = new.customer_id
     and btrim(a.full_address) = btrim(new.full_address)
     and coalesce(a.floor_number, 0) = coalesce(new.floor_number, 0)
     and coalesce(a.lift_available, false) = coalesce(new.lift_available, false)
     and a.address_id < new.address_id
   order by a.is_default desc, a.address_id
   limit 1;
  if v_keep is null then
    return null; -- genuinely new address: keep it
  end if;
  -- Repoint orders created in this transaction (and any older ones) from
  -- the duplicate to the surviving row, preserve default flag, then delete
  -- the duplicate. Guarded so a schema without orders.address_id cannot
  -- break address creation.
  begin
    update public.orders set address_id = v_keep where address_id = new.address_id;
  exception when undefined_column then
    null;
  end;
  if coalesce(new.is_default, false) then
    update public.customer_addresses set is_default = false
     where customer_id = new.customer_id and address_id <> v_keep;
    update public.customer_addresses set is_default = true
     where address_id = v_keep;
  end if;
  delete from public.customer_addresses where address_id = new.address_id;
  return null;
end;
$$;

revoke all on function public.dedupe_customer_address() from public, anon, authenticated;

drop trigger if exists trg_dedupe_customer_address on public.customer_addresses;
create constraint trigger trg_dedupe_customer_address
  after insert on public.customer_addresses
  deferrable initially deferred
  for each row execute function public.dedupe_customer_address();

-- ----------------------------------------------------------------------------
-- B. mark_order_delivered EXECUTE grant (missing-function safe).
-- ----------------------------------------------------------------------------
do $$
declare
  r record;
  v_found boolean := false;
  v_private_found boolean := false;
begin
  -- If schema private must be usable by authenticated (INVOKER caller),
  -- do not let default PUBLIC execute expose every private helper.
  if exists (select 1 from pg_catalog.pg_namespace where nspname = 'private') then
    for r in
      select p.proname as fn,
             pg_catalog.pg_get_function_identity_arguments(p.oid) as args
        from pg_catalog.pg_proc p
        join pg_catalog.pg_namespace n on n.oid = p.pronamespace
       where n.nspname = 'private'
    loop
      execute format('revoke all on function private.%I(%s) from public, anon', r.fn, r.args);
    end loop;
  end if;

  for r in
    select n.nspname as sch, p.proname as fn,
           pg_catalog.pg_get_function_identity_arguments(p.oid) as args,
           p.prosecdef,
           pg_catalog.pg_get_userbyid(p.proowner) as owner
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where p.proname = 'mark_order_delivered'
       and n.nspname in ('private', 'public')
  loop
    v_found := true;
    if r.sch = 'private' then v_private_found := true; end if;
    raise notice 'mark_order_delivered: %.%(%) owner=% security_definer=%',
      r.sch, r.fn, r.args, r.owner, r.prosecdef;
    execute format('revoke all on function %I.%I(%s) from public, anon', r.sch, r.fn, r.args);
    execute format('grant execute on function %I.%I(%s) to authenticated', r.sch, r.fn, r.args);
  end loop;

  if v_private_found then
    grant usage on schema private to authenticated;
  end if;

  if not v_found then
    raise warning 'mark_order_delivered not found in private/public: delivery completion will still fail. Create the function (with role + assignment + status guard) or fix complete_delivery_order to not call it.';
  end if;
end $$;

-- complete_delivery_order itself must stay callable by logged-in staff;
-- its in-function guard (admin/delivery_boy + assignment + status) is the
-- authorisation boundary. Recreated with that guard by 202612240001.
do $$
begin
  if exists (
    select 1 from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname = 'complete_delivery_order'
  ) then
    revoke all on function public.complete_delivery_order(bigint, integer) from public, anon;
    grant execute on function public.complete_delivery_order(bigint, integer) to authenticated;
  else
    raise warning 'public.complete_delivery_order(bigint,integer) not found: apply 202612240001 first.';
  end if;
end $$;

-- ============================================================================
-- POST-APPLY VERIFICATION (run manually, read-only diagnostics first):
--   select p.oid::regprocedure, p.prosecdef,
--          pg_get_userbyid(p.proowner) as owner, p.proacl, p.proconfig
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where p.proname in ('complete_delivery_order','mark_order_delivered',
--                        'create_fieldflow_order','create_delivery_order');
--   -- Read the live bodies and commit them to this repo:
--   select pg_get_functiondef('private.mark_order_delivered(bigint)'::regprocedure);
--   select pg_get_functiondef('public.create_fieldflow_order(text,text,text,integer,boolean,jsonb,text,date)'::regprocedure);
--   -- Confirm mark_order_delivered checks role/assignment/status itself.
--   -- Then in the app (dummy data):
--   --   1. POS order for existing customer, saved address selected, twice.
--   --   2. Complete delivery as admin and as assigned delivery staff.
--   --   3. Confirm one customer_addresses row for the reused address.
-- ============================================================================
