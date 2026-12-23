-- ============================================================================
-- ADDRESS LABEL NORMALISE (2026-12-24) -- apply AFTER 001..007
-- NOT applied live by its author.
--
-- Problem: order flows auto-save addresses with source names as the label
-- ("Public order" x4, "Order delivery" for customer Nitish #1), so the POS
-- saved-address dropdown showed indistinguishable generic names.
--
-- Fix (future rows only; existing rows are NOT renamed/deleted -- the UI
-- display fix renders generic labels as "Saved address -- <address>"):
-- BEFORE INSERT/UPDATE trigger rewrites a generic/blank address_label to
-- "Address N" (next free number for that customer). Meaningful labels
-- (Home/Office/Shop/...) are preserved untouched. This runs BEFORE insert,
-- so it cannot interfere with the deferred AFTER INSERT dedupe trigger
-- trg_dedupe_customer_address (migrations 002/003), which still repoints
-- orders to the oldest identical address and deletes the duplicate.
-- ============================================================================

create or replace function public.normalise_customer_address_label()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_label text := lower(trim(coalesce(new.address_label, '')));
  v_n integer;
begin
  if v_label in ('', 'public order', 'order delivery', 'order', 'pos',
                 'delivery', 'delivery address', 'new address',
                 'default address', 'address', 'saved address') then
    select count(*) + 1 into v_n
      from public.customer_addresses
     where customer_id = new.customer_id
       and (new.address_id is null or address_id <> new.address_id);
    -- Avoid colliding with an existing "Address N" label for this customer.
    while exists (select 1 from public.customer_addresses
                   where customer_id = new.customer_id
                     and (new.address_id is null or address_id <> new.address_id)
                     and lower(trim(coalesce(address_label, ''))) = 'address ' || v_n) loop
      v_n := v_n + 1;
    end loop;
    new.address_label := 'Address ' || v_n;
  else
    new.address_label := trim(new.address_label);
  end if;
  return new;
end $$;

revoke all on function public.normalise_customer_address_label() from public, anon, authenticated;

drop trigger if exists trg_normalise_customer_address_label on public.customer_addresses;
create trigger trg_normalise_customer_address_label
  before insert or update of address_label on public.customer_addresses
  for each row execute function public.normalise_customer_address_label();

-- ============================================================================
-- POST-APPLY VERIFICATION (read-only):
--   select tgname from pg_trigger
--    where tgrelid = 'public.customer_addresses'::regclass and not tgisinternal;
--   -- expect trg_normalise_customer_address_label + trg_dedupe_customer_address
--   -- Existing generic labels remain (display-fixed in UI); count them:
--   select address_label, count(*) from public.customer_addresses
--    where lower(trim(coalesce(address_label,''))) in
--      ('public order','order delivery','order','pos','delivery')
--    group by 1;
-- App retest: POS -> customer Nitish -> address dropdown shows
-- "★ Home — <address> · Floor 0 · Lift ..." and
-- "Saved address — <address> · Floor ..."; selecting each sets matching
-- address/floor/lift; New address resets floor 0 / lift No.
-- ============================================================================
