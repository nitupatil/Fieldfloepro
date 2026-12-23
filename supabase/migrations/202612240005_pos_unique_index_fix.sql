-- ============================================================================
-- POS UNIQUE-INDEX FIX (2026-12-24) -- apply AFTER 001 + 002 + 003 + 004
-- ============================================================================
-- NOT applied live by its author. Apply order: 001, 002, 003, 004, then this.
--
-- Live failure (after 001-004):
--   POS, existing customer, saved "Address 1" selected, Place Order ->
--   'duplicate key value violates unique constraint
--    "customer_addresses_customer_address_floor_lift_uidx"'
-- (Postgres uses that wording for unique INDEXES too, not only constraints.)
--
-- Why migration 003 missed this index:
--   003 section A1 dropped a unique index only when at least one of its
--   PLAIN columns (unnest(pg_index.indkey) joined to pg_attribute) was in a
--   fixed allowlist: full_address, address, floor_number, lift_available,
--   address_label, google_location_link. For an EXPRESSION index -- e.g.
--   (customer_id, lower(address), coalesce(floor, ''), has_lift) -- every
--   expression part has indkey = 0, which joins to no pg_attribute row, and
--   the remaining plain columns (customer_id, floor, has_lift, ...) are not
--   in the allowlist, so the EXISTS check failed and the index was skipped.
--   The same allowlist also misses any unique index built on differently
--   named columns. 003's post-apply verification only listed pg_constraint
--   rows, so a surviving standalone unique index was invisible there too.
--
-- Fix: no column allowlist at all. Drop the named index explicitly, then
-- dynamically drop EVERY unique index / unique constraint on
-- public.customer_addresses except the primary key -- plain, expression,
-- partial, and constraint-backed alike. Address reuse is then governed by
-- the deferred dedupe trigger from 002/003 (trg_dedupe_customer_address),
-- which repoints the new order to the oldest identical address row,
-- preserves is_default, and deletes the duplicate at commit, so ordering
-- twice with a saved address succeeds twice with one address row.
-- Idempotent: safe to re-run; a second run drops nothing.
-- ============================================================================

-- 1. The named blocker first. If it is constraint-backed, DROP INDEX would
--    fail, so drop the constraint in that case; otherwise drop the index.
do $$
begin
  if exists (
    select 1 from pg_catalog.pg_constraint c
     where c.conrelid = 'public.customer_addresses'::regclass
       and c.conname = 'customer_addresses_customer_address_floor_lift_uidx'
       and c.contype = 'u'
  ) then
    raise notice 'Migration 005: dropping unique constraint customer_addresses_customer_address_floor_lift_uidx';
    execute 'alter table public.customer_addresses '
         || 'drop constraint customer_addresses_customer_address_floor_lift_uidx';
  end if;
end $$;

drop index if exists public.customer_addresses_customer_address_floor_lift_uidx;

-- 2. Every remaining unique index on the table except the primary key.
--    No column-name filter: expression (indkey = 0) and partial indexes are
--    included. Constraint-backed indexes are dropped via their constraint
--    (DROP INDEX alone would be rejected for those).
do $$
declare r record;
begin
  for r in
    select i.relname as index_name,
           ni.nspname as index_schema,
           c.conname as constraint_name,
           pg_catalog.pg_get_indexdef(x.indexrelid) as index_def
      from pg_catalog.pg_index x
      join pg_catalog.pg_class t  on t.oid = x.indrelid
      join pg_catalog.pg_class i  on i.oid = x.indexrelid
      join pg_catalog.pg_namespace n  on n.oid = t.relnamespace
      join pg_catalog.pg_namespace ni on ni.oid = i.relnamespace
      left join pg_catalog.pg_constraint c on c.conindid = x.indexrelid
     where n.nspname = 'public' and t.relname = 'customer_addresses'
       and x.indisunique and not x.indisprimary
  loop
    if r.constraint_name is not null then
      raise notice 'Migration 005: dropping unique constraint % (%)',
        r.constraint_name, r.index_def;
      execute format('alter table public.customer_addresses drop constraint %I',
                     r.constraint_name);
    else
      raise notice 'Migration 005: dropping unique index %.% (%)',
        r.index_schema, r.index_name, r.index_def;
      execute format('drop index if exists %I.%I', r.index_schema, r.index_name);
    end if;
  end loop;

  -- Belt and braces: any unique constraint not covered above (a unique
  -- constraint always has a backing index, so this should find nothing).
  for r in
    select c.conname as constraint_name
      from pg_catalog.pg_constraint c
     where c.conrelid = 'public.customer_addresses'::regclass
       and c.contype = 'u'
  loop
    raise notice 'Migration 005: dropping unique constraint %', r.constraint_name;
    execute format('alter table public.customer_addresses drop constraint %I',
                   r.constraint_name);
  end loop;
end $$;

-- 3. Fail loudly if anything unique (besides the PK) survived, and warn if
--    the dedupe trigger that cleans up re-inserted duplicates is missing.
do $$
declare v_remaining integer;
begin
  select count(*) into v_remaining
    from pg_catalog.pg_index x
   where x.indrelid = 'public.customer_addresses'::regclass
     and x.indisunique and not x.indisprimary;
  if v_remaining > 0 then
    raise exception 'Migration 005: % unique index(es) still on public.customer_addresses; inspect pg_index and drop manually.', v_remaining;
  end if;
  raise notice 'Migration 005: no unique index besides the primary key remains on public.customer_addresses.';

  if not exists (
    select 1 from pg_catalog.pg_trigger t
     where t.tgrelid = 'public.customer_addresses'::regclass
       and t.tgname = 'trg_dedupe_customer_address' and not t.tgisinternal
  ) then
    raise warning 'Migration 005: trg_dedupe_customer_address is MISSING on public.customer_addresses -- re-apply migration 202612240003 section A2, otherwise duplicate address rows will accumulate.';
  end if;
end $$;

-- ============================================================================
-- POST-APPLY VERIFICATION (read-only):
--   -- 1. Remaining unique indexes/constraints: expect ONLY the PK row.
--   select i.relname as index_name, x.indisprimary, x.indisunique,
--          pg_get_indexdef(x.indexrelid) as index_def
--     from pg_index x
--     join pg_class i on i.oid = x.indexrelid
--    where x.indrelid = 'public.customer_addresses'::regclass
--      and x.indisunique
--    order by x.indisprimary desc, i.relname;
--   select conname, contype from pg_constraint
--    where conrelid = 'public.customer_addresses'::regclass
--      and contype in ('u', 'p');  -- expect only customer_addresses_pkey | p
--   -- 2. The named blocker is gone (expect 0 rows):
--   select indexname from pg_indexes
--    where schemaname = 'public' and tablename = 'customer_addresses'
--      and indexname = 'customer_addresses_customer_address_floor_lift_uidx';
--   -- 3. Dedupe trigger present (expect 1 row):
--   select tgname from pg_trigger
--    where tgrelid = 'public.customer_addresses'::regclass
--      and tgname = 'trg_dedupe_customer_address' and not tgisinternal;
--   -- App retest (dummy data):
--   --  POS -> TEST QA Customer -> saved Address 1 -> 1x20L -> Place Order:
--   --  succeeds (no duplicate-key error). Repeat immediately: succeeds
--   --  again, and the customer still has one row for that address.
-- ============================================================================
