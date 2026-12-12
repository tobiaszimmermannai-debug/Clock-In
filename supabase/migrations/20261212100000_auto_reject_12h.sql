-- Überstunden und „früher gegangen“: nach 12 Stunden ohne Entscheidung automatisch abgelehnt.
-- Gilt erst für Anfragen ab Einführung (12.12.2026), ältere offene bleiben zur Entscheidung.
-- (Schichttausch, Urlaub, Schichtwünsche und Buchungs-Nachträge bleiben unberührt.)
create or replace function private.auto_reject_stale()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_n integer := 0;
  v_k integer;
begin
  update public.time_logs
     set overtime_status = 'rejected'
   where overtime_status = 'pending'
     and coalesce(received_at, recorded_at) < now() - interval '12 hours'
     and coalesce(received_at, recorded_at) >= timestamptz '2026-12-12 12:00+01';
  get diagnostics v_k = row_count;
  v_n := v_n + v_k;

  update public.time_logs
     set early_status = 'rejected', early_reviewed_at = now()
   where early_status = 'pending'
     and coalesce(received_at, recorded_at) < now() - interval '12 hours'
     and coalesce(received_at, recorded_at) >= timestamptz '2026-12-12 12:00+01';
  get diagnostics v_k = row_count;
  return v_n + v_k;
end $function$;

revoke execute on function private.auto_reject_stale() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-auto-reject', '*/10 * * * *', 'select private.auto_reject_stale()')$job$;
  end if;
end $$;
