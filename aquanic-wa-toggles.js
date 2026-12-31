/* Aquanic WhatsApp message toggles (Settings > WhatsApp messages).
   Stored in app_settings key 'whatsapp_message_toggles'. Default: all ON
   (existing behaviour). When a type is OFF, no same-day auto WhatsApp
   message of that type is sent; these toggles control same-day auto
   messages only. Backdated entries no longer need the toggles turned
   OFF: auto-WhatsApp for backdated entries is blocked, so entering
   multiple backdated orders does not spam/irritate the customer, and a
   backdated notification can be sent manually only via WhatsApp Centre.
   Frontend enforcement here + whatsapp-center/whatsapp-webhook must
   re-check server-side (see migration 202612290005 notes). */
(function(){
'use strict';
var TYPES={
  order_confirmation:'Order confirmation',
  delivery_assigned:'Delivery person assigned',
  delivered:'Order delivered + PDF bill',
  payment_received:'Payment received + PDF receipt',
  settlement_pdf:'Settlement PDF',
  quotation_manual:'Quotation / manual WhatsApp send',
  admin_notifications:'Admin notifications'
};
var TEMPLATE_TYPE={
  aquanic_order_booked_v2:'order_confirmation',
  aquanic_delivery_assigned_v2:'delivery_assigned',
  aquanic_order_delivered_pdf_v2:'delivered',
  aquanic_order_delivered:'delivered',
  aquanic_payment_received_pdf_v2:'payment_received',
  aquanic_payment_received:'payment_received',
  aquanic_customer_settlement_pdf_v2:'settlement_pdf',
  aquanic_customer_settlement:'settlement_pdf',
  aquanic_quotation_pdf_v1:'quotation_manual',
  aquanic_admin_new_order_v2:'admin_notifications',
  aquanic_admin_order_update_v2:'admin_notifications'
};
function defaults(){var d={};Object.keys(TYPES).forEach(function(k){d[k]=true});return d}
async function load(db){
  var out=defaults();
  try{
    var res=await db.from('app_settings').select('setting_value')
      .eq('setting_key','whatsapp_message_toggles').maybeSingle();
    var v=res&&res.data&&res.data.setting_value;
    if(v&&typeof v==='object')Object.keys(TYPES).forEach(function(k){
      if(typeof v[k]==='boolean')out[k]=v[k];});
  }catch(e){/* defaults ON until row exists */}
  return out;
}
async function isEnabled(db,type){
  if(!TYPES[type])return true;
  var t=await load(db);return t[type]!==false;
}
function typeForTemplate(name){return TEMPLATE_TYPE[name]||null}
async function isTemplateEnabled(db,name){
  var type=typeForTemplate(name);
  if(!type)return true; /* unknown/manual templates are not governed here */
  return isEnabled(db,type);
}
window.AquanicWaToggles={TYPES:TYPES,TEMPLATE_TYPE:TEMPLATE_TYPE,defaults:defaults,
  load:load,isEnabled:isEnabled,typeForTemplate:typeForTemplate,
  isTemplateEnabled:isTemplateEnabled};
})();
