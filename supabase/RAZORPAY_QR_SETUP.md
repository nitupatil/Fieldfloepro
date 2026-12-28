# Razorpay QR Receive Payment — setup (one time)

Delivery page now has **Receive via Razorpay QR** in Order Actions and in
Settlement (Balances → Receive payment). Amount defaults to total payable
(order due + jar deposit due), delivery person can change it, **Get QR**
shows a single-use fixed-amount UPI QR, and the payment is recorded
automatically (order payment + jar deposit split) when Razorpay confirms.
Until the steps below are done, Get QR shows "Razorpay setup pending".

## 1. Razorpay account
- Razorpay account with UPI QR Codes enabled. QR Codes API is an on-demand
  feature: if QR creation returns an error, ask Razorpay Support to enable
  "QR Codes" on the account.
- Dashboard → Settings → API Keys: generate Key Id + Key Secret
  (test keys first to try it, then live keys).
- Dashboard → Settings → Webhooks: add webhook
  `https://pldwrbjolcytodqedrqc.supabase.co/functions/v1/razorpay-qr?webhook=1`
  event `qr_code.credited`, set a webhook secret.

## 2. Supabase SQL
Run `supabase/migrations/202612280002_razorpay_qr_collections.sql`
in the Supabase SQL editor (creates the collections table + idempotent
recorder RPC; service-role only).

## 3. Supabase Edge Function + secrets
Deploy `supabase/functions/razorpay-qr/index.ts` as function `razorpay-qr`
with **Verify JWT OFF** (the webhook has no Supabase JWT; the function
verifies staff JWTs itself for create/status and the Razorpay HMAC
signature for the webhook).

Add Edge Function secrets (never put these in the website or chat):
- `RAZORPAY_KEY_ID`
- `RAZORPAY_KEY_SECRET`
- `RAZORPAY_WEBHOOK_SECRET` (same secret as the Razorpay webhook)

## 4. Test
1. With test keys: Delivery → order → Receive via Razorpay QR → Get QR,
   pay with a UPI test app / Razorpay test flow, watch it flip to
   "Payment received and recorded automatically".
2. Check the order amount_received, order_payments row (mode upi,
   reference = Razorpay payment id) and, if deposit was included, the
   customer deposit entry. Replaying the webhook must not double-record.
3. Swap test keys for live keys and do one small real payment.

Notes:
- QR is single-use, fixed amount, expires in 30 minutes.
- Status polling (every 3s while the QR is open) is the fallback if the
  webhook is delayed; recording is idempotent either way.
- No delivery staff cash-ledger row is created: Razorpay money goes to
  the bank, so the delivery person does not owe it as cash to admin.

## Admin payment methods (Settings > Payment methods)

Admin can turn each method ON/OFF: UPI QR, Credit Card, Debit Card,
Net Banking, Wallet, Cash/COD (manual). Saved in `app_settings` key
`payment_methods_enabled` (run migration
`202612280003_payment_methods.sql` after the QR migration).
Delivery Receive Payment shows only ON methods; the Edge Function
re-checks server-side. Card/netbanking/wallet create a Razorpay
**Payment Link** for the exact amount whose checkout shows only the
admin-enabled methods (credit/debit card type restricted as toggled).
Add webhook event `payment_link.paid` next to `qr_code.credited`.
Recording is the same idempotent path as QR (webhook + 3s polling),
with the real payment mode stored. If all online methods are OFF,
delivery staff see a clear "OFF by admin" message. Cash/COD OFF hides
the manual Cash option in delivery collection.
