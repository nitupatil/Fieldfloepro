-- ============================================================================
-- Delivery person can add a customer (2026-12-30)
--
-- Nitish: "delivery person can add customer too" — staff cannot open the
-- Customers page (it redirects to Delivery), so Create Order needs a
-- save-customer path that does not require submitting an order.
--
--   * add_customer_for_delivery: security-definer RPC for authenticated
--     admin / delivery staff. Validates name + 10-digit mobile + address,
--     reuses an existing customer when the mobile/WhatsApp already exists
--     (any +91 / 0 format, respecting customers_whatsapp_unique), adds the
--     address if it is new, and returns the customer row for selection.
--   * create_delivery_customer: the signature the existing Delivery
--     "Add as new customer" modal already calls, now defined here and
--     delegating to add_customer_for_delivery so staff can use it too.
--   * search_delivery_customers_for_order: delivery staff may now search
--     ALL active customers for order creation (previously only customers
--     assigned to their deliveries, so a customer they just added — with
--     no order yet — never appeared in suggestions). Still authenticated
--     admin/delivery only, minimum 2 characters, no anon access.
--
-- Idempotent: create or replace + revoke/grant. Safe to run more than once.
-- ============================================================================

create or replace function public.add_customer_for_delivery(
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
  v_customer_id bigint;
  v_existing boolean := false;
  v_address_id bigint;
  v_result jsonb;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  select case lower(trim(coalesce(p.role,'')))
           when 'administrator' then 'admin'
           when 'delivery_staff' then 'delivery_boy'
           else lower(trim(coalesce(p.role,''))) end
    into v_role
    from public.profiles p
   where p.id = v_uid and p.is_active = true;

  if v_role is null or v_role not in ('admin','delivery_boy') then
    raise exception 'Access denied';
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

  -- Duplicate mobile / WhatsApp (any stored format) -> reuse, never duplicate.
  select c.customer_id into v_customer_id
    from public.customers c
   where regexp_replace(coalesce(c.contact_number,''),'\D','','g') in (v_mobile,'91'||v_mobile,'0'||v_mobile)
      or regexp_replace(coalesce(c.whatsapp_number,''),'\D','','g') in (v_mobile,'91'||v_mobile,'0'||v_mobile)
   order by c.customer_id
   limit 1;

  if v_customer_id is not null then
    v_existing := true;
    -- A returning customer saved again becomes active (unless blocked).
    update public.customers
       set status = 'active'
     where customer_id = v_customer_id
       and lower(coalesce(status,'')) not in ('active','blocked');
  else
    begin
      insert into public.customers(customer_name,contact_number,whatsapp_number,status,notes)
      values (v_name, v_mobile, '+91'||v_mobile, 'active', nullif(trim(coalesce(p_notes,'')),''))
      returning customer_id into v_customer_id;
    exception when unique_violation then
      -- Lost a race with another save of the same number: reuse that row.
      select c.customer_id into v_customer_id
        from public.customers c
       where regexp_replace(coalesce(c.contact_number,''),'\D','','g') in (v_mobile,'91'||v_mobile,'0'||v_mobile)
          or regexp_replace(coalesce(c.whatsapp_number,''),'\D','','g') in (v_mobile,'91'||v_mobile,'0'||v_mobile)
       order by c.customer_id
       limit 1;
      if v_customer_id is null then raise; end if;
      v_existing := true;
    end;
  end if;

  -- Address: reuse an identical saved address (refreshing floor/lift/pin),
  -- otherwise add it. First address for the customer becomes the default.
  select a.address_id into v_address_id
    from public.customer_addresses a
   where a.customer_id = v_customer_id
     and lower(trim(a.full_address)) = lower(v_address)
   order by a.is_default desc, a.address_id
   limit 1;

  if v_address_id is not null then
    update public.customer_addresses
       set floor_number = v_floor,
           lift_available = coalesce(p_lift_available,false),
           latitude = coalesce(p_latitude, latitude),
           longitude = coalesce(p_longitude, longitude),
           google_location_link = coalesce(nullif(trim(coalesce(p_google_location_link,'')),''), google_location_link),
           google_place_id = coalesce(nullif(trim(coalesce(p_google_place_id,'')),''), google_place_id),
           location_source = coalesce(nullif(trim(coalesce(p_location_source,'')),''), location_source)
     where address_id = v_address_id;
  else
    insert into public.customer_addresses(
      customer_id,address_label,full_address,google_location_link,latitude,longitude,
      google_place_id,location_source,floor_number,lift_available,is_default)
    values (
      v_customer_id,
      coalesce(nullif(trim(coalesce(p_address_label,'')),''),'Address'),
      v_address,
      nullif(trim(coalesce(p_google_location_link,'')),''),
      p_latitude, p_longitude,
      nullif(trim(coalesce(p_google_place_id,'')),''),
      nullif(trim(coalesce(p_location_source,'')),''),
      v_floor, coalesce(p_lift_available,false),
      not exists (select 1 from public.customer_addresses a where a.customer_id = v_customer_id))
    returning address_id into v_address_id;
  end if;

  select jsonb_build_object(
           'customer_id', c.customer_id,
           'customer_name', c.customer_name,
           'contact_number', c.contact_number,
           'whatsapp_number', c.whatsapp_number,
           'full_address', a.full_address,
           'floor_number', coalesce(a.floor_number,0),
           'lift_available', coalesce(a.lift_available,false),
           'latitude', a.latitude,
           'longitude', a.longitude,
           'google_location_link', a.google_location_link,
           'google_place_id', a.google_place_id,
           'location_source', a.location_source,
           'already_exists', v_existing)
    into v_result
    from public.customers c
    join public.customer_addresses a on a.address_id = v_address_id
   where c.customer_id = v_customer_id;

  return v_result;
end; $$;

revoke all on function public.add_customer_for_delivery(text,text,text,integer,boolean,double precision,double precision,text,text,text,text,text) from public,anon;
grant execute on function public.add_customer_for_delivery(text,text,text,integer,boolean,double precision,double precision,text,text,text,text,text) to authenticated;

-- Existing Delivery "Add as new customer" modal signature. Delegates to
-- add_customer_for_delivery (which enforces role + validation), so delivery
-- staff can use the modal as well as the inline Save customer button.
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
    p_mobile,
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

  -- Honour an explicitly chosen inactive/blocked status only for a brand-new
  -- customer; never let a duplicate save change an existing customer's status.
  if coalesce((v_result->>'already_exists')::boolean,false) = false
     and lower(trim(coalesce(p_status,'active'))) in ('inactive','blocked') then
    update public.customers
       set status = lower(trim(p_status))
     where customer_id = (v_result->>'customer_id')::bigint;
  end if;

  return v_result;
end; $$;

revoke all on function public.create_delivery_customer(text,text,text,text,text,jsonb) from public,anon;
grant execute on function public.create_delivery_customer(text,text,text,text,text,jsonb) to authenticated;

-- Customer search for order creation: admin AND delivery staff can find any
-- active customer (they create orders for anyone, including a customer they
-- just added who has no order yet). Authenticated only, 2+ characters,
-- LIKE wildcards escaped, default address joined for floor/lift fill.
create or replace function public.search_delivery_customers_for_order(p_search text default ''::text)
returns table(customer_id bigint,customer_name text,contact_number text,whatsapp_number text,full_address text,floor_number integer,lift_available boolean)
language plpgsql security definer set search_path=''
as $$
declare v_uid uuid:=auth.uid(); v_role text; v_term text:=trim(coalesce(p_search,'')); v_pattern text;
begin
  if v_uid is null then raise exception 'Authentication required'; end if;

  select case lower(trim(coalesce(p.role,''))) when 'administrator' then 'admin' when 'delivery_staff' then 'delivery_boy' else lower(trim(coalesce(p.role,''))) end
    into v_role from public.profiles p where p.id=v_uid and p.is_active=true;

  if v_role is null or v_role not in ('admin','delivery_boy') then raise exception 'Access denied'; end if;

  if length(v_term)<2 then
    raise exception 'Enter at least 2 characters to search customers';
  end if;

  v_pattern:='%'||replace(replace(replace(v_term,'\','\\'),'%','\%'),'_','\_')||'%';

  return query
  select c.customer_id,c.customer_name,c.contact_number,c.whatsapp_number,
         a.full_address,coalesce(a.floor_number,0),coalesce(a.lift_available,false)
  from public.customers c
  left join lateral (
    select ca.full_address,ca.floor_number,ca.lift_available
    from public.customer_addresses ca where ca.customer_id=c.customer_id
    order by ca.is_default desc,ca.address_id limit 1
  ) a on true
  where lower(coalesce(c.status,'active'))='active'
    and (c.customer_name ilike v_pattern escape '\'
         or coalesce(c.contact_number,'') ilike v_pattern escape '\'
         or coalesce(c.whatsapp_number,'') ilike v_pattern escape '\')
  order by c.customer_name limit 10;
end; $$;

revoke all on function public.search_delivery_customers_for_order(text) from public,anon;
grant execute on function public.search_delivery_customers_for_order(text) to authenticated;
