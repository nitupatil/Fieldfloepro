-- ============================================================================
-- 202612300013: central pickup/warehouse stock on delivery order create
-- ============================================================================
-- User direction (2026-12-30): all filled jar stock stays in the
-- warehouse/pickup; delivery person has no own stock. Pickup stock rises
-- when filled jars arrive and falls on delivery. The error
-- "Insufficient own filled stock for 20L: available 0" must not appear.
--
-- This redefines public.create_delivery_order preserving the entire live
-- logic, columns and signature, changing ONLY the stock check:
--   before: delivery_boy checked against employee/<uid> filled balance;
--   after:  every role checks warehouse/pickup company/null filled balance
--           minus active reservations (status='reserved') for that jar_type.
-- No employee jar balance is read. The reserve-on-create trigger on
-- order_items (migration 010) remains and records the reservation.
-- Idempotent: re-running redefines the same function.
-- ============================================================================

begin;

create or replace function public.create_delivery_order(
  p_customer_name text,
  p_mobile text,
  p_full_address text,
  p_landmark text,
  p_floor_number integer,
  p_lift_available boolean,
  p_items jsonb,
  p_notes text default null::text,
  p_discount numeric default 0
)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_customer_id bigint;
  v_address_id bigint;
  v_order_id bigint;
  v_subtotal numeric := 0;
  v_delivery numeric := 0;
  v_total numeric;
  v_item jsonb;
  v_product public.products%rowtype;
  v_qty integer;
  v_price numeric;
  v_available integer;
begin
  if v_uid is null then
    raise exception 'Login required';
  end if;

  select role into v_role from public.profiles where id = v_uid;
  if v_role is null or v_role not in ('admin', 'staff', 'delivery_boy') then
    raise exception 'Not allowed to create order';
  end if;

  if coalesce(trim(p_customer_name), '') = ''
     or coalesce(trim(p_mobile), '') = ''
     or coalesce(trim(p_full_address), '') = '' then
    raise exception 'Customer name, mobile and address required';
  end if;

  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) = 0 then
    raise exception 'At least one item required';
  end if;

  select customer_id into v_customer_id
  from public.customers
  where mobile = trim(p_mobile)
  limit 1;

  if v_customer_id is null then
    insert into public.customers(name, mobile, created_by)
    values (trim(p_customer_name), trim(p_mobile), v_uid)
    returning customer_id into v_customer_id;
  end if;

  insert into public.customer_addresses(
    customer_id, address_line_1, landmark, floor_number, lift_available, created_by
  )
  values (
    v_customer_id,
    trim(p_full_address),
    nullif(trim(coalesce(p_landmark, '')), ''),
    coalesce(p_floor_number, 0),
    coalesce(p_lift_available, false),
    v_uid
  )
  returning address_id into v_address_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    select * into v_product
    from public.products
    where product_id = (v_item->>'product_id')::bigint
      and is_active = true;
    if not found then
      raise exception 'Product missing or inactive';
    end if;

    v_qty := (v_item->>'quantity')::integer;
    if v_qty is null or v_qty <= 0 then
      raise exception 'Invalid quantity';
    end if;

    select coalesce(cpp.unit_price, v_product.selling_price) into v_price
    from (select 1) x
    left join public.customer_product_prices cpp
      on cpp.customer_id = v_customer_id
     and cpp.product_id = v_product.product_id
     and cpp.is_active = true;

    v_subtotal := v_subtotal + (v_price * v_qty);
    v_delivery := v_delivery + (
      public.calculate_delivery_charge(
        v_product.jar_type,
        coalesce(p_floor_number, 0),
        coalesce(p_lift_available, false)
      ) * v_qty
    );

    -- Central warehouse/pickup stock only (all roles): filled balance at
    -- company/null minus jars already reserved for active orders.
    -- Delivery person own/employee stock is never read.
    select
      coalesce((
        select balance
        from public.jar_location_balances
        where location_type = 'company'
          and location_id is null
          and jar_type = v_product.jar_type
          and jar_condition = 'filled'
      ), 0)
      - coalesce((
        select sum(quantity)
        from public.inventory_reservations
        where status = 'reserved'
          and jar_type = v_product.jar_type
      ), 0)
    into v_available;

    if coalesce(v_available, 0) < v_qty then
      raise exception 'Insufficient filled jars in warehouse for %: available %',
        v_product.jar_type, coalesce(v_available, 0);
    end if;
  end loop;

  if p_discount > v_subtotal + v_delivery then
    raise exception 'Discount exceeds order value';
  end if;

  v_total := v_subtotal + v_delivery - coalesce(p_discount, 0);

  insert into public.orders(
    customer_id, address_id, order_status, assigned_delivery_person,
    order_description, basic_requirements, subtotal, delivery_charge,
    discount, total_amount, payment_status, amount_received, created_by
  )
  values (
    v_customer_id,
    v_address_id,
    case when v_role = 'delivery_boy' then 'assigned' else 'pending' end,
    case when v_role = 'delivery_boy' then v_uid else null end,
    'Additional delivery order',
    p_notes,
    v_subtotal,
    v_delivery,
    coalesce(p_discount, 0),
    v_total,
    'unpaid',
    0,
    v_uid
  )
  returning order_id into v_order_id;

  for v_item in select value from jsonb_array_elements(p_items) loop
    select * into v_product
    from public.products
    where product_id = (v_item->>'product_id')::bigint;

    v_qty := (v_item->>'quantity')::integer;

    select coalesce(cpp.unit_price, v_product.selling_price) into v_price
    from (select 1) x
    left join public.customer_product_prices cpp
      on cpp.customer_id = v_customer_id
     and cpp.product_id = v_product.product_id
     and cpp.is_active = true;

    insert into public.order_items(
      order_id, product_id, quantity, unit_price,
      filled_jars_delivered, empty_jars_received
    )
    values (v_order_id, v_product.product_id, v_qty, v_price, v_qty, 0);
  end loop;

  return jsonb_build_object(
    'ok', true,
    'order_id', v_order_id,
    'customer_id', v_customer_id,
    'address_id', v_address_id,
    'order_status',
      case when v_role = 'delivery_boy' then 'assigned' else 'pending' end,
    'payment_status', 'unpaid',
    'credit_allowed', true
  );
end
$function$;

commit;

notify pgrst, 'reload schema';
