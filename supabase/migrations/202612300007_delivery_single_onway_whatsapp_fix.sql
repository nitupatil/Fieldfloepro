-- Delivery Create order: exactly ONE customer WhatsApp (delivery on the way).
-- CORRECTED migration -- SUPERSEDES 202612300006_delivery_single_onway_whatsapp.sql.
--
-- 006 FAILED when applied live on 2026-12-30 and rolled back completely
-- (nothing from it exists in the live database). DO NOT apply 006.
-- Apply THIS file (007) instead; it is self-contained and idempotent.
--
-- Live schema verified via pg_attribute on 2026-12-30:
--   * public.order_whatsapp_notifications ALREADY EXISTS as the WhatsApp
--     send-log (id, order_id, recipient_type, template_name,
--     whatsapp_number, status, error_message, sent_at). This migration
--     does NOT read, write or alter it in any way.
--   * public.whatsapp_customer_event_claims does NOT exist yet -- the
--     claims live in that NEW table, created below.
--   * public.orders.created_via ALREADY EXISTS (text, NOT NULL). The
--     "add column if not exists" below is a no-op live; existing values
--     and defaults from the current create RPCs are untouched.
--
-- Problem (Nitish, 2026-12-30): an order added from Delivery Create sent
-- ~3 customer messages (confirm/booked + assigned + on the way) because
-- the order was inserted as pending and then updated to
-- confirmed+assigned, and delivery-push reacts to each DB event.
--
-- Fix, in three parts:
--  1. create_delivery_order_confirmed(): create + confirm + assign in ONE
--     transaction and stamp orders.created_via='delivery_create' before
--     commit, so by the time any webhook/delivery-push event is handled
--     the order row already says how it was created. Only this RPC writes
--     the exact value 'delivery_create', so public/POS orders (created
--     through create_fieldflow_order_finalized / public-order) can never
--     be misclassified as delivery-created.
--  2. whatsapp_customer_event_claims + claim_customer_whatsapp_event():
--     delivery-push asks this RPC before every CUSTOMER send.
--       * delivery_create order: 'booked' is suppressed; 'assigned' and
--         'on_way' share one claim slot, so exactly one on-the-way
--         message is sent and retries/replays are deduped.
--       * any other order (public/POS): booked/assigned/on_way each
--         claim their own slot -- behaviour unchanged, still deduped.
--       * Settings toggles respected: booked -> order_confirmation,
--         assigned/on_way -> delivery_assigned. Toggle OFF = no send
--         (and no claim, so turning it back ON is not poisoned).
--     Admin notifications never call this RPC and are unchanged.
--     No backfill from order_whatsapp_notifications: claims start empty
--     and only gate sends that happen after the edge patch is deployed.
--  3. Edge patch: supabase/delivery-push-single-onway-patch.ts must be
--     pasted into the live delivery-push function (its source is not in
--     this repo). Until that deploy, messages behave as before.

begin;

-- Live: already exists (text NOT NULL) -> no-op. Fresh DB: added nullable.
alter table public.orders
  add column if not exists created_via text;

-- NEW claims table (never the existing order_whatsapp_notifications log).
create table if not exists public.whatsapp_customer_event_claims (
  order_id   bigint not null,
  slot       text   not null,
  claimed_at timestamptz not null default now(),
  primary key (order_id, slot)
);
-- Idempotent guards if the table ever pre-exists in another shape.
alter table public.whatsapp_customer_event_claims
  add column if not exists slot text;
alter table public.whatsapp_customer_event_claims
  add column if not exists claimed_at timestamptz not null default now();
create unique index if not exists whatsapp_customer_event_claims_order_slot_uidx
  on public.whatsapp_customer_event_claims (order_id, slot);
alter table public.whatsapp_customer_event_claims enable row level security;
-- No policies: only the security-definer RPC below (and service_role)
-- can touch claims. Authenticated/anon get nothing directly.
revoke all on public.whatsapp_customer_event_claims from public, anon, authenticated;

create or replace function public.claim_customer_whatsapp_event(
  p_order_id bigint,
  p_event_kind text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_slot text;
  v_created_via text;
  v_toggles jsonb;
  v_toggle_key text;
  v_claimed boolean;
begin
  v_kind := case lower(trim(coalesce(p_event_kind, '')))
    when 'booked' then 'booked'
    when 'confirm' then 'booked'
    when 'confirmation' then 'booked'
    when 'order_booked' then 'booked'
    when 'order_confirmation' then 'booked'
    when 'assigned' then 'assigned'
    when 'delivery_assigned' then 'assigned'
    when 'on_way' then 'on_way'
    when 'on_the_way' then 'on_way'
    when 'out_for_delivery' then 'on_way'
    else null
  end;
  if v_kind is null or p_order_id is null then
    return jsonb_build_object('send', false, 'reason', 'unknown_event');
  end if;

  select o.created_via into v_created_via
    from public.orders o where o.order_id = p_order_id;
  if not found then
    return jsonb_build_object('send', false, 'reason', 'order_not_found');
  end if;

  -- Settings WhatsApp toggles (missing row/key = ON, as elsewhere).
  select s.setting_value into v_toggles
    from public.app_settings s
   where s.setting_key = 'whatsapp_message_toggles';
  v_toggle_key := case when v_kind = 'booked'
                       then 'order_confirmation'
                       else 'delivery_assigned' end;
  if v_toggles is not null
     and jsonb_typeof(v_toggles) = 'object'
     and v_toggles -> v_toggle_key = 'false'::jsonb then
    return jsonb_build_object('send', false, 'reason', 'toggle_off',
                              'toggle', v_toggle_key);
  end if;

  if v_created_via = 'delivery_create' then
    -- Delivery-created + already confirmed/assigned: no confirmation
    -- message, and assigned/on-way collapse into ONE message.
    if v_kind = 'booked' then
      return jsonb_build_object('send', false,
                                'reason', 'delivery_create_single_onway');
    end if;
    v_slot := 'on_way';
  else
    v_slot := v_kind;
  end if;

  insert into public.whatsapp_customer_event_claims (order_id, slot)
  values (p_order_id, v_slot)
  on conflict (order_id, slot) do nothing
  returning true into v_claimed;

  if v_claimed then
    return jsonb_build_object('send', true, 'slot', v_slot);
  end if;
  return jsonb_build_object('send', false, 'reason', 'already_sent',
                            'slot', v_slot);
end;
$$;
revoke all on function public.claim_customer_whatsapp_event(bigint, text)
  from public, anon, authenticated;
grant execute on function public.claim_customer_whatsapp_event(bigint, text)
  to service_role;

-- Create + confirm + assign atomically, stamped as delivery-created.
-- Signature matches Delivery.html exactly:
--   rpc('create_delivery_order_confirmed', {p_customer_name, p_mobile,
--     p_full_address, p_floor_number, p_lift_available, p_items, p_notes,
--     p_discount, p_deposit_quantity, p_employee_id})
create or replace function public.create_delivery_order_confirmed(
  p_customer_name text,
  p_mobile text,
  p_full_address text,
  p_floor_number integer,
  p_lift_available boolean,
  p_items jsonb,
  p_notes text,
  p_discount numeric,
  p_deposit_quantity integer,
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_result jsonb;
  v_order_id bigint;
begin
  v_result := public.create_delivery_order_with_deposit(
    p_customer_name := p_customer_name,
    p_mobile := p_mobile,
    p_full_address := p_full_address,
    p_floor_number := p_floor_number,
    p_lift_available := p_lift_available,
    p_items := p_items,
    p_notes := p_notes,
    p_discount := p_discount,
    p_deposit_quantity := p_deposit_quantity
  );
  v_order_id := nullif(v_result ->> 'order_id', '')::bigint;
  if v_order_id is null then
    raise exception 'Order was created but no order number was returned';
  end if;

  update public.orders
     set created_via = 'delivery_create'
   where order_id = v_order_id;

  perform public.confirm_assign_delivery_created_order(
    p_order_id := v_order_id,
    p_employee_id := p_employee_id
  );

  return v_result || jsonb_build_object(
    'order_id', v_order_id,
    'order_status', 'confirmed',
    'assigned_delivery_person', p_employee_id,
    'created_via', 'delivery_create'
  );
end;
$$;
revoke all on function public.create_delivery_order_confirmed(
  text, text, text, integer, boolean, jsonb, text, numeric, integer, uuid)
  from public, anon;
grant execute on function public.create_delivery_order_confirmed(
  text, text, text, integer, boolean, jsonb, text, numeric, integer, uuid)
  to authenticated;

commit;
notify pgrst, 'reload schema';
