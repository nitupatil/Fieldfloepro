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
//   events: qr_code.credited, payment_link.paid
// Admin payment-method toggles (Settings > Payment methods, app_settings
// key payment_methods_enabled) are enforced here server-side too: a method
// admin turned OFF cannot create a QR/payment link even if the UI is bypassed.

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


const PM_DEFAULTS: Record<string, boolean> = {
  upi_qr: true, credit_card: true, debit_card: true,
  netbanking: true, wallet: true, cod: true,
};
async function paymentMethods(): Promise<Record<string, boolean>> {
  const enabled = { ...PM_DEFAULTS };
  try {
    const { data } = await sb("app_settings?setting_key=eq.payment_methods_enabled&select=setting_value");
    const v = Array.isArray(data) ? data[0]?.setting_value : null;
    if (v && typeof v === "object") {
      for (const k of Object.keys(PM_DEFAULTS)) if (typeof v[k] === "boolean") enabled[k] = v[k];
    }
  } catch { /* defaults until admin saves toggles */ }
  return enabled;
}
const PM_LABELS: Record<string, string> = {
  upi_qr: "UPI QR", credit_card: "Credit Card", debit_card: "Debit Card",
  netbanking: "Net Banking", wallet: "Wallet", cod: "Cash / COD",
};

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

async function recordPayment(qrId: string, paymentId: string, amountPaise: number, raw: unknown, method = "upi") {
  const { ok, data } = await sb("rpc/record_razorpay_qr_payment", {
    method: "POST",
    body: JSON.stringify({ p_qr_id: qrId, p_payment_id: paymentId, p_amount_paise: amountPaise, p_raw: raw, p_method: method }),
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
  const method = ["upi_qr", "credit_card", "debit_card", "netbanking", "wallet"].includes(body.method)
    ? body.method : "upi_qr";
  const enabled = await paymentMethods();
  if (!enabled[method]) {
    return json({ error: `${PM_LABELS[method]} is OFF by admin. Ask admin to enable it in Settings > Payment methods.`, method_disabled: true }, 403);
  }
  const context = body.context === "settlement" ? "settlement" : "order";
  const orderId = body.order_id ? Number(body.order_id) : null;
  const customerId = body.customer_id ? Number(body.customer_id) : null;
  const amount = Math.round(Number(body.amount) * 100) / 100;
  const partialSingle = body.partial_single === true;
  const allocations = Array.isArray(body.allocations) && body.allocations.length
    ? body.allocations.map((a: any) => ({
        order_id: Number(a.order_id),
        order_part: Math.round(Number(a.order_part || 0) * 100) / 100,
        deposit_part: Math.round(Number(a.deposit_part || 0) * 100) / 100,
        credit_part: Math.round(Number(a.credit_part || 0) * 100) / 100,
      }))
    : null;
  if (allocations) {
    const allocGross = allocations.reduce((n: number, a: any) => n + a.order_part + a.deposit_part, 0);
    const allocCredit = allocations.reduce((n: number, a: any) => n + (a.credit_part || 0), 0);
    if (allocations.some((a: any) => (a.credit_part || 0) < 0 || (a.credit_part || 0) > a.order_part + a.deposit_part + 0.009))
      return json({ error: "Credit applied cannot exceed selected transaction amount" }, 400);
    if (Math.abs(allocGross - allocCredit - amount) > 0.009)
      return json({ error: "Settlement collect amount must exactly equal selected total minus credit applied" }, 400);
    if (allocCredit > 0) {
      if (!customerId) return json({ error: "Customer is required for credit adjustment" }, 400);
      const { ok: eok, data: entries } = await sb(
        `customer_account_entries?customer_id=eq.${customerId}&select=debit,credit`);
      if (!eok || !Array.isArray(entries))
        return json({ error: "Could not verify customer credit. Try again." }, 502);
      const creditAvailable = Math.max(0, -entries.reduce(
        (n: number, e: any) => n + Number(e.debit || 0) - Number(e.credit || 0), 0));
      if (allocCredit > creditAvailable + 0.009)
        return json({ error: `Credit applied ₹${allocCredit.toFixed(2)} exceeds credit available ₹${creditAvailable.toFixed(2)}` }, 400);
    }
    // Validate every selected order server-side (whole due only).
    for (const a of allocations) {
      const { data } = await sb(`orders?order_id=eq.${a.order_id}&select=order_id,customer_id,total_amount,amount_received,jar_deposit_amount,order_status,assigned_delivery_person`);
      const o = Array.isArray(data) ? data[0] : null;
      if (!o) return json({ error: `Order #${a.order_id} not found` }, 404);
      if (customerId && o.customer_id !== customerId)
        return json({ error: `Order #${a.order_id} does not belong to this customer` }, 400);
      if (["cancelled","refunded"].includes(String(o.order_status).toLowerCase()))
        return json({ error: `Order #${a.order_id} is cancelled` }, 400);
      if (context !== "settlement" && staff.role === "delivery_boy" && o.assigned_delivery_person !== staff.id)
        return json({ error: `Order #${a.order_id} is not assigned to you` }, 403);
      const due = Math.round(Math.max(0, Number(o.total_amount||0) - Number(o.amount_received||0)) * 100) / 100;
      if (partialSingle) {
        // Single-order part payment only: one allocation, same order,
        // covered gross may be below due; remaining stays receivable.
        if (allocations.length !== 1 || !orderId || a.order_id !== orderId)
          return json({ error: "Partial payment is allowed for one order only" }, 400);
        if (a.order_part < 0 || a.order_part > due + 0.009)
          return json({ error: `Order part exceeds order due ₹${due.toFixed(2)}` }, 400);
      } else if (Math.abs(a.order_part - due) > 0.009)
        return json({ error: `Order #${a.order_id} due is ₹${due.toFixed(2)}; exact settlement required` }, 400);
      if (a.deposit_part > Number(o.jar_deposit_amount || 0) + 0.009)
        return json({ error: `Deposit exceeds jar deposit on order #${a.order_id}` }, 400);
    }
  }
  // Settlement: order/deposit parts are the SELECTED totals across all
  // allocated orders (e.g. 140 + 100 = 240), never capped by the first
  // order's due. Each allocation was already validated per-order above.
  // Cash split only: credit covers order part first, then deposit part.
  let orderPart = allocations
    ? Math.round(allocations.reduce((n: number, a: any) =>
        n + Math.max(0, a.order_part - (a.credit_part || 0)), 0) * 100) / 100
    : Math.round(Number(body.order_part || 0) * 100) / 100;
  let depositPart = allocations
    ? Math.round(allocations.reduce((n: number, a: any) =>
        n + Math.max(0, a.deposit_part - Math.max(0, (a.credit_part || 0) - a.order_part)), 0) * 100) / 100
    : Math.round(Number(body.deposit_part || 0) * 100) / 100;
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
    if (context !== "settlement" && staff.role === "delivery_boy" && order.assigned_delivery_person !== staff.id)
      return json({ error: "This order is not assigned to you" }, 403);
    resolvedCustomerId = resolvedCustomerId || order.customer_id;
    const orderDue = Math.max(0, Number(order.total_amount || 0) - Number(order.amount_received || 0));
    // Single-order cap only; settlement allocations were validated per order
    // above and their total may exceed this (first) order's due.
    if (!allocations && orderPart > orderDue + 0.009)
      return json({ error: `Order part exceeds order due ₹${orderDue.toFixed(2)}` }, 400);
    if (!allocations && depositPart > Number(order.jar_deposit_amount || 0) + 0.009)
      return json({ error: "Deposit part exceeds jar deposit on this order" }, 400);
  } else if (context !== "settlement" && resolvedCustomerId && staff.role === "delivery_boy") {
    const { data } = await sb(`orders?customer_id=eq.${resolvedCustomerId}&assigned_delivery_person=eq.${staff.id}&select=order_id&limit=1`);
    if (!Array.isArray(data) || !data.length)
      return json({ error: "You can only collect from customers assigned to your deliveries" }, 403);
  }
  if (!orderId && !resolvedCustomerId) return json({ error: "Order or customer is required" }, 400);

  const closeBy = Math.floor(Date.now() / 1000) + 30 * 60;
  const baseRow = {
    context, order_id: orderId, customer_id: resolvedCustomerId,
    amount_paise: Math.round(amount * 100), order_part: orderPart,
    deposit_part: depositPart, status: "created", created_by: staff.id,
    received_by: staff.id, received_by_name: staff.name,
    expires_at: new Date(closeBy * 1000).toISOString(),
    ...(allocations ? { allocations } : {}),
  };
  let { ok, status: insStatus, data: rows } = await sb("razorpay_qr_collections", {
    method: "POST",
    body: JSON.stringify({ ...baseRow, channel: method === "upi_qr" ? "qr" : "link", payment_method: method }),
  });
  if (!ok) {
    // Migration 202612280003 not applied yet: QR still works without the new columns.
    if (allocations) {
      return json({ error: "Exact settlement needs migration 202612290002_exact_customer_settlement.sql in Supabase SQL editor." }, 503);
    }
    if (method !== "upi_qr") {
      return json({ error: "Card/netbanking/wallet needs the payment-methods SQL migration. Run supabase/migrations/202612280003_payment_methods.sql in Supabase SQL editor." }, 503);
    }
    const { received_by: _rb, received_by_name: _rbn, ...legacyRow } = baseRow as any;
    ({ ok, status: insStatus, data: rows } = await sb("razorpay_qr_collections", {
      method: "POST", body: JSON.stringify(legacyRow),
    }));
  }
  if (!ok || !rows?.[0]) {
    // Surface the real DB error (schema-cache / grant / FK) instead of guessing.
    console.error("razorpay_qr_collections insert failed", insStatus, JSON.stringify(rows));
    const detail = rows?.message || rows?.hint || JSON.stringify(rows || {});
    return json({ error: `Could not start QR collection (${insStatus}): ${detail}` }, 500);
  }
  const collection = rows[0];

  const notes = { collection_id: collection.id, order_id: orderId ? String(orderId) : "", customer_id: resolvedCustomerId ? String(resolvedCustomerId) : "", context, method, received_by: staff.id, received_by_name: staff.name };
  const description = orderId ? `Aquanic order #${orderId} payment` : "Aquanic settlement payment";
  // Payment Link checkout shows ONLY the admin-enabled methods; card type is
  // restricted to credit/debit exactly as admin toggled.
  const cardTypes = [
    ...(enabled.credit_card ? ["credit"] : []),
    ...(enabled.debit_card ? ["debit"] : []),
  ];
  const blocks: Record<string, unknown> = {};
  const sequence: string[] = [];
  if (cardTypes.length) {
    blocks.cards = { name: "Pay by card", instruments: [{ method: "card", types: cardTypes }] };
    sequence.push("block.cards");
  }
  if (enabled.netbanking) {
    blocks.netbanking = { name: "Pay by net banking", instruments: [{ method: "netbanking" }] };
    sequence.push("block.netbanking");
  }
  if (enabled.wallet) {
    blocks.wallet = { name: "Pay by wallet", instruments: [{ method: "wallet" }] };
    sequence.push("block.wallet");
  }
  const rzp = method === "upi_qr"
    ? await razorpay("payments/qr_codes", {
        method: "POST",
        body: JSON.stringify({
          type: "upi_qr", name: "Aquanic", usage: "single_use",
          fixed_amount: true, payment_amount: Math.round(amount * 100),
          description, close_by: closeBy, notes,
        }),
      })
    : await razorpay("payment_links", {
        method: "POST",
        body: JSON.stringify({
          amount: Math.round(amount * 100), currency: "INR",
          accept_partial: false, description,
          reference_id: collection.id,
          expire_by: closeBy,
          notify: { sms: false, email: false },
          reminder_enable: false,
          notes,
          options: {
            checkout: {
              name: "Aquanic",
              method: {
                card: cardTypes.length > 0,
                netbanking: !!enabled.netbanking,
                wallet: !!enabled.wallet,
                upi: false, // UPI is collected via the QR flow only
              },
              config: {
                display: {
                  blocks, sequence,
                  preferences: { show_default_blocks: false },
                },
              },
            },
          },
        }),
      });
  if (!rzp.ok || !rzp.data?.id) {
    await sb(`razorpay_qr_collections?id=eq.${collection.id}`, {
      method: "PATCH", body: JSON.stringify({ status: "failed", raw: rzp.data }),
    });
    return json({ error: rzp.data?.error?.description || "Razorpay payment creation failed. Check keys and that QR Codes / Payment Links are enabled on the Razorpay account." }, 502);
  }
  // Plain-QR content (upi://...) so Delivery can render a clean POS QR
  // itself instead of Razorpay's branded poster image. Create response may
  // omit it; fetch the QR entity once if needed.
  let imageContent = rzp.data.image_content || null;
  if (method === "upi_qr" && !imageContent) {
    const fetched = await razorpay(`payments/qr_codes/${rzp.data.id}`);
    if (fetched.ok) imageContent = fetched.data?.image_content || null;
  }
  // image_content is only returned when Razorpay's qr_image_content feature
  // is enabled on the account. Without it we only get image_url: a branded
  // portrait poster. Proxy that poster as a data URL so Delivery can decode
  // the QR inside it (no CORS) and re-render the plain square QR only.
  let posterDataUrl: string | null = null;
  if (method === "upi_qr" && !imageContent && rzp.data.image_url) {
    try {
      const img = await fetch(rzp.data.image_url, { redirect: "follow" });
      if (img.ok) {
        const buf = new Uint8Array(await img.arrayBuffer());
        if (buf.length && buf.length < 3_000_000) {
          let bin = "";
          for (let i = 0; i < buf.length; i += 0x8000) {
            bin += String.fromCharCode(...buf.subarray(i, i + 0x8000));
          }
          const type = img.headers.get("content-type") || "image/png";
          posterDataUrl = `data:${type};base64,${btoa(bin)}`;
        }
      }
    } catch { /* Delivery falls back to image_url, aspect preserved */ }
  }
  const expiryUnix = rzp.data.close_by || rzp.data.expire_by;
  await sb(`razorpay_qr_collections?id=eq.${collection.id}`, {
    method: "PATCH",
    body: JSON.stringify({
      // Recorder is keyed by razorpay_qr_id; payment links store their id
      // there too (plink_...) so webhook/polling share one idempotent path.
      razorpay_qr_id: rzp.data.id,
      ...(method !== "upi_qr" ? { razorpay_link_id: rzp.data.id } : {}),
      image_url: rzp.data.image_url || null,
      short_url: rzp.data.short_url || null,
      expires_at: expiryUnix ? new Date(expiryUnix * 1000).toISOString() : collection.expires_at,
      raw: rzp.data,
    }),
  });
  return json({
    collection_id: collection.id, qr_id: rzp.data.id, method,
    image_url: rzp.data.image_url, image_content: imageContent, poster_data_url: posterDataUrl, short_url: rzp.data.short_url,
    amount, expires_at: expiryUnix ? new Date(expiryUnix * 1000).toISOString() : collection.expires_at,
    status: "created",
  });
}


// ---- Employee static QR: one multiple-use, any-amount QR per employee ----
// Auto-created on first profile/Employees view and backfilled for existing
// staff by an admin. Notes carry employee id/name so every payment tallies
// to that employee even outside the app.
async function ensureEmployeeQr(employeeId: string) {
  const { data: profs } = await sb(`profiles?id=eq.${employeeId}&select=id,full_name,role,is_active`);
  const prof = Array.isArray(profs) ? profs[0] : null;
  if (!prof) return { error: "Employee not found", status: 404 };
  const { data: existing } = await sb(`employee_qr?employee_id=eq.${employeeId}&select=*`);
  const row = Array.isArray(existing) ? existing[0] : null;
  if (row?.razorpay_qr_id && row.status === "active") {
    return { employee_id: employeeId, employee_name: prof.full_name || row.employee_name,
      qr_id: row.razorpay_qr_id, image_url: row.image_url, image_content: row.image_content,
      short_url: row.short_url, status: row.status, created: false };
  }
  if (!RZP_KEY_ID || !RZP_KEY_SECRET) return { error: "Razorpay setup pending", status: 503 };
  const name = prof.full_name || "Employee";
  const notes = { employee_id: employeeId, employee_name: name, received_by: employeeId,
    received_by_name: name, qr_type: "employee_static" };
  const rzp = await razorpay("payments/qr_codes", { method: "POST", body: JSON.stringify({
    type: "upi_qr", name: `Aquanic - ${name}`.slice(0, 50), usage: "multiple_use",
    fixed_amount: false, description: `Aquanic payment received by ${name}`, notes }) });
  if (!rzp.ok || !rzp.data?.id)
    return { error: rzp.data?.error?.description || "Could not create employee QR", status: 502 };
  let imageContent = rzp.data.image_content || null;
  if (!imageContent) {
    const fetched = await razorpay(`payments/qr_codes/${rzp.data.id}`);
    if (fetched.ok) imageContent = fetched.data?.image_content || null;
  }
  const record = { employee_id: employeeId, employee_name: name, razorpay_qr_id: rzp.data.id,
    image_url: rzp.data.image_url || null, image_content: imageContent,
    short_url: rzp.data.short_url || null, status: rzp.data.status || "active",
    notes, raw: rzp.data, updated_at: new Date().toISOString() };
  const { ok, data } = await sb("employee_qr?on_conflict=employee_id", { method: "POST",
    headers: { Prefer: "resolution=merge-duplicates,return=representation" },
    body: JSON.stringify(record) });
  if (!ok) return { error: data?.message || "employee_qr table missing: run migration 202612290006_employee_static_qr.sql", status: 503 };
  return { employee_id: employeeId, employee_name: name, qr_id: rzp.data.id,
    image_url: record.image_url, image_content: imageContent, short_url: record.short_url,
    status: record.status, created: true };
}
async function handleEmployeeQr(req: Request, body: any) {
  const staff = await requireStaff(req);
  if (!staff) return json({ error: "Authentication required" }, 401);
  if (body.action === "employee_qr_backfill") {
    if (staff.role !== "admin") return json({ error: "Admin only" }, 403);
    const { data: profs } = await sb("profiles?is_active=eq.true&select=id,full_name&order=full_name");
    const results = [];
    for (const p of (Array.isArray(profs) ? profs : [])) {
      const r: any = await ensureEmployeeQr(p.id);
      results.push({ employee_id: p.id, employee_name: p.full_name, qr_id: r.qr_id || null,
        created: !!r.created, error: r.error || null });
    }
    return json({ ok: true, results });
  }
  const target = body.employee_id ? String(body.employee_id) : staff.id;
  if (target !== staff.id && staff.role !== "admin")
    return json({ error: "You can view only your own QR" }, 403);
  const r: any = await ensureEmployeeQr(target);
  if (r.error) return json({ error: r.error }, r.status || 500);
  return json({ ok: true, ...r });
}
// Static employee QR payment: no order/customer attached, so record it as a
// collection tallied to received_by (idempotent on Razorpay payment id).
async function recordEmployeeQrPayment(qr: any, payment: any, raw: unknown) {
  const notes = qr?.notes || {};
  let employeeId = notes.employee_id || notes.received_by || null;
  let employeeName = notes.employee_name || notes.received_by_name || null;
  const { data: rows } = await sb(`employee_qr?razorpay_qr_id=eq.${qr.id}&select=employee_id,employee_name`);
  const row = Array.isArray(rows) ? rows[0] : null;
  if (row) { employeeId = row.employee_id; employeeName = row.employee_name; }
  if (!employeeId) return false;
  const amountPaise = Number(payment.amount || 0);
  const { ok, status, data } = await sb("razorpay_qr_collections", { method: "POST", body: JSON.stringify({
    context: "employee_static", order_id: null, customer_id: null,
    amount_paise: amountPaise, order_part: amountPaise / 100, deposit_part: 0,
    status: "recorded", created_by: employeeId, received_by: employeeId,
    received_by_name: employeeName, employee_qr_id: qr.id,
    razorpay_qr_id: qr.id, razorpay_payment_id: payment.id,
    channel: "qr", payment_method: payment.method || "upi", raw }) });
  if (!ok && status !== 409) console.error("employee QR payment record failed", status, JSON.stringify(data));
  return true;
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
    return json({ status: "recorded", amount: row.amount_paise / 100, order_part: row.order_part, deposit_part: row.deposit_part, razorpay_payment_id: row.razorpay_payment_id, order_id: row.order_id, method: row.payment_method || "upi_qr" });
  }
  if (row.razorpay_qr_id && RZP_KEY_ID && RZP_KEY_SECRET) {
    // Poll Razorpay as a fallback in case the webhook is delayed/missed.
    if (String(row.razorpay_qr_id).startsWith("plink_")) {
      const rzp = await razorpay(`payment_links/${row.razorpay_qr_id}`);
      const payments = rzp.data?.payments || [];
      const paid = payments.find((p: any) => ["captured", "authorized"].includes(p.status));
      if (rzp.data?.status === "paid" && paid) {
        const recorded = await recordPayment(row.razorpay_qr_id, paid.payment_id || paid.id, paid.amount, { source: "poll", payment: paid }, paid.method || row.payment_method || "card");
        return json({ status: "recorded", method: paid.method || row.payment_method, ...recorded });
      }
    } else {
      const rzp = await razorpay(`payments/qr_codes/${row.razorpay_qr_id}/payments`);
      const payments = rzp.data?.items || [];
      const paid = payments.find((p: any) => ["captured", "authorized"].includes(p.status));
      if (paid) {
        const recorded = await recordPayment(row.razorpay_qr_id, paid.id, paid.amount, { source: "poll", payment: paid }, paid.method || "upi");
        return json({ status: "recorded", method: paid.method || "upi", ...recorded });
      }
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
      const rawEvent = { source: "webhook", event_id: req.headers.get("x-razorpay-event-id"), payment };
      const isEmployeeQr = qr.usage === "multiple_use" || qr.notes?.qr_type === "employee_static" || qr.notes?.employee_id;
      if (!(isEmployeeQr && await recordEmployeeQrPayment(qr, payment, rawEvent)))
        await recordPayment(qr.id, payment.id, payment.amount, rawEvent, payment.method || "upi");
    }
  }
  if (event.event === "payment_link.paid") {
    const link = event.payload?.payment_link?.entity;
    const payment = event.payload?.payment?.entity;
    if (link?.id && payment?.id) {
      await recordPayment(link.id, payment.id, payment.amount, { source: "webhook", event_id: req.headers.get("x-razorpay-event-id"), payment }, payment.method || "card");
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
    if (body.action === "employee_qr" || body.action === "employee_qr_backfill") return await handleEmployeeQr(req, body);
    if (body.action === "status") return await handleStatus(req, body);
    return json({ error: "Unknown action" }, 400);
  } catch (e) {
    return json({ error: (e as Error).message || "Server error" }, 500);
  }
});
