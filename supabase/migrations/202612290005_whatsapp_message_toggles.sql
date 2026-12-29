-- WhatsApp message toggles (Settings > WhatsApp messages, admin only).
-- Stored in app_settings key 'whatsapp_message_toggles'. Default all ON
-- (existing behaviour). OFF = that type of WhatsApp message is not sent,
-- e.g. while entering backdated orders so customers are not confused.
insert into public.app_settings
  (setting_key, setting_value, setting_category, is_editable)
values (
  'whatsapp_message_toggles',
  '{"order_confirmation":true,"delivery_assigned":true,"delivered":true,"payment_received":true,"settlement_pdf":true,"quotation_manual":true,"admin_notifications":true}'::jsonb,
  'whatsapp',
  true
)
on conflict (setting_key) do nothing;

-- SERVER ENFORCEMENT (required, functions live only in Supabase):
-- whatsapp-center + whatsapp-webhook + any DB trigger / delivery-push
-- that sends a customer/admin WhatsApp message MUST re-check this
-- setting before sending, so auto-sends (order booked, assigned,
-- delivered) also stop when OFF -- frontend checks alone are not enough
-- for server-triggered messages.
--
-- Map template/trigger -> toggle key:
--   aquanic_order_booked_v2              -> order_confirmation
--   aquanic_delivery_assigned_v2         -> delivery_assigned
--   aquanic_order_delivered_pdf_v2       -> delivered
--   aquanic_payment_received_pdf_v2      -> payment_received
--   aquanic_customer_settlement_pdf_v2   -> settlement_pdf
--   admin new order / order update       -> admin_notifications
--   (quotation_manual is frontend share-sheet only)
--
-- Pseudocode at top of every send path:
--   const { data } = await supabase.from('app_settings')
--     .select('setting_value').eq('setting_key','whatsapp_message_toggles')
--     .maybeSingle();
--   const toggles = data?.setting_value ?? {};
--   if (toggles[toggleKey] === false)
--     return { ok:true, result:{ skipped:true,
--       reason:'WhatsApp ' + toggleKey + ' is OFF in Settings' } };
-- Missing row/key = ON (default). Customer auto-replies stay fully OFF
-- regardless (existing AUTO_REPLIES_OFF guard unchanged).
notify pgrst, 'reload schema';
