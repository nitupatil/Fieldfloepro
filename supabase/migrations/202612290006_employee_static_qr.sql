-- Aquanic employee static Razorpay QR (one multiple-use QR per employee).
-- Run in Supabase SQL Editor, then redeploy razorpay-qr Edge Function.
-- Backfill happens from EmployeeSetup/profile click (action employee_qr_backfill /
-- employee_qr) because creating a Razorpay QR needs the server secret.
create table if not exists public.employee_qr (
  employee_id uuid primary key references public.profiles(id) on delete cascade,
  employee_name text not null default '',
  razorpay_qr_id text not null unique,
  image_url text,
  image_content text,
  short_url text,
  status text not null default 'active',
  notes jsonb not null default '{}'::jsonb,
  raw jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.employee_qr enable row level security;
drop policy if exists employee_qr_read_own_or_admin on public.employee_qr;
create policy employee_qr_read_own_or_admin on public.employee_qr
  for select to authenticated using (
    employee_id = auth.uid() or exists (
      select 1 from public.profiles p where p.id=auth.uid() and p.is_active
        and lower(p.role) in ('admin','administrator')));
-- Writes only via service-role Edge Function (no insert/update policy).

alter table public.razorpay_qr_collections
  add column if not exists received_by uuid references public.profiles(id),
  add column if not exists received_by_name text,
  add column if not exists employee_qr_id text;
create unique index if not exists razorpay_qr_collections_payment_uidx
  on public.razorpay_qr_collections(razorpay_payment_id)
  where razorpay_payment_id is not null;
create index if not exists razorpay_qr_collections_received_by_idx
  on public.razorpay_qr_collections(received_by, created_at desc);
-- Existing dynamic collections: creator is the collector.
update public.razorpay_qr_collections c
set received_by=c.created_by,
    received_by_name=coalesce(c.received_by_name,p.full_name)
from public.profiles p
where c.received_by is null and p.id=c.created_by;
notify pgrst, 'reload schema';
