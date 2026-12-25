-- ============================================================================
-- WHATSAPP MESSAGE LOG READ FIX (2026-12-25) -- apply AFTER 001..010
-- ============================================================================
-- Problem: WhatsApp Centre "Recent WhatsApp activity" fails with
--   "permission denied for table whatsapp_message_log"
-- That error means the `authenticated` role has no SELECT grant on the
-- table (an RLS-only block would return zero rows, not an error). The
-- Edge Functions write the log with the service role, which bypasses
-- grants/RLS, so sending worked while the activity list never loaded.
--
-- Fix: grant SELECT to authenticated, enable RLS, and allow reads only
-- for active admin/staff profiles. Writes stay service-role only
-- (no INSERT/UPDATE/DELETE grant or policy for authenticated/anon).
-- Idempotent: safe to re-run.
-- ============================================================================

grant select on table public.whatsapp_message_log to authenticated;
grant all on table public.whatsapp_message_log to service_role;

alter table public.whatsapp_message_log enable row level security;

drop policy if exists whatsapp_message_log_select_admin_staff
  on public.whatsapp_message_log;

create policy whatsapp_message_log_select_admin_staff
  on public.whatsapp_message_log
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.profiles p
      where p.id = auth.uid()
        and p.is_active = true
        and (case lower(trim(coalesce(p.role, '')))
               when 'administrator' then 'admin'
               else lower(trim(coalesce(p.role, '')))
             end) in ('admin', 'staff')
    )
  );
