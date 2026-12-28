// Aquanic Razorpay dynamic UPI QR collections.
// Deploy: supabase functions deploy razorpay-qr --no-verify-jwt
//   (--no-verify-jwt because the Razorpay webhook has no Supabase JWT;
//    create/status actions verify the staff JWT manually below, and the
//    webhook verifies the Razorpay HMAC signature instead.)
// Secrets (Supabase Edge Function secrets, never frontend/chat):
//   RAZORPAY_KEY_ID, RAZORPAY_KEY_SECRET, RAZORPAY_WEBHOOK_SECRET
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are injected by Supabase.
// Razorpay dashboard webhook URL:
//   https://pldwrbjolcytodqedrqc.supabase.co/functions/v1/razorpay-qr?webhook=1
//   event: qr_code.credited (also enable qr_code.closed if desired)

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const RZP_KEY_ID = Deno.env.get("RAZORPAY_KEY_ID") || "";
const RZP_KEY_SECRET = Deno.env.get("RAZORPAY_KEY_SECRET") || "";
const RZP_WEBHOOK_SECRET = Deno.env.get("RAZORPAY_WEBHOOK_SECRET") || "";

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function sb(path: string, init: RequestInit = {}, asUserJwt?: string) {
  const res = await fetch(`${SUPABASE_URL}/rest/v1/${path}`, {
    ...init,
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${asUserJwt || SERVICE_KEY}`,
      "Content-Type": "application/json",
      Prefer: "return=representation",
      ...(init.headers || {}),
    },
  });
  const text = await res.text();
  let data: any = null;
  try { data = text ? JSON.parse(text) : null; } catch { data = text; }
  return { ok: res.ok, status: res.status, data };
}

async function requireStaff(req: Request) {
  const jwt = (req.headers.get("Authorization") || "").replace(/^Bearer\s+/i, "");
  if (!jwt) return null;
  const ures = await fetch(`${SUPABASE_URL}/auth/v1/user`, {
    headers: { apikey: SERVICE_KEY, Authorization: `Bearer ${jwt}` },
  });
  if (!ures.ok) return null;
  const user = await ures.json();
  const { data } = await sb(`profiles?id=eq.${user.id}&select=id,role,is_active,full_name`);
  const profile = Array.isArray(data) ? data[0] : null;
  if (!profile || profile.is_active !== true) return null;
  const role = String(profile.role || "").trim().toLowerCase()
    .replace("administrator", "admin").replace("delivery_staff", "delivery_boy");
  if (!["admin", "delivery_boy"].includes(role)) return null;
  return { id: user.id, role, name: profile.full_name || "Staff" };
}

async function razorpay(path: string, init: RequestInit = {}) {
  const res = await fetch(`https://api.razorpay.com/v1/${path}`, {
    ...init,
    headers: {
      Authorization: "Basic " + btoa(`${RZP_KEY_ID}:${RZP_KEY_SECRET}`),
      "Content-Type": "application/json",
      ...(init.headers || {}),
    },
  });
  const data = await res.json().catch(() => ({}));
  return { ok: res.ok, status: res.status, data };
}

async function recordPayment(qrId: string, paymentId: string, amountPaise: number, raw: unknown) {
  const { ok, data } = await sb("rpc/record_razorpay_qr_payment", {
    method: "POST",
    body: JSON.stringify({ p_qr_id: qrId, p_payment_id: paymentId, p_amount_paise: amountPaise, p_raw: raw }),
  });
  if (!ok) throw new Error(data?.message || "Recording failed");
  return data;
}

async function handleCreate(req: Request, body: any) {
  const staff = await requireStaff(req);
  if (!staff) return json({ error: "Authentication required" }, 401);
  if (!RZP_KEY_ID || !RZP_KEY_SECRET) {
    return json({ error: "Razorpay setup pending: add RAZORPAY_KEY_ID and RAZORPAY_KEY_SECRET in Supabase Edge Function secrets.", setup_pending: true }, 503);
  }
  const context = body.context === "settlement" ? "settlement" : "order";
  const orderId = body.order_id ? Number(body.order_id) : null;
  const customerId = body.customer_id ? Number(body.customer_id) : null;
  const amount = Math.round(Number(body.amount) * 100) / 100;
  let orderPart = Math.round(Number(body.order_part || 0) * 100) / 100;
  let depositPart = Math.round(Number(body.deposit_part || 0) * 100) / 100;
  if (!Number.isFinite(amount) || amount <= 0) return json({ error: "Enter a valid amount" }, 400);
  if (Math.abs(orderPart + depositPart - amount) > 0.009) {
    // Default split: everything to the order when no split was supplied.
    orderPart = orderId ? amount : 0;
    depositPart = orderId ? 0 : amount;
  }

  // Server-side caps from live data (frontend amounts are never trusted).
  let resolvedCustomerId = customerId;
  if (orderId) {
    const { data } = await sb(`orders?order_id=eq.${orderId}&select=order_id,customer_id,total_amount,amount_received,jar_deposit_amount,order_status,assigned_delivery_person`);
    const order = Array.isArray(data) ? data[0] : null;
    if (!order) return json({ error: "Order not found" }, 404);
    if (["cancelled", "refunded"].includes(String(order.order_status).toLowerCase()))
      return json({ error: "Order is cancelled" }, 400);
    if (staff.role === "delivery_boy" && order.assigned_delivery_person !== staff.id)
      return json({ error: "This order is not assigned to you" }, 403);
    resolvedCustomerId = resolvedCustomerId || order.customer_id;
    const orderDue = Math.max(0, Number(order.total_amount || 0) - Number(order.amount_received || 0));
    if (orderPart > orderDue + 0.009)
      return json({ error: `Order part exceeds order due ₹${orderDue.toFixed(2)}` }, 400);
    if (depositPart > Number(order.jar_deposit_amount || 0) + 0.009)
      return json({ error: "Deposit part exceeds jar deposit on this order" }, 400);
  } else if (resolvedCustomerId && staff.role === "delivery_boy") {
    const { data } = await sb(`orders?customer_id=eq.${resolvedCustomerId}&assigned_delivery_person=eq.${staff.id}&select=order_id&limit=1`);
    if (!Array.isArray(data) || !data.length)
      return json({ error: "You can only collect from customers assigned to your deliveries" }, 403);
  }
  if (!orderId && !resolvedCustomerId) return json({ error: "Order or customer is required" }, 400);

  const closeBy = Math.floor(Date.now() / 1000) + 30 * 60;
  const { ok, data: rows } = await sb("razorpay_qr_collections", {
    method: "POST",
    body: JSON.stringify({
      context, order_id: orderId, customer_id: resolvedCustomerId,
      amount_paise: Math.round(amount * 100), order_part: orderPart,
      deposit_part: depositPart, status: "created", created_by: staff.id,
      expires_at: new Date(closeBy * 1000).toISOString(),
    }),
  });
  if (!ok || !rows?.[0]) return json({ error: "Could not start QR collection. Run the Razorpay SQL migration first." }, 500);
  const collection = rows[0];

  const rzp = await razorpay("payments/qr_codes", {
    method: "POST",
    body: JSON.stringify({
      type: "upi_qr", name: "Aquanic", usage: "single_use",
      fixed_amount: true, payment_amount: Math.round(amount * 100),
      description: orderId ? `Aquanic order #${orderId} payment` : "Aquanic settlement payment",
      close_by: closeBy,
      notes: { collection_id: collection.id, order_id: orderId ? String(orderId) : "", customer_id: resolvedCustomerId ? String(resolvedCustomerId) : "", context },
    }),
  });
  if (!rzp.ok || !rzp.data?.id) {
    await sb(`razorpay_qr_collections?id=eq.${collection.id}`, {
      method: "PATCH", body: JSON.stringify({ status: "failed", raw: rzp.data }),
    });
    return json({ error: rzp.data?.error?.description || "Razorpay QR creation failed. Check keys and that QR Codes are enabled on the Razorpay account." }, 502);
  }
  await sb(`razorpay_qr_collections?id=eq.${collection.id}`, {
    method: "PATCH",
    body: JSON.stringify({
      razorpay_qr_id: rzp.data.id, image_url: rzp.data.image_url || null,
      short_url: rzp.data.short_url || null,
      expires_at: rzp.data.close_by ? new Date(rzp.data.close_by * 1000).toISOString() : collection.expires_at,
      raw: rzp.data,
    }),
  });
  return json({
    collection_id: collection.id, qr_id: rzp.data.id,
    image_url: rzp.data.image_url, short_url: rzp.data.short_url,
    amount, expires_at: rzp.data.close_by ? new Date(rzp.data.close_by * 1000).toISOString() : collection.expires_at,
    status: "created",
  });
}

async function handleStatus(req: Request, body: any) {
  const staff = await requireStaff(req);
  if (!staff) return json({ error: "Authentication required" }, 401);
  const { data } = await sb(`razorpay_qr_collections?id=eq.${body.collection_id}&select=*`);
  const row = Array.isArray(data) ? data[0] : null;
  if (!row) return json({ error: "Collection not found" }, 404);
  if (staff.role !== "admin" && row.created_by !== staff.id)
    return json({ error: "Access denied" }, 403);
  if (row.status === "recorded") {
    return json({ status: "recorded", amount: row.amount_paise / 100, order_part: row.order_part, deposit_part: row.deposit_part, razorpay_payment_id: row.razorpay_payment_id, order_id: row.order_id });
  }
  if (row.razorpay_qr_id && RZP_KEY_ID && RZP_KEY_SECRET) {
    // Poll Razorpay as a fallback in case the webhook is delayed/missed.
    const rzp = await razorpay(`payments/qr_codes/${row.razorpay_qr_id}/payments`);
    const payments = rzp.data?.items || [];
    const paid = payments.find((p: any) => ["captured", "authorized"].includes(p.status));
    if (paid) {
      const recorded = await recordPayment(row.razorpay_qr_id, paid.id, paid.amount, { source: "poll", payment: paid });
      return json({ status: "recorded", ...recorded });
    }
  }
  const expired = row.expires_at && new Date(row.expires_at) < new Date();
  return json({ status: expired ? "expired" : row.status, amount: row.amount_paise / 100, expires_at: row.expires_at });
}

async function handleWebhook(req: Request) {
  const raw = await req.text();
  if (!RZP_WEBHOOK_SECRET) return json({ error: "Webhook secret not configured" }, 503);
  const signature = req.headers.get("x-razorpay-signature") || "";
  const key = await crypto.subtle.importKey(
    "raw", new TextEncoder().encode(RZP_WEBHOOK_SECRET),
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const digest = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(raw));
  const expected = [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
  if (signature.length !== expected.length ||
      ![...signature].every((c, i) => c === expected[i])) {
    return json({ error: "Invalid signature" }, 400);
  }
  const event = JSON.parse(raw);
  if (event.event === "qr_code.credited") {
    const qr = event.payload?.qr_code?.entity;
    const payment = event.payload?.payment?.entity;
    if (qr?.id && payment?.id) {
      await recordPayment(qr.id, payment.id, payment.amount, { source: "webhook", event_id: req.headers.get("x-razorpay-event-id"), payment });
    }
  }
  return json({ ok: true });
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  const url = new URL(req.url);
  try {
    if (url.searchParams.get("webhook") === "1") return await handleWebhook(req);
    const body = await req.json().catch(() => ({}));
    if (body.action === "create") return await handleCreate(req, body);
    if (body.action === "status") return await handleStatus(req, body);
    return json({ error: "Unknown action" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message || "Server error" }, 500);
  }
});
