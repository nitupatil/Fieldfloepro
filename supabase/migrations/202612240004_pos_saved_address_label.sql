-- ============================================================================
-- POS SAVED-ADDRESS LABEL FIX (2026-12-24) -- apply AFTER 001 + 002 + 003
-- ============================================================================
-- NOT applied live by its author. Apply order: 001, 002, 003, then this file.
--
-- Live failure (after 003 dropped every unique constraint on
-- customer_addresses; only the PK remains):
--   POS, existing customer, saved "Address 1" auto-selected, Place Order ->
--   'Could not place order: This customer already has an address with
--    label "Address 1". Use a different label.'
--
-- Root cause: that message is NOT in this repo (no frontend JS, no repo
-- migration). It is a validation RAISE inside a live-only function --
-- public.create_fieldflow_order / public.create_delivery_order (called by
-- create_fieldflow_order_finalized / create_delivery_order_with_deposit,
-- whose bodies ARE in 202612190001 / 202612240001) and/or a
-- customer_addresses trigger function. POS sends only address TEXT
-- (p_full_address, floor, lift); it never sends a label or address_id, so
-- the inner function defaults the label (e.g. "Address 1") and then rejects
-- the order because that label already exists for the customer. Reusing a
-- saved address can therefore never succeed.
--
-- Fix: dynamically patch EVERY function (any schema except pg_catalog /
-- information_schema) whose body contains that raise: replace the
-- `raise exception '... already has an address with label ...' ...;`
-- statement with `null;`, leaving all surrounding logic untouched
-- (CREATE OR REPLACE preserves existing grants). The function then inserts
-- the address as before, and the deferred dedupe trigger from 002/003
-- (trg_dedupe_customer_address) repoints the new order to the oldest
-- identical address row, preserves is_default, and deletes the duplicate
-- at commit -- so ordering twice with a saved address succeeds twice and
-- leaves exactly one address row. No unique-label pollution, no frontend
-- label invention.
--
-- Safety: a function is only rewritten when the regex actually changes its
-- definition; the patched definition must no longer contain the message.
-- If no function contains it (already fixed / different wording), this
-- migration raises a WARNING and changes nothing -- check the verification
-- queries at the bottom before retesting.
-- ============================================================================

do $$
declare
  r record;
  v_def text;
  v_new text;
  v_patched integer := 0;
begin
  for r in
    select p.oid,
           n.nspname as schema_name,
           p.proname as function_name,
           pg_catalog.pg_get_function_identity_arguments(p.oid) as args
      from pg_catalog.pg_proc p
      join pg_catalog.pg_namespace n on n.oid = p.pronamespace
     where n.nspname not in ('pg_catalog', 'information_schema')
       and p.prokind in ('f', 'p')
       and p.prosrc ilike '%already has an address with label%'
  loop
    v_def := pg_catalog.pg_get_functiondef(r.oid);
    -- Neutralise only the label-uniqueness raise. Covers:
    --   raise exception '... label "%" ...', v_label;
    --   raise exception using message = '... label ...';
    --   raise exception '... label "' || v_label || '" ...';
    v_new := regexp_replace(
      v_def,
      'raise\s+exception\s+(using\s+message\s*=\s*)?''[^'']*already has an address with label[^'']*''[^;]*;',
      'null; -- saved-address reuse: label check removed by migration 202612240004',
      'gi');
    if v_new = v_def then
      raise warning 'Migration 004: %.%(%) contains the label message but the raise pattern did not match; NOT patched. Inspect pg_get_functiondef and patch manually.',
        r.schema_name, r.function_name, r.args;
      continue;
    end if;
    if v_new ilike '%already has an address with label%' then
      raise warning 'Migration 004: %.%(%) still contains the label message after patching (second raise?); NOT applied to this function.',
        r.schema_name, r.function_name, r.args;
      continue;
    end if;
    execute v_new;
    v_patched := v_patched + 1;
    raise notice 'Migration 004: removed saved-address label check from %.%(%)',
      r.schema_name, r.function_name, r.args;
  end loop;

  if v_patched = 0 then
    raise warning 'Migration 004: no live function contained the saved-address label raise; nothing changed. Verify with the queries at the bottom of this file.';
  else
    raise notice 'Migration 004: patched % function(s).', v_patched;
  end if;
end $$;

-- Make sure the dedupe trigger that cleans up the re-inserted duplicate
-- address row is present (installed by 002, replaced by 003). If it is
-- missing, duplicate address rows would accumulate after this fix.
do $$
begin
  if not exists (
    select 1 from pg_catalog.pg_trigger t
      join pg_catalog.pg_class c on c.oid = t.tgrelid
      join pg_catalog.pg_namespace n on n.oid = c.relnamespace
     where n.nspname = 'public' and c.relname = 'customer_addresses'
       and t.tgname = 'trg_dedupe_customer_address' and not t.tgisinternal
  ) then
    raise warning 'Migration 004: trg_dedupe_customer_address is MISSING on public.customer_addresses -- re-apply migration 202612240003 section A2, otherwise duplicate address rows will accumulate.';
  end if;
end $$;

-- ============================================================================
-- POST-APPLY VERIFICATION (read-only first):
--   -- 1. No function should still raise the label error (expect 0 rows):
--   select n.nspname, p.proname
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname not in ('pg_catalog','information_schema')
--      and p.prosrc ilike '%already has an address with label%';
--   -- 2. Dedupe trigger present (expect 1 row):
--   select tgname from pg_trigger t
--     join pg_class c on c.oid = t.tgrelid
--    where c.relname = 'customer_addresses'
--      and tgname = 'trg_dedupe_customer_address';
--   -- 3. Address rows for the test customer before retest:
--   select address_id, address_label, full_address, is_default
--     from public.customer_addresses where customer_id = 10
--    order by address_id;
--   -- App retest (dummy data):
--   --  POS -> TEST QA Customer #10 -> saved Address 1 auto-selected ->
--   --  1x20L -> Place Order: succeeds. Repeat immediately: succeeds
--   --  again. Re-run query 3: still one row for that address (no
--   --  duplicates), both orders show the correct delivery address.
-- ============================================================================
