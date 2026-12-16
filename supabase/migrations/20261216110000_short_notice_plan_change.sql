-- Kurzfristige Planänderungen (Schicht beginnt in weniger als 24 Std.): jede betroffene Person bekommt
-- immer eine eigene Mitteilung + Push („Kurzfristige Planänderung“), auch wenn eine ältere noch ungelesen ist.
create or replace function private.shifts_inform()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r       public.shifts;
  v_op    text;
  v_soon  boolean;
  v_title text;
  v_ref   text;
  v_was   text := '';
begin
  -- Folgeänderungen (Tausch, Aushilfsschicht beim Stempeln) und Importe melden sich nicht
  if pg_trigger_depth() > 1 or current_setting('clockin.silent', true) = 'on' then
    return null;
  end if;
  if tg_op = 'DELETE' then r := old; v_op := 'entfernt';
  elsif tg_op = 'INSERT' then r := new; v_op := 'neu';
  else
    r := new; v_op := 'geändert';
    if (new.user_id, new.starts_at, new.ends_at, new.location_id, new.shift_type)
       is not distinct from (old.user_id, old.starts_at, old.ends_at, old.location_id, old.shift_type) then
      return null;
    end if;
    if new.user_id is distinct from old.user_id and old.starts_at > now() then
      v_soon := old.starts_at <= now() + interval '24 hours';
      perform private.notify_user(old.user_id, 'plan',
        case when v_soon then 'Kurzfristige Planänderung' else 'Dienstplan geändert' end,
        private.fmt_shift(old.starts_at, old.ends_at) || ' – nicht mehr bei dir eingetragen.',
        case when v_soon then null else old.shift_date::text end);
    end if;
    if new.user_id is not distinct from old.user_id
       and (new.starts_at, new.ends_at) is distinct from (old.starts_at, old.ends_at) then
      v_was := ' (vorher ' || private.fmt_shift(old.starts_at, old.ends_at) || ')';
    end if;
  end if;
  if r.import_source is not null or r.starts_at <= now() or r.starts_at > now() + interval '60 days' then
    return null;
  end if;
  v_soon := r.starts_at <= now() + interval '24 hours'
         or (tg_op = 'UPDATE' and new.user_id is not distinct from old.user_id
             and old.starts_at > now() and old.starts_at <= now() + interval '24 hours');
  v_title := case when v_soon then 'Kurzfristige Planänderung' else 'Dienstplan geändert' end;
  v_ref   := case when v_soon then null else r.shift_date::text end;  -- kurzfristig: nie zusammenfassen
  perform private.notify_user(r.user_id, 'plan', v_title,
    case r.shift_type::text when 'work' then 'Schicht' when 'vocational_school' then 'Schule' when 'vacation' then 'Urlaub'
                            when 'sick' then 'Krank' else 'Frei' end
    || ' ' || private.fmt_shift(r.starts_at, r.ends_at) || ' – ' || v_op || v_was || '. Bitte Dienstplan ansehen.',
    v_ref);
  return null;
end $function$;
