-- ============================================================================
-- FREE LOCATION (2026-12-24) -- apply AFTER 001..008
-- NOT applied live by its author. No Google API key / billing needed:
-- Leaflet + OpenStreetMap tiles, Photon/Nominatim search, paste Google link
-- to store exact latitude/longitude, Directions opens Google Maps at coords.
--
-- 1. customer_addresses.google_place_id (optional, from pasted Google link).
-- 2. customer_addresses.location_source (search|pin|current|google_link).
-- 3. set_order_address_location(): POS/Delivery order RPCs take address TEXT
--    only (live signatures must not break), so the frontend calls this AFTER
--    order creation to persist picked/pasted coords+link onto the order's
--    (deduped) address row. Frontend falls back to direct update and never
--    blocks/fails the order.
--
-- Short links (maps.app.goo.gl): deploy Edge Function
-- supabase/functions/resolve-map-link (dashboard -> Edge Functions -> Deploy
-- new function, name resolve-map-link) so pasted short links expand to exact
-- coords. Without it, full links still parse and short links save as typed.
--
-- public-order Edge Function (dashboard, not in repo) still needs: accept
-- latitude/longitude/google_location_link/google_place_id/location_source on
-- submit and store them on the created customer_addresses row. Frontend
-- already sends them (shop/index.html, publicorder.html).
-- ============================================================================

alter table public.customer_addresses
  add column if not exists google_place_id text,
  add column if not exists location_source text;

create or replace function public.set_order_address_location(
  p_order_id bigint,
  p_latitude double precision,
  p_longitude double precision,
  p_google_location_link text default null,
  p_google_place_id text default null,
  p_location_source text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_address_id bigint;
  v_assigned uuid;
begin
  if v_uid is null then raise exception 'Sign in required'; end if;
  select case lower(trim(coalesce(role, '')))
           when 'administrator' then 'admin'
           when 'delivery_staff' then 'delivery_boy'
           else lower(trim(coalesce(role, '')))
         end
    into v_role
    from public.profiles
   where id = v_uid and is_active = true;
  if v_role is null or v_role not in ('admin', 'delivery_boy') then
    raise exception 'Access denied';
  end if;
  if p_latitude is null or p_longitude is null
     or p_latitude < -90 or p_latitude > 90
     or p_longitude < -180 or p_longitude > 180
     or (p_latitude = 0 and p_longitude = 0) then
    raise exception 'Invalid coordinates';
  end if;
  if p_google_location_link is not null
     and p_google_location_link <> ''
     and p_google_location_link !~* '^https?://' then
    raise exception 'Map link must start with http:// or https://';
  end if;

  select address_id, assigned_delivery_person
    into v_address_id, v_assigned
    from public.orders
   where order_id = p_order_id;
  if v_address_id is null then
    raise exception 'Order % has no address row', p_order_id;
  end if;
  if v_role = 'delivery_boy' and v_assigned is not null and v_assigned <> v_uid then
    raise exception 'Not assigned to this order';
  end if;

  update public.customer_addresses
     set latitude = p_latitude,
         longitude = p_longitude,
         google_location_link = coalesce(nullif(p_google_location_link, ''), google_location_link),
         google_place_id = coalesce(nullif(p_google_place_id, ''), google_place_id),
         location_source = coalesce(nullif(p_location_source, ''), location_source)
   where address_id = v_address_id;
  if not found then raise exception 'Address row not found'; end if;

  return jsonb_build_object('ok', true, 'order_id', p_order_id, 'address_id', v_address_id);
end $$;

revoke all on function public.set_order_address_location(bigint, double precision, double precision, text, text, text) from public, anon;
grant execute on function public.set_order_address_location(bigint, double precision, double precision, text, text, text) to authenticated;

-- ============================================================================
-- POST-APPLY VERIFICATION (read-only):
--   select column_name from information_schema.columns
--    where table_schema='public' and table_name='customer_addresses'
--      and column_name in ('google_place_id','location_source');
--   select proname from pg_proc where proname='set_order_address_location';
-- Then deploy resolve-map-link Edge Function and retest: POS paste a Google
-- Maps link -> order appears on Map.html -> Directions opens exact point.
-- ============================================================================
