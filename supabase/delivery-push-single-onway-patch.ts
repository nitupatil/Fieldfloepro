// =====================================================================
// delivery-push patch: ONE customer WhatsApp for Delivery-created orders
// =====================================================================
// The live `delivery-push` Edge Function source is NOT in this repo, so
// this file is the exact patch to paste into it in the Supabase
// dashboard (Edge Functions -> delivery-push -> code), then Deploy.
// Apply migration 202612300007_delivery_single_onway_whatsapp_fix.sql FIRST (006 failed/rolled back -- never apply it).
//
// WHY: a Delivery Create order is inserted, then confirmed+assigned.
// delivery-push reacts to each event, so the customer got ~3 messages
// (booked/confirm + assigned + on the way). Nitish wants exactly one:
// delivery on the way. Admin notifications stay unchanged.
//
// HOW TO INTEGRATE (3 small edits in delivery-push):
//
// 1. Paste the aqClaimCustomerWhatsApp() helper below into the file
//    (top level, next to the other helpers). It uses the function's
//    existing service-role Supabase client -- pass that client in.
//    If the client variable has another name, just pass that variable.
//
// 2. Before EVERY customer send, ask the claim RPC and skip the send
//    when it says send:false. Map template -> event kind:
//      aquanic_order_booked_v2        -> 'booked'
//      aquanic_delivery_assigned_v2   -> 'assigned'
//      any on-the-way/out-for-delivery customer template -> 'on_way'
//    Example, right before the existing customer template send:
//
//      const claim = await aqClaimCustomerWhatsApp(
//        supabase, orderId, 'booked');
//      if (claim.send) {
//        ... existing customer send code, unchanged ...
//      } else {
//        console.log('customer WhatsApp skipped', orderId, claim.reason);
//      }
//
//    Do the same with 'assigned' / 'on_way' at those send sites.
//    Do NOT wrap admin sends (aquanic_admin_new_order_v2 /
//    aquanic_admin_order_update_v2) -- admin notifications are unchanged.
//
// 3. Deploy. Keep Verify JWT setting exactly as it is now.
//
// Behaviour after this patch + migration 007:
//   * Delivery Create order (created_via='delivery_create'):
//     booked suppressed; assigned/on-way share one claim -> exactly
//     ONE customer message (the delivery-assigned / on-the-way one),
//     even if events retry or replay.
//   * Public/POS order: booked confirmation still sends once; later
//     assigned and out-for-delivery still send as before (deduped).
//   * Settings toggles: order_confirmation OFF -> no booked;
//     delivery_assigned OFF -> no assigned/on-way (incl. the single
//     Delivery-create message). Customer auto-replies stay fully OFF.
// =====================================================================

// deno-lint-ignore no-explicit-any
async function aqClaimCustomerWhatsApp(
  // deno-lint-ignore no-explicit-any
  supabase: any,
  orderId: number | string,
  eventKind: "booked" | "assigned" | "on_way",
): Promise<{ send: boolean; reason?: string }> {
  try {
    const { data, error } = await supabase.rpc(
      "claim_customer_whatsapp_event",
      { p_order_id: Number(orderId), p_event_kind: eventKind },
    );
    if (error) throw error;
    if (data && typeof data.send === "boolean") return data;
    return { send: false, reason: "claim_rpc_bad_response" };
  } catch (e) {
    // Fail OPEN only on infrastructure error (e.g. migration not yet
    // applied) so customers never silently lose every message; the
    // duplicate-message bug then stays visible instead of hidden.
    console.error("claim_customer_whatsapp_event failed", orderId, e);
    return { send: true, reason: "claim_rpc_error_fail_open" };
  }
}
