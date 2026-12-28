-- Idempotency + status log for auto WhatsApp receipt/settlement PDF sends.
create table if not exists public.whatsapp_receipt_sends (
  id bigint generated always as identity primary key,
  idempotency_key text not null unique,
  customer_id bigint,
  template_name text not null,
  recipient_number text,
  status text not null default 'pending' check (status in ('pending','sent','failed')),
  detail text,
  error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.whatsapp_receipt_sends enable row level security;
drop policy if exists whatsapp_receipt_sends_auth_all on public.whatsapp_receipt_sends;
create policy whatsapp_receipt_sends_auth_all on public.whatsapp_receipt_sends
  for all to authenticated using (true) with check (true);
notify pgrst, 'reload schema';
