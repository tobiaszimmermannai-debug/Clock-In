-- =============================================================================
-- Clock-In · Tagesaufgaben je Schicht prüfen (mehrfach ausführbar)
-- =============================================================================
-- Alle 30 Minuten ruft pg_cron die Edge Function "aufgaben" (action shift_tasks) auf:
-- * 30 Min. nach Schichtbeginn < 3 Tagesaufgaben geplant → Push „Bitte denk an die täglichen Aufgaben :)“ an die Person
-- * 3 Std. nach Schichtbeginn < 3 geplant → Telegram an Tobias + Dominik, Push an die Studioleitung
-- * nach Schichtende < 3 erledigt → Telegram an Tobias + Dominik, Push an die Studioleitung
-- note_push: Mitteilung (Glocke + Push) – nur für den Server (service_role).
-- =============================================================================

create or replace function public.note_push(p_user uuid, p_title text, p_body text, p_ref text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform private.notify_user(p_user, 'aufgaben', p_title, p_body, p_ref);
end $$;

revoke execute on function public.note_push(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.note_push(uuid, text, text, text) to service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('aufgaben-shift', '*/30 * * * *', $cmd$select private.call_aufgaben('{"action":"shift_tasks"}'::jsonb)$cmd$)$job$;
  end if;
end $$;
