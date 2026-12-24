-- AQUANIC LIVE SYNC (2026-12-24) -- apply AFTER 001..009
-- Ensure ERP tables are in the supabase_realtime publication so the
-- already-subscribed pages receive postgres_changes. Safe/idempotent:
-- skips tables that do not exist or are already published.
do $$
declare t text;
begin
  foreach t in array array['orders','order_items','order_payments','customers','customer_addresses','customer_account_entries','customer_product_prices','products','app_settings','coupons','profiles','expenses']
  loop
    if to_regclass('public.'||t) is not null
       and not exists (select 1 from pg_publication_tables
                       where pubname='supabase_realtime' and schemaname='public' and tablename=t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;
-- Verification (run separately):
-- select tablename from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' order by 1;
