-- ============================================================================
-- Delivery Add Customer: definitive public-schema fix (2026-12-30)
--
-- Live failures after 202612300003: Save customer and the Delivery
-- banner raised missing-column errors. Earlier schema
-- reads had hit the backup schema (aquanic_backup_20261229), whose
-- same-named tables carry extra legacy columns. Verified public schema:
--   customers: customer_id, customer_name, whatsapp_number,
--     contact_number, status, notes, created_at, updated_at,
--     created_by, updated_by, whatsapp_marketing_opt_in,
--     whatsapp_marketing_opt_in_at
--   customer_addresses: address_id, customer_id, address_label,
--     floor_number, lift_available, full_address, google_location_link,
--     is_default, created_at, updated_at, latitude, longitude,
--     created_by, updated_by, google_place_id, location_source
--   profiles: id, full_name, mobile_number, role, is_active,
--     joining_date, created_at, updated_at, whatsapp_number
-- This migration drops and recreates the three RPCs using ONLY those
-- columns. Roles admin/administrator/delivery/delivery_boy/
-- delivery_staff/delivery_person with profiles.is_active = true.
-- Duplicate mobile (any +91/0 format) reuses the existing customer.
-- Authenticated only, anon revoked. Idempotent: safe to run again.
-- ============================================================================

-- Drop every existing overload so definitions are definitive and
-- PostgREST named-argument resolution is unambiguous.
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('add_customer_for_delivery',
                        'create_delivery_customer',
                        'search_delivery_customers_for_order')
  loop
    execute 'drop function if exists ' || r.sig;
  end loop;
end $$;

-- Search: admin AND delivery staff find ALL active customers for order
-- creation (including one just added, with no order yet). 2+ chars,
-- wildcards escaped, default address joined for floor/lift fill.
create function public.search_delivery_customers_for_order(
  p_query text default ''::text)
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
   where p.id = v_uid and p.is_active = true;

  if v_role is null or v_role not in
     ('admin','administrator','delivery','delivery_boy',
      'delivery_staff','delivery_person') then
    raise exception 'Access denied';
  end if;

  if length(v_term) < 2 then
    raise exception 'Enter at least 2 characters to search customers';
  end if;

  v_pattern := '%' || replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_') || '%';

  return query
  select c.customer_id, c.customer_name, c.contact_number,
         c.whatsapp_number, a.address_id, a.full_address, a.full_address,
         coalesce(a.floor_number,0), coalesce(a.lift_available,false),
         null::text
    from public.customers c
    left join lateral (
      select ca.address_id, ca.full_address, ca.floor_number,
             ca.lift_available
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

revoke all on function public.search_delivery_customers_for_order(text)
  from public, anon;
grant execute on function public.search_delivery_customers_for_order(text)
  to authenticated;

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
  v_full_address text := trim(coalesce(p_full_address,''));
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
   where p.id = v_uid and p.is_active = true;

  if v_role is null or v_role not in
     ('admin','administrator','delivery','delivery_boy',
      'delivery_staff','delivery_person') then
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

  if length(v_full_address) < 5 then
    raise exception 'Add the full delivery address';
  end if;
  if v_floor < 0 or v_floor > 200 then
    raise exception 'Enter a valid floor number (0 or more)';
  end if;

  -- Duplicate mobile / WhatsApp (any stored format) -> reuse.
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
       set status = 'active', updated_by = v_uid, updated_at = now()
     where customer_id = v_customer_id
       and lower(coalesce(status,'')) not in ('active','blocked');
  else
    begin
      insert into public.customers(
        customer_name, contact_number, whatsapp_number, status, notes,
        created_by)
      values (
        v_name, v_mobile, '+91'||v_mobile, 'active',
        nullif(trim(coalesce(p_notes,'')),''), v_uid)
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

  -- Address: reuse an identical saved address (refreshing floor/lift
  -- and location), otherwise add it. First address becomes default.
  select a.address_id into v_address_id
    from public.customer_addresses a
   where a.customer_id = v_customer_id
     and lower(trim(coalesce(a.full_address,''))) = lower(v_full_address)
   order by a.is_default desc nulls last, a.address_id
   limit 1;

  if v_address_id is not null then
    update public.customer_addresses
       set floor_number = v_floor,
           lift_available = coalesce(p_lift_available,false),
           latitude = coalesce(p_latitude, latitude),
           longitude = coalesce(p_longitude, longitude),
           google_location_link = coalesce(
             nullif(trim(coalesce(p_google_location_link,'')),''), google_location_link),
           google_place_id = coalesce(
             nullif(trim(coalesce(p_google_place_id,'')),''), google_place_id),
           location_source = coalesce(
             nullif(trim(coalesce(p_location_source,'')),''), location_source),
           address_label = coalesce(v_label, address_label),
           updated_by = v_uid,
           updated_at = now()
     where address_id = v_address_id;
  else
    insert into public.customer_addresses(
      customer_id, address_label, full_address, floor_number,
      lift_available, google_location_link, is_default, latitude,
      longitude, google_place_id, location_source, created_by)
    values (
      v_customer_id, coalesce(v_label,'Address'), v_full_address,
      v_floor, coalesce(p_lift_available,false),
      nullif(trim(coalesce(p_google_location_link,'')),''),
      not exists (select 1 from public.customer_addresses a
                   where a.customer_id = v_customer_id),
      p_latitude, p_longitude,
      nullif(trim(coalesce(p_google_place_id,'')),''),
      nullif(trim(coalesce(p_location_source,'')),''), v_uid)
    returning address_id into v_address_id;
  end if;

  select jsonb_build_object(
           'customer_id', c.customer_id,
           'customer_name', c.customer_name,
           'contact_number', c.contact_number,
           'whatsapp_number', c.whatsapp_number,
           'address_id', a.address_id,
           'address', a.full_address,
           'full_address', a.full_address,
           'address_label', a.address_label,
           'floor_number', coalesce(a.floor_number,0),
           'lift_available', coalesce(a.lift_available,false),
           'latitude', a.latitude,
           'longitude', a.longitude,
           'google_location_link', a.google_location_link,
           'google_place_id', a.google_place_id,
           'location_source', a.location_source,
           'landmark', null,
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

-- Frontend modal/fallback signature. The last parameter is accepted
-- for compatibility and ignored (no such column in public schema).
create function public.create_delivery_customer(
  p_customer_name text,
  p_contact_number text,
  p_whatsapp_number text default null,
  p_address text default null,
  p_floor integer default 0,
  p_lift_available boolean default false,
  p_landmark text default null)
returns jsonb language plpgsql security definer set search_path=''
as $$
begin
  return public.add_customer_for_delivery(
    p_customer_name,
    coalesce(nullif(trim(coalesce(p_contact_number,'')),''), p_whatsapp_number),
    p_address,
    coalesce(p_floor,0),
    coalesce(p_lift_available,false),
    null, null, null, null, null, null, null);
end; $$;

revoke all on function public.create_delivery_customer(
  text,text,text,text,integer,boolean,text) from public, anon;
grant execute on function public.create_delivery_customer(
  text,text,text,text,integer,boolean,text) to authenticated;

-- JSONB-addresses overload, delegating so the same role allowlist and
-- duplicate-mobile reuse apply.
create function public.create_delivery_customer(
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
  if p_status is not null
     and lower(trim(p_status)) not in ('active','inactive','blocked') then
    raise exception 'Invalid customer status';
  end if;

  v_addr := p_addresses->0;

  v_result := public.add_customer_for_delivery(
    p_customer_name,
    coalesce(nullif(trim(coalesce(p_mobile,'')),''), p_whatsapp),
    v_addr->>'full_address',
    coalesce((v_addr->>'floor_number')::integer,0),
    coalesce((v_addr->>'lift_available')::boolean,false),
    nullif(v_addr->>'latitude','')::double precision,
    nullif(v_addr->>'longitude','')::double precision,
    v_addr->>'google_location_link',
    v_addr->>'google_place_id',
    v_addr->>'location_source',
    v_addr->>'address_label',
    p_notes);

  -- Explicit inactive/blocked only for a brand-new customer; never let
  -- a duplicate save change an existing customer's status.
  if coalesce((v_result->>'already_exists')::boolean,false) = false
     and lower(trim(coalesce(p_status,'active')))
         in ('inactive','blocked') then
    update public.customers
       set status = lower(trim(p_status)),
           updated_by = auth.uid(), updated_at = now()
     where customer_id = (v_result->>'customer_id')::bigint;
  end if;

  return v_result;
end; $$;

revoke all on function public.create_delivery_customer(
  text,text,text,text,text,jsonb) from public, anon;
grant execute on function public.create_delivery_customer(
  text,text,text,text,text,jsonb) to authenticated;

notify pgrst, 'reload schema';
