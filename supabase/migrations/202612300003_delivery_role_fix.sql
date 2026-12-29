-- ============================================================================
-- Delivery Add Customer role allowlist fix (2026-12-30)
--
-- Real test as Kiran Pandit (profiles.role = 'delivery_boy', is_active true)
-- failed verbatim: "Only active admin or delivery staff can add customers".
-- The functions actually applied live allowed only ('admin','delivery'),
-- and live add_customer_for_delivery had a different signature
-- (p_landmark/p_area/p_google_maps_url...) than the Delivery frontend
-- sends, so Save customer fell through to create_delivery_customer,
-- which raised the role error. Search had the same allowlist, so server
-- suggestions returned nothing for delivery_boy.
--
-- This migration definitively (re)sets, idempotently:
--   * add_customer_for_delivery with the exact named parameters the
--     Delivery frontend sends (p_customer_name,p_mobile,p_full_address,
--     p_floor_number,p_lift_available,p_latitude,p_longitude,
--     p_google_location_link,p_google_place_id,p_location_source,
--     p_address_label,p_notes) returns jsonb. Any other
--     add_customer_for_delivery overload (live landmark/area/maps-url
--     variant) is dropped first so PostgREST named-arg resolution is
--     unambiguous.
--   * create_delivery_customer BOTH overloads: the 7-parameter one the
--     frontend modal/fallback calls (p_customer_name,p_contact_number,
--     p_whatsapp_number,p_address,p_floor,p_lift_available,p_landmark)
--     and the jsonb-addresses one (p_customer_name,p_mobile,p_whatsapp,
--     p_status,p_notes,p_addresses). Both delegate to
--     add_customer_for_delivery.
--   * search_delivery_customers_for_order(p_query): admin AND delivery
--     staff search ALL active customers (no assigned-order restriction),
--     2+ chars, wildcards escaped, default address joined.
--   * Role allowlist everywhere:
--       ('admin','administrator','delivery','delivery_boy',
--        'delivery_staff','delivery_person')
--     with profiles.is_active check. Duplicate mobile (any +91/0 format)
--     reuses the existing customer. Real-schema columns only:
--     customers(status,address,notes),
--     customer_addresses(address,full_address,address_type,is_default,
--     landmark,floor,lift_available). Authenticated only, anon revoked.
--
-- Idempotent: safe to run more than once.
-- ============================================================================

-- Drop every existing add/create overload (live signatures diverged from
-- the repo; recreating below makes the definitions definitive and
-- PostgREST named-argument resolution unambiguous).
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('add_customer_for_delivery','create_delivery_customer')
  loop
    execute 'drop function if exists ' || r.sig;
  end loop;
end $$;

-- Search: return shape changes, so drop + recreate (same migration).
drop function if exists public.search_delivery_customers_for_order(text);

create function public.search_delivery_customers_for_order(p_query text default ''::text)
returns table(customer_id bigint, customer_name text, contact_number text,
              whatsapp_number text, address_id bigint, address text,
              full_address text, floor_number integer,
              lift_available boolean, landmark text)
language plpgsql security definer set search_path=''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_term text := trim(coalesce(p_query,''));
  v_pattern text;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  select lower(trim(coalesce(p.role,''))) into v_role
    from public.profiles p
   where p.id = v_uid and coalesce(p.is_active,true) = true;

  if v_role is null or v_role not in
     ('admin','administrator','delivery','delivery_boy','delivery_staff','delivery_person') then
    raise exception 'Access denied';
  end if;

  if length(v_term) < 2 then
    raise exception 'Enter at least 2 characters to search customers';
  end if;

  v_pattern := '%' || replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_') || '%';

  return query
  select c.customer_id, c.customer_name, c.contact_number, c.whatsapp_number,
         a.address_id,
         coalesce(nullif(trim(a.full_address),''), a.address, c.address),
         coalesce(nullif(trim(a.full_address),''), a.address, c.address),
         coalesce(a.floor,0),
         coalesce(a.lift_available,false),
         a.landmark
    from public.customers c
    left join lateral (
      select ca.address_id, ca.address, ca.full_address, ca.landmark,
             ca.floor, ca.lift_available
        from public.customer_addresses ca
       where ca.customer_id = c.customer_id
       order by ca.is_default desc nulls last, ca.address_id
       limit 1
    ) a on true
   where lower(coalesce(c.status,'active')) = 'active'
     and (c.customer_name ilike v_pattern escape '\'
          or coalesce(c.contact_number,'') ilike v_pattern escape '\'
          or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\')
   order by c.customer_name
   limit 10;
end; $$;

revoke all on function public.search_delivery_customers_for_order(text) from public, anon;
grant execute on function public.search_delivery_customers_for_order(text) to authenticated;

-- Add customer: exact named parameters the Delivery frontend sends.
create function public.add_customer_for_delivery(
  p_customer_name text,
  p_mobile text,
  p_full_address text,
  p_floor_number integer default 0,
  p_lift_available boolean default false,
  p_latitude double precision default null,
  p_longitude double precision default null,
  p_google_location_link text default null,
  p_google_place_id text default null,
  p_location_source text default null,
  p_address_label text default null,
  p_notes text default null)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_name text := trim(coalesce(p_customer_name,''));
  v_mobile text := regexp_replace(coalesce(p_mobile,''),'\D','','g');
  v_address text := trim(coalesce(p_full_address,''));
  v_floor integer := coalesce(p_floor_number,0);
  v_label text := nullif(trim(coalesce(p_address_label,'')),'');
  v_customer_id bigint;
  v_existing boolean := false;
  v_address_id bigint;
  v_result jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  select lower(trim(coalesce(p.role,''))) into v_role
    from public.profiles p
   where p.id = v_uid and coalesce(p.is_active,true) = true;

  if v_role is null or v_role not in
     ('admin','administrator','delivery','delivery_boy','delivery_staff','delivery_person') then
    raise exception 'Only active admin or delivery staff can add customers';
  end if;

  if length(v_name) < 2 then raise exception 'Enter customer name'; end if;

  if length(v_mobile) = 12 and left(v_mobile,2) = '91' then
    v_mobile := right(v_mobile,10);
  elsif length(v_mobile) = 11 and left(v_mobile,1) = '0' then
    v_mobile := right(v_mobile,10);
  end if;
  if v_mobile !~ '^[6-9][0-9]{9}$' then
    raise exception 'Enter a valid 10-digit mobile number';
  end if;

  if length(v_address) < 5 then
    raise exception 'Add the full delivery address';
  end if;
  if v_floor < 0 or v_floor > 200 then
    raise exception 'Enter a valid floor number (0 or more)';
  end if;
  -- p_latitude/p_longitude/p_google_*/p_location_source are accepted for
  -- frontend compatibility; the live schema has no columns for them, so
  -- they are intentionally not stored. Floor/lift/address always are.

  -- Duplicate mobile / WhatsApp (any stored format) -> reuse, never duplicate.
  select c.customer_id into v_customer_id
    from public.customers c
   where regexp_replace(coalesce(c.contact_number,''),'\D','','g')
           in (v_mobile,'91'||v_mobile,'0'||v_mobile)
      or regexp_replace(coalesce(c.whatsapp_number,''),'\D','','g')
           in (v_mobile,'91'||v_mobile,'0'||v_mobile)
   order by c.customer_id
   limit 1;

  if v_customer_id is not null then
    v_existing := true;
    update public.customers
       set status = 'active',
           address = coalesce(nullif(trim(coalesce(address,'')),''), v_address),
           updated_at = now()
     where customer_id = v_customer_id
       and lower(coalesce(status,'')) not in ('active','blocked');
  else
    begin
      insert into public.customers(customer_name, contact_number,
                                   whatsapp_number, status, notes, address)
      values (v_name, v_mobile, '+91'||v_mobile, 'active',
              nullif(trim(coalesce(p_notes,'')),''), v_address)
      returning customer_id into v_customer_id;
    exception when unique_violation then
      select c.customer_id into v_customer_id
        from public.customers c
       where regexp_replace(coalesce(c.contact_number,''),'\D','','g')
               in (v_mobile,'91'||v_mobile,'0'||v_mobile)
          or regexp_replace(coalesce(c.whatsapp_number,''),'\D','','g')
               in (v_mobile,'91'||v_mobile,'0'||v_mobile)
       order by c.customer_id
       limit 1;
      if v_customer_id is null then raise; end if;
      v_existing := true;
    end;
  end if;

  -- Address: reuse an identical saved address (refreshing floor/lift),
  -- otherwise add it. First address for the customer becomes default.
  select a.address_id into v_address_id
    from public.customer_addresses a
   where a.customer_id = v_customer_id
     and lower(trim(coalesce(nullif(trim(a.full_address),''), a.address, '')))
         = lower(v_address)
   order by a.is_default desc nulls last, a.address_id
   limit 1;

  if v_address_id is not null then
    update public.customer_addresses
       set address = v_address,
           full_address = v_address,
           floor = v_floor,
           lift_available = coalesce(p_lift_available,false),
           address_type = case when v_label is not null
                                and lower(v_label) <> 'address'
                               then v_label else address_type end,
           updated_at = now()
     where address_id = v_address_id;
  else
    insert into public.customer_addresses(
      customer_id, address, full_address, address_type, is_default,
      landmark, floor, lift_available)
    values (
      v_customer_id, v_address, v_address,
      case when v_label is not null and lower(v_label) <> 'address'
           then v_label else 'home' end,
      not exists (select 1 from public.customer_addresses a
                   where a.customer_id = v_customer_id),
      null, v_floor, coalesce(p_lift_available,false))
    returning address_id into v_address_id;
  end if;

  select jsonb_build_object(
           'customer_id', c.customer_id,
           'customer_name', c.customer_name,
           'contact_number', c.contact_number,
           'whatsapp_number', c.whatsapp_number,
           'address_id', a.address_id,
           'address', coalesce(nullif(trim(a.full_address),''), a.address),
           'full_address', coalesce(nullif(trim(a.full_address),''), a.address),
           'floor_number', coalesce(a.floor,0),
           'lift_available', coalesce(a.lift_available,false),
           'landmark', a.landmark,
           'already_exists', v_existing)
    into v_result
    from public.customers c
    join public.customer_addresses a on a.address_id = v_address_id
   where c.customer_id = v_customer_id;

  return v_result;
end; $$;

revoke all on function public.add_customer_for_delivery(
  text,text,text,integer,boolean,double precision,double precision,
  text,text,text,text,text) from public, anon;
grant execute on function public.add_customer_for_delivery(
  text,text,text,integer,boolean,double precision,double precision,
  text,text,text,text,text) to authenticated;

-- Pre-existing live signature used by the frontend fallback + modal.
create or replace function public.create_delivery_customer(
  p_customer_name text,
  p_contact_number text,
  p_whatsapp_number text default null,
  p_address text default null,
  p_floor integer default 0,
  p_lift_available boolean default false,
  p_landmark text default null)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_result jsonb;
  v_landmark text := nullif(trim(coalesce(p_landmark,'')),'');
begin
  v_result := public.add_customer_for_delivery(
    p_customer_name,
    coalesce(nullif(trim(coalesce(p_contact_number,'')),''),
             p_whatsapp_number),
    p_address,
    coalesce(p_floor,0),
    coalesce(p_lift_available,false),
    null, null, null, null, null, null, null);

  if v_landmark is not null and (v_result->>'address_id') is not null then
    update public.customer_addresses
       set landmark = v_landmark, updated_at = now()
     where address_id = (v_result->>'address_id')::bigint;
    v_result := v_result || jsonb_build_object('landmark', v_landmark);
  end if;

  return v_result;
end; $$;

revoke all on function public.create_delivery_customer(
  text,text,text,text,integer,boolean,text) from public, anon;
grant execute on function public.create_delivery_customer(
  text,text,text,text,integer,boolean,text) to authenticated;


-- JSONB-addresses overload (exists live; kept working, delegates so the
-- same role allowlist / duplicate-mobile reuse applies).
create or replace function public.create_delivery_customer(
  p_customer_name text,
  p_mobile text,
  p_whatsapp text default null,
  p_status text default 'active',
  p_notes text default null,
  p_addresses jsonb default '[]'::jsonb)
returns jsonb language plpgsql security definer set search_path=''
as $$
declare
  v_addr jsonb;
  v_result jsonb;
begin
  if p_addresses is null or jsonb_typeof(p_addresses) <> 'array'
     or jsonb_array_length(p_addresses) = 0 then
    raise exception 'Add at least one complete delivery address';
  end if;
  if p_status is not null and lower(trim(p_status)) not in ('active','inactive','blocked') then
    raise exception 'Invalid customer status';
  end if;

  v_addr := p_addresses->0;

  v_result := public.add_customer_for_delivery(
    p_customer_name,
    coalesce(nullif(trim(coalesce(p_mobile,'')),''), p_whatsapp),
    coalesce(v_addr->>'full_address', v_addr->>'address'),
    coalesce((v_addr->>'floor_number')::integer,(v_addr->>'floor')::integer,0),
    coalesce((v_addr->>'lift_available')::boolean,false),
    nullif(v_addr->>'latitude','')::double precision,
    nullif(v_addr->>'longitude','')::double precision,
    v_addr->>'google_location_link',
    v_addr->>'google_place_id',
    v_addr->>'location_source',
    coalesce(v_addr->>'address_label', v_addr->>'address_type'),
    p_notes);

  if nullif(trim(coalesce(v_addr->>'landmark','')),'') is not null
     and (v_result->>'address_id') is not null then
    update public.customer_addresses
       set landmark = trim(v_addr->>'landmark'), updated_at = now()
     where address_id = (v_result->>'address_id')::bigint;
    v_result := v_result || jsonb_build_object('landmark', trim(v_addr->>'landmark'));
  end if;

  -- Explicit inactive/blocked only for a brand-new customer; never let a
  -- duplicate save change an existing customer's status.
  if coalesce((v_result->>'already_exists')::boolean,false) = false
     and lower(trim(coalesce(p_status,'active'))) in ('inactive','blocked') then
    update public.customers
       set status = lower(trim(p_status))
     where customer_id = (v_result->>'customer_id')::bigint;
  end if;

  return v_result;
end; $$;

revoke all on function public.create_delivery_customer(text,text,text,text,text,jsonb) from public, anon;
grant execute on function public.create_delivery_customer(text,text,text,text,text,jsonb) to authenticated;

notify pgrst, 'reload schema';
