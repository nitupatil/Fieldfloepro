-- ============================================================================
-- POS line_total GENERATED-COLUMN FIX (2026-12-24) -- apply AFTER 001-005
-- ============================================================================
-- NOT applied live by its author. Apply order: 001, 002, 003, 004, 005,
-- then this file.
--
-- Live failure (POS saved-address order, after address checks pass):
--   'column "line_total" can only be updated to DEFAULT'
--
-- Root cause: public.order_items.line_total is a GENERATED ALWAYS column
-- (computed from quantity * unit_price), but live functions still assign it
-- explicitly. Known offender in this repo:
--   public.finalize_fieldflow_order (202612190001, recreated in
--   202612240001) does
--     update public.order_items oi
--        set unit_price = ..., line_total = (...)::numeric * oi.quantity, ...
--   The live-only inner create functions (public.create_fieldflow_order /
--   public.create_delivery_order) may also INSERT into order_items with a
--   line_total column/value, and a trigger may assign NEW.line_total.
-- Frontend code only SELECTs line_total (Reports.html, WhatsApp.html);
-- no frontend insert/update writes it, so no frontend change is needed.
--
-- Fix: keep the generated column (so line_total always stays correct when
-- quantity/unit_price change -- dropping the generation expression would
-- let it go stale) and dynamically patch EVERY live function that assigns
-- line_total, replacing the assigned expression with DEFAULT, which is the
-- one value PostgreSQL allows for a generated column:
--   * INSERT INTO ...order_items (..., line_total, ...)
--       VALUES (..., <expr>, ...), (..., <expr>, ...)
--     -> the value at the line_total position in EVERY tuple becomes
--        DEFAULT (column list and all other values untouched; values are
--        split on top-level commas only, so function calls / CASE /
--        subqueries containing commas are preserved).
--   * UPDATE ...order_items ... SET ..., line_total = <expr>, ...
--     -> that one assignment becomes `line_total = default`
--        (other assignments, WHERE, RETURNING untouched).
--   * NEW.line_total := <expr>;  (trigger body)
--     -> statement removed (`null;`); the generated value is computed by
--        PostgreSQL after the trigger.
-- A function is only rewritten when the patcher actually changes its
-- definition and a second patch pass changes nothing further (idempotent).
-- CREATE OR REPLACE preserves existing grants. If no function is patched,
-- or an unhandled form remains (e.g. INSERT ... SELECT with a line_total
-- column), this migration raises a WARNING naming it -- check the
-- verification queries at the bottom before retesting POS.
-- ============================================================================

-- --- Patcher helpers (dropped at the end of this migration) ----------------

-- Split on commas that are not inside (), [] or quotes.
create or replace function public._qa006_split_top_level(p_text text)
returns text[]
language plpgsql
immutable
as $$
declare
  v_parts text[] := '{}';
  v_start integer := 1;
  v_i integer := 1;
  v_len integer := length(p_text);
  v_depth integer := 0;
  v_ch text;
  v_in_single boolean := false;
  v_in_double boolean := false;
begin
  while v_i <= v_len loop
    v_ch := substring(p_text from v_i for 1);
    if v_in_single then
      if v_ch = '''' then
        if substring(p_text from v_i + 1 for 1) = '''' then
          v_i := v_i + 1; -- escaped '' inside string
        else
          v_in_single := false;
        end if;
      end if;
    elsif v_in_double then
      if v_ch = '"' then
        if substring(p_text from v_i + 1 for 1) = '"' then
          v_i := v_i + 1; -- escaped "" inside identifier
        else
          v_in_double := false;
        end if;
      end if;
    elsif v_ch = '''' then
      v_in_single := true;
    elsif v_ch = '"' then
      v_in_double := true;
    elsif v_ch in ('(', '[') then
      v_depth := v_depth + 1;
    elsif v_ch in (')', ']') then
      v_depth := v_depth - 1;
    elsif v_ch = ',' and v_depth = 0 then
      v_parts := v_parts || substring(p_text from v_start for v_i - v_start);
      v_start := v_i + 1;
    end if;
    v_i := v_i + 1;
  end loop;
  v_parts := v_parts || substring(p_text from v_start);
  return v_parts;
end;
$$;

-- Position of the ')' matching the '(' at p_open, or 0 if none.
create or replace function public._qa006_matching_paren(p_text text, p_open integer)
returns integer
language plpgsql
immutable
as $$
declare
  v_i integer := p_open;
  v_len integer := length(p_text);
  v_depth integer := 0;
  v_ch text;
  v_in_single boolean := false;
  v_in_double boolean := false;
begin
  while v_i <= v_len loop
    v_ch := substring(p_text from v_i for 1);
    if v_in_single then
      if v_ch = '''' then
        if substring(p_text from v_i + 1 for 1) = '''' then
          v_i := v_i + 1;
        else
          v_in_single := false;
        end if;
      end if;
    elsif v_in_double then
      if v_ch = '"' then
        if substring(p_text from v_i + 1 for 1) = '"' then
          v_i := v_i + 1;
        else
          v_in_double := false;
        end if;
      end if;
    elsif v_ch = '''' then
      v_in_single := true;
    elsif v_ch = '"' then
      v_in_double := true;
    elsif v_ch = '(' then
      v_depth := v_depth + 1;
    elsif v_ch = ')' then
      v_depth := v_depth - 1;
      if v_depth = 0 then
        return v_i;
      end if;
    end if;
    v_i := v_i + 1;
  end loop;
  return 0;
end;
$$;

-- Patch one function definition. Returns the (possibly unchanged) text.
create or replace function public._qa006_patch_line_total(p_def text)
returns text
language plpgsql
immutable
as $$
declare
  v_text text := p_def;
  v_lower text;
  v_pos integer;
  v_found integer;
  v_open integer;
  v_close integer;
  v_cols text[];
  v_col_idx integer;
  v_i integer;
  v_cursor integer;
  v_tuple_close integer;
  v_vals text[];
  v_set_pos integer;
  v_clause_end integer;
  v_scan integer;
  v_depth integer;
  v_ch text;
  v_word text;
  v_assignments text[];
begin
  -- 1) Trigger assignment: NEW.line_total := <expr>;
  v_text := regexp_replace(
    v_text,
    'new\s*\.\s*"?line_total"?\s*:=[^;]*;',
    'null; -- line_total is GENERATED: assignment removed by migration 202612240006',
    'gi');

  -- 2) INSERT INTO ...order_items (cols) VALUES (...), (...)
  v_pos := 1;
  loop
    v_lower := lower(v_text);
    v_found := position('insert into' in substring(v_lower from v_pos));
    exit when v_found = 0;
    v_found := v_pos + v_found - 1;
    v_open := position('(' in substring(v_text from v_found));
    if v_open = 0 then
      v_pos := v_found + 11;
      continue;
    end if;
    v_open := v_found + v_open - 1;
    -- Only order_items inserts with an explicit column list.
    if substring(v_lower from v_found for v_open - v_found) !~ 'order_items"?(\s+(as\s+)?[a-z_][a-z0-9_]*)?\s*$'
       or substring(v_text from v_found for v_open - v_found) like '%;%' then
      v_pos := v_found + 11;
      continue;
    end if;
    v_close := public._qa006_matching_paren(v_text, v_open);
    if v_close = 0 then
      v_pos := v_found + 11;
      continue;
    end if;
    v_cols := public._qa006_split_top_level(
      substring(v_text from v_open + 1 for v_close - v_open - 1));
    v_col_idx := 0;
    for v_i in 1 .. coalesce(array_length(v_cols, 1), 0) loop
      if lower(trim(both ' "' from v_cols[v_i])) = 'line_total' then
        v_col_idx := v_i;
      end if;
    end loop;
    if v_col_idx = 0 then
      v_pos := v_close + 1;
      continue;
    end if;
    -- Expect VALUES after the column list (INSERT ... SELECT is left for
    -- the warning path in the caller; it cannot be patched by position).
    v_cursor := v_close + 1;
    while substring(v_text from v_cursor for 1) ~ '\s' loop
      v_cursor := v_cursor + 1;
    end loop;
    if lower(substring(v_text from v_cursor for 6)) <> 'values' then
      v_pos := v_close + 1;
      continue;
    end if;
    v_cursor := v_cursor + 6;
    -- Walk every VALUES tuple, replacing the line_total value by DEFAULT.
    loop
      while substring(v_text from v_cursor for 1) ~ '\s' loop
        v_cursor := v_cursor + 1;
      end loop;
      exit when substring(v_text from v_cursor for 1) <> '(';
      v_tuple_close := public._qa006_matching_paren(v_text, v_cursor);
      exit when v_tuple_close = 0;
      v_vals := public._qa006_split_top_level(
        substring(v_text from v_cursor + 1 for v_tuple_close - v_cursor - 1));
      if coalesce(array_length(v_vals, 1), 0) >= v_col_idx
         and lower(trim(v_vals[v_col_idx])) <> 'default' then
        v_vals[v_col_idx] := ' default';
        v_text := substring(v_text from 1 for v_cursor)
               || array_to_string(v_vals, ',')
               || substring(v_text from v_tuple_close);
        -- Recompute the tuple end after the length change.
        v_tuple_close := public._qa006_matching_paren(v_text, v_cursor);
      end if;
      v_cursor := v_tuple_close + 1;
      while substring(v_text from v_cursor for 1) ~ '\s' loop
        v_cursor := v_cursor + 1;
      end loop;
      if substring(v_text from v_cursor for 1) = ',' then
        v_cursor := v_cursor + 1;
      else
        exit;
      end if;
    end loop;
    v_pos := greatest(v_cursor, v_close + 1);
  end loop;

  -- 3) UPDATE ...order_items ... SET ..., line_total = <expr>, ...
  v_pos := 1;
  loop
    v_lower := lower(v_text);
    v_found := position('update' in substring(v_lower from v_pos));
    exit when v_found = 0;
    v_found := v_pos + v_found - 1;
    -- Word boundary before UPDATE (avoid matching e.g. "updated_at").
    if v_found > 1 and substring(v_lower from v_found - 1 for 1) ~ '[a-z0-9_]' then
      v_pos := v_found + 6;
      continue;
    end if;
    v_set_pos := position(' set ' in substring(v_lower from v_found));
    if v_set_pos = 0 then
      exit;
    end if;
    v_set_pos := v_found + v_set_pos - 1; -- position of the space before SET
    if substring(v_lower from v_found for v_set_pos - v_found) !~ 'order_items'
       or substring(v_text from v_found for v_set_pos - v_found) like '%;%' then
      v_pos := v_found + 6;
      continue;
    end if;
    -- SET clause runs to a top-level WHERE / FROM / RETURNING or ';'.
    v_scan := v_set_pos + 5;
    v_depth := 0;
    v_clause_end := length(v_text) + 1;
    while v_scan <= length(v_text) loop
      v_ch := substring(v_text from v_scan for 1);
      if v_ch = '(' then
        v_depth := v_depth + 1;
      elsif v_ch = ')' then
        v_depth := v_depth - 1;
      elsif v_depth = 0 and v_ch = ';' then
        v_clause_end := v_scan;
        exit;
      elsif v_depth = 0 and v_ch ~ '\s' then
        v_word := lower(substring(v_text from v_scan for 11));
        if v_word ~ '^\s+(where|from|returning)\s' then
          v_clause_end := v_scan;
          exit;
        end if;
      end if;
      v_scan := v_scan + 1;
    end loop;
    v_assignments := public._qa006_split_top_level(
      substring(v_text from v_set_pos + 5 for v_clause_end - (v_set_pos + 5)));
    for v_i in 1 .. coalesce(array_length(v_assignments, 1), 0) loop
      if v_assignments[v_i] ~* '^\s*([a-z_][a-z0-9_]*\s*\.\s*)?"?line_total"?\s*='
         and v_assignments[v_i] !~* '^\s*([a-z_][a-z0-9_]*\s*\.\s*)?"?line_total"?\s*=\s*default\s*$' then
        v_assignments[v_i] := ' line_total = default';
      end if;
    end loop;
    v_text := substring(v_text from 1 for v_set_pos + 4)
           || array_to_string(v_assignments, ',')
           || substring(v_text from v_clause_end);
    v_pos := v_set_pos + 5;
  end loop;

  return v_text;
end;
$$;

-- --- Guard: only patch when line_total really is a generated column --------
do $$
declare
  v_generated "char";
begin
  select a.attgenerated into v_generated
    from pg_catalog.pg_attribute a
    join pg_catalog.pg_class c on c.oid = a.attrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relname = 'order_items'
     and a.attname = 'line_total' and not a.attisdropped;
  if v_generated is null then
    raise exception 'Migration 006: public.order_items.line_total not found; nothing patched. Inspect the live schema before retesting POS.';
  elsif v_generated <> 's' then
    raise exception 'Migration 006: public.order_items.line_total is NOT a generated column (attgenerated=%); replacing assignments with DEFAULT could overwrite values, so nothing was patched. Inspect the live schema/function that raised the POS error.', v_generated;
  end if;
end $$;

-- --- Patch every live function that assigns line_total ---------------------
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
       and p.proname not like '\_qa006\_%'
       and p.prosrc ilike '%line_total%'
  loop
    v_def := pg_catalog.pg_get_functiondef(r.oid);
    v_new := public._qa006_patch_line_total(v_def);
    if v_new = v_def then
      -- Unhandled form? INSERT ... SELECT naming line_total as a target
      -- column would still fail at runtime and needs a manual patch.
      if v_def ~* 'insert\s+into\s+([a-z_][a-z0-9_]*\s*\.\s*)?"?order_items"?\s*\([^)]*line_total[^)]*\)\s*select' then
        raise warning 'Migration 006: %.%(%) uses INSERT INTO order_items (...) SELECT with a line_total column; NOT patched automatically. Remove line_total from the column list and its SELECT expression manually.',
          r.schema_name, r.function_name, r.args;
      end if;
      continue;
    end if;
    if public._qa006_patch_line_total(v_new) <> v_new then
      raise warning 'Migration 006: %.%(%) still changes on a second patch pass; NOT applied to this function. Inspect pg_get_functiondef and patch manually.',
        r.schema_name, r.function_name, r.args;
      continue;
    end if;
    execute v_new;
    v_patched := v_patched + 1;
    raise notice 'Migration 006: line_total assignment(s) replaced with DEFAULT in %.%(%)',
      r.schema_name, r.function_name, r.args;
  end loop;

  if v_patched = 0 then
    raise warning 'Migration 006: no live function assigning line_total was patched (already fixed, or an unhandled pattern). Run the verification queries at the bottom of this file before retesting POS.';
  else
    raise notice 'Migration 006: patched % function(s).', v_patched;
  end if;
end $$;

drop function public._qa006_patch_line_total(text);
drop function public._qa006_matching_paren(text, integer);
drop function public._qa006_split_top_level(text);

-- ============================================================================
-- POST-APPLY VERIFICATION (read-only first):
--   -- 1. line_total generation (expect is_generated = YES and an
--   --    expression like (quantity * unit_price)):
--   select column_name, is_generated, generation_expression
--     from information_schema.columns
--    where table_schema = 'public' and table_name = 'order_items'
--      and column_name = 'line_total';
--   -- 2. Functions still assigning line_total (expect 0 rows for the
--   --    trigger / INSERT..SELECT patterns; for UPDATE rows returned,
--   --    spot-check that the assignment reads `line_total = default` --
--   --    PostgreSQL regex has no reliable negative lookahead to exclude
--   --    DEFAULT here. Plain SELECTs of line_total are fine):
--   select n.nspname, p.proname
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname not in ('pg_catalog','information_schema')
--      and (p.prosrc ~* 'new\s*\.\s*"?line_total"?\s*:='
--        or p.prosrc ~* 'update\s+[^;]*order_items[^;]*\sset\s+[^;]*"?line_total"?\s*='
--        or p.prosrc ~* 'insert\s+into\s+([a-z_][a-z0-9_]*\s*\.\s*)?"?order_items"?\s*\([^)]*line_total[^)]*\)\s*select');
--   -- 2b. INSERT ... VALUES naming line_total: value at that position must
--   --     read DEFAULT (spot-check any rows returned):
--   select n.nspname, p.proname
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname not in ('pg_catalog','information_schema')
--      and p.prosrc ~* 'insert\s+into\s+[^;]*order_items[^;]*\([^)]*line_total';
--   -- 3. Spot-check the known offender (expect line_total = default):
--   select pg_get_functiondef(p.oid)
--     from pg_proc p join pg_namespace n on n.oid = p.pronamespace
--    where n.nspname = 'public' and p.proname = 'finalize_fieldflow_order';
--   -- App retest (dummy data):
--   --  POS -> TEST QA Customer -> saved Address 1 -> 1x20L -> Place
--   --  Order: succeeds (no line_total error). Repeat immediately:
--   --  succeeds again. Check both orders' items: line_total equals
--   --  quantity * unit_price, order totals unchanged.
-- ============================================================================
