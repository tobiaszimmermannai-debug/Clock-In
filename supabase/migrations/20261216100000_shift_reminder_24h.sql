-- Erinnerung per Mitteilung + Push 24 Std. vor Schichtbeginn (nur Arbeitsschichten, je Schicht einmal).
-- Schichten, die erst kurzfristig (weniger als 12 Std. vorher) eingetragen werden, bekommen keine Erinnerung mehr.
create or replace function private.shift_reminders()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare
  s   record;
  v_n integer := 0;
begin
  for s in
    select sh.id, sh.user_id, sh.starts_at, sh.ends_at, l.name as studio
    from public.shifts sh
    join public.users u on u.id = sh.user_id and u.is_active
    left join public.locations l on l.id = sh.location_id
    where sh.shift_type = 'work'
      and sh.starts_at > now() + interval '12 hours'
      and sh.starts_at <= now() + interval '24 hours'
      and not exists (select 1 from public.notifications n
                      where n.user_id = sh.user_id and n.kind = 'shift_reminder' and n.ref = sh.id::text)
  loop
    perform private.notify_user(
      s.user_id, 'shift_reminder',
      'Erinnerung: deine Schicht morgen',
      (array['Mo','Di','Mi','Do','Fr','Sa','So'])[extract(isodow from s.starts_at at time zone 'Europe/Berlin')::int] || ' '
        || to_char(s.starts_at at time zone 'Europe/Berlin', 'DD.MM., HH24:MI') || '–'
        || to_char(s.ends_at at time zone 'Europe/Berlin', 'HH24:MI') || ' Uhr'
        || coalesce(' · ' || s.studio, ''),
      s.id::text);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $function$;

revoke execute on function private.shift_reminders() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-shift-reminder', '*/10 * * * *', 'select private.shift_reminders()')$job$;
  end if;
end $$;
