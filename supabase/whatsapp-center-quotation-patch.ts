// ============================================================
// Aquanic POS quotation — direct WhatsApp API send patch
// for the Supabase Edge Function `whatsapp-center`
// (function lives only in Supabase, not in this repo).
//
// WHY: POS Billing "Send Quotation on WhatsApp" must send the
// quotation PDF straight to the customer via the WhatsApp API —
// no phone share sheet, no wa.me. There is NO approved quotation
// template yet, so step 1 is creating one in Meta (below); until
// it is Active, Meta rejects the send and POS shows
// "Quotation template is not approved/active yet".
//
// STEP 1 — create this template in Meta WhatsApp Manager under
// the live WABA (Aquanic water, +91 90675 05161):
//   Name:     aquanic_quotation_pdf_v1
//   Category: Utility
//   Language: English (en)   [matches existing _v2 templates]
//   Header:   Document (sample PDF required at creation)
//   Body:
//     Hello {{1}}, here is your Aquanic quotation.
//     Total amount: {{2}}
//     Date: {{3}}
//     Payment is collected upon delivery. Thank you for
//     choosing Aquanic.
//     - Team Aquanic
//   Footer:   Freshness in Every Drop.
//   Samples:  {{1}} Customer, {{2}} ₹50.00, {{3}} 29 Dec 2026
// Wait for status Active before testing a real send; first test
// to Nitish's own number, never straight to a customer.
//
// STEP 2 — paste this whole block into whatsapp-center (above
// the main handler), then in the handler, AFTER the existing
// auth/admin check and body parse, add:
//
//   if (body?.action === "send_quotation") {
//     return await handleSendQuotation(supabaseAdmin, body);
//   }
//
// Use whatever the existing service-role client variable is
// named in place of `supabaseAdmin`. Do not change: existing
// templates, auto-replies OFF guard, secrets, other actions.
// Env used (already set for whatsapp-center): WHATSAPP_PHONE_
// NUMBER_ID, META_GENERATE_TOKEN. Graph version defaults v26.0.
//
// POS sends: { action:"send_quotation",
//   template_name:"aquanic_quotation_pdf_v1",
//   recipient_number:"91XXXXXXXXXX", customer_id:number|null,
//   customer_name, quotation:{date,total,...},
//   pdf_filename, pdf_base64 }  (exact POS quotation PDF)
// Toggle: app_settings whatsapp_message_toggles.quotation_manual
// OFF -> { ok:true, result:{ skipped:true, reason:"toggle_off" } }
// ============================================================

const AQ_QUOTATION_TEMPLATE = "aquanic_quotation_pdf_v1";

function aqNormalizePhone(raw: unknown): string {
  let d = String(raw ?? "").replace(/\D/g, "");
  if (d.length === 11 && d[0] === "0") d = d.slice(1);
  if (d.length === 10) d = "91" + d;
  return /^91[6-9]\d{9}$/.test(d) ? d : "";
}

function aqJson(payload: unknown, status = 200): Response {
  return new Response(JSON.stringify(payload), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

async function aqQuotationToggleOn(supabaseAdmin: any): Promise<boolean> {
  try {
    const { data } = await supabaseAdmin
      .from("app_settings")
      .select("setting_value")
      .eq("setting_key", "whatsapp_message_toggles")
      .maybeSingle();
    // Missing row/key = ON (existing behaviour).
    return data?.setting_value?.quotation_manual !== false;
  } catch {
    return true;
  }
}

async function aqLogQuotation(
  supabaseAdmin: any,
  body: any,
  phone: string,
  status: string,
  providerId: string | null,
  error: string | null,
) {
  try {
    await supabaseAdmin.from("whatsapp_message_log").insert({
      customer_id: body?.customer_id ?? null,
      recipient_number: phone,
      template_name: AQ_QUOTATION_TEMPLATE,
      category: "utility",
      trigger_type: "pos_quotation",
      status,
      provider_message_id: providerId,
      error_message: error,
    });
  } catch { /* logging must never block the send result */ }
}

// deno-lint-ignore no-explicit-any
async function handleSendQuotation(supabaseAdmin: any, body: any): Promise<Response> {
  const phone = aqNormalizePhone(body?.recipient_number);
  if (!phone) return aqJson({ ok: false, error: "Invalid WhatsApp number" }, 400);

  if (!(await aqQuotationToggleOn(supabaseAdmin))) {
    return aqJson({
      ok: true,
      result: { skipped: true, reason: "toggle_off" },
    });
  }

  const name = String(body?.customer_name ?? "").trim().slice(0, 80) || "Customer";
  const total = Number(body?.quotation?.total);
  if (!Number.isFinite(total) || total < 0) {
    return aqJson({ ok: false, error: "Invalid quotation total" }, 400);
  }
  const date = String(body?.quotation?.date ?? "").trim().slice(0, 30) ||
    new Date().toLocaleDateString("en-IN", {
      day: "2-digit", month: "short", year: "numeric",
      timeZone: "Asia/Kolkata",
    });
  const filename = String(body?.pdf_filename ?? "Aquanic-Quotation.pdf")
    .replace(/[^\w.\- ]+/g, "-").slice(0, 80) || "Aquanic-Quotation.pdf";

  // Decode + sanity-check the PDF POS generated.
  const b64 = String(body?.pdf_base64 ?? "");
  if (!b64 || b64.length > 7_000_000) { // ~5 MB decoded cap
    return aqJson({ ok: false, error: "Quotation PDF missing or too large" }, 400);
  }
  let pdf: Uint8Array;
  try {
    const bin = atob(b64);
    pdf = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) pdf[i] = bin.charCodeAt(i);
  } catch {
    return aqJson({ ok: false, error: "Quotation PDF could not be read" }, 400);
  }
  if (String.fromCharCode(...pdf.subarray(0, 4)) !== "%PDF") {
    return aqJson({ ok: false, error: "Quotation file is not a PDF" }, 400);
  }

  const phoneId = Deno.env.get("WHATSAPP_PHONE_NUMBER_ID");
  const token = Deno.env.get("META_GENERATE_TOKEN");
  if (!phoneId || !token) {
    return aqJson({ ok: false, error: "WhatsApp is not configured" }, 500);
  }
  const graph = Deno.env.get("WHATSAPP_GRAPH_VERSION") ||
    Deno.env.get("META_GRAPH_VERSION") || "v26.0";
  const base = `https://graph.facebook.com/${graph}/${phoneId}`;

  try {
    // 1) Upload the PDF as WhatsApp media.
    const form = new FormData();
    form.append("messaging_product", "whatsapp");
    form.append("type", "application/pdf");
    form.append(
      "file",
      new Blob([pdf], { type: "application/pdf" }),
      filename,
    );
    const upRes = await fetch(`${base}/media`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}` },
      body: form,
    });
    const up = await upRes.json().catch(() => ({}));
    if (!upRes.ok || !up?.id) {
      throw new Error(
        up?.error?.message || `Media upload failed (${upRes.status})`,
      );
    }

    // 2) Send the approved Document-header template.
    const totalText = "₹" + total.toLocaleString("en-IN", {
      minimumFractionDigits: 2, maximumFractionDigits: 2,
    });
    const sendRes = await fetch(`${base}/messages`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify({
        messaging_product: "whatsapp",
        recipient_type: "individual",
        to: phone,
        type: "template",
        template: {
          name: AQ_QUOTATION_TEMPLATE,
          language: { code: "en" },
          components: [
            {
              type: "header",
              parameters: [{
                type: "document",
                document: { id: up.id, filename },
              }],
            },
            {
              type: "body",
              parameters: [
                { type: "text", text: name },
                { type: "text", text: totalText },
                { type: "text", text: date },
              ],
            },
          ],
        },
      }),
    });
    const sent = await sendRes.json().catch(() => ({}));
    if (!sendRes.ok) {
      throw new Error(
        sent?.error?.message || `WhatsApp send failed (${sendRes.status})`,
      );
    }
    const providerId = sent?.messages?.[0]?.id ?? null;
    await aqLogQuotation(supabaseAdmin, body, phone, "sent", providerId, null);
    return aqJson({
      ok: true,
      result: { sent: true, phone, template: AQ_QUOTATION_TEMPLATE, provider_message_id: providerId },
    });
  } catch (e) {
    const msg = String((e as Error)?.message || e);
    await aqLogQuotation(supabaseAdmin, body, phone, "failed", null, msg);
    return aqJson({ ok: false, error: msg }, 502);
  }
}
