-- Align the Delivery customer-search RPC parameter with the live frontend.
-- Delivery.html calls search_delivery_customers_for_order({ p_query: ... }).
-- The deployed function had the same SQL type but was named p_search, so
-- PostgREST could not resolve the named argument and returned 404.
drop function if exists public.search_delivery_customers_for_order(text);

create function public.search_delivery_customers_for_order(
  p_query text default ''::text
)
returns table(
  customer_id bigint,
  customer_name text,
  contact_number text,
  whatsapp_number text,
  full_address text,
  floor_number integer,
  lift_available boolean
)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_term text := trim(coalesce(p_query, ''));
  v_pattern text;
begin
  if v_uid is null then
    raise exception 'Authentication required';
  end if;

  select case lower(trim(coalesce(p.role, '')))
           when 'administrator' then 'admin'
           when 'delivery_staff' then 'delivery_boy'
           else lower(trim(coalesce(p.role, '')))
         end
    into v_role
    from public.profiles p
   where p.id = v_uid
     and p.is_active = true;

  if v_role is null or v_role not in ('admin', 'delivery_boy') then
    raise exception 'Access denied';
  end if;

  v_pattern := '%' ||
    replace(replace(replace(v_term, '\\', '\\\\'), '%', '\\%'), '_', '\\_') ||
    '%';

  return query
  select c.customer_id,
         c.customer_name,
         c.contact_number,
         c.whatsapp_number,
         a.full_address,
         coalesce(a.floor_number, 0),
         coalesce(a.lift_available, false)
    from public.customers c
    left join lateral (
      select ca.full_address, ca.floor_number, ca.lift_available
        from public.customer_addresses ca
       where ca.customer_id = c.customer_id
       order by ca.is_default desc nulls last, ca.address_id
       limit 1
    ) a on true
   where (v_term = ''
       or c.customer_name ilike v_pattern escape '\\'
       or coalesce(c.contact_number, '') ilike v_pattern escape '\\'
       or coalesce(c.whatsapp_number, '') ilike v_pattern escape '\\')
   order by c.customer_name
   limit 10;
end;
$$;

revoke all on function public.search_delivery_customers_for_order(text) from public, anon;
grant execute on function public.search_delivery_customers_for_order(text) to authenticated;
