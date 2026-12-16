-- Studioleitung auch für Azubis: wer in location_managers steht, darf als Azubi (role = 'trainee')
-- den Dienstplan seines Studios schreiben – die Azubi-Stundenberechnung bleibt dabei erhalten.
CREATE OR REPLACE FUNCTION private.is_studio_lead(p_user uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.users u join public.location_managers m on m.user_id = u.id
    where u.id = p_user and u.is_active and u.role in ('manager', 'trainee'))
$function$
;

CREATE OR REPLACE FUNCTION private.is_manager()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.users u
    where u.auth_user_id = (select auth.uid()) and u.is_active and (u.role = 'manager' or (u.role = 'trainee' and exists (select 1 from public.location_managers m where m.user_id = u.id)))
  )
$function$
;

CREATE OR REPLACE FUNCTION private.manages_location(p_location_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select private.is_admin() or exists (
    select 1
    from public.location_managers lm
    join public.users u on u.id = lm.user_id
    where u.auth_user_id = (select auth.uid())
      and u.is_active and u.role in ('manager', 'trainee')
      and lm.location_id = p_location_id
  )
$function$
;

CREATE OR REPLACE FUNCTION private.may_backdate(p_location_id uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1
    from public.location_managers lm
    join public.users u on u.id = lm.user_id
    where u.auth_user_id = (select auth.uid())
      and u.is_active and u.role in ('manager', 'trainee')
      and lm.location_id = p_location_id and lm.can_backdate
  )
$function$
;

CREATE OR REPLACE FUNCTION public.pc_plan_unlock(p_token text, p_phone_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user public.users;
  v_tok  public.pc_plan_tokens;
  v_loc  text;
begin
  select * into v_user from public.users where id = private.current_user_id() and is_active;
  if not found or (v_user.role <> 'manager' and not private.is_studio_lead(v_user.id)) then
    raise exception 'Nur eine Studioleitung kann die Schichtplanung am PC freigeben.' using errcode = '42501';
  end if;
  if coalesce(p_phone_key, '') = '' or not exists (
       select 1 from public.stamp_phones
       where user_id = v_user.id and key_hash = encode(extensions.digest(p_phone_key, 'sha256'), 'hex')) then
    raise exception 'Bitte mit deinem registrierten Stempel-Handy scannen.' using errcode = '42501';
  end if;
  select * into v_tok from public.pc_plan_tokens where token = p_token for update;
  if not found or v_tok.created_at < now() - interval '2 minutes' or v_tok.claimed_at is not null then
    raise exception 'QR-Code abgelaufen – bitte am PC neu laden.';
  end if;
  update public.pc_plan_tokens set unlocked_by = v_user.id, unlocked_at = now() where token = p_token;
  select l.name into v_loc from public.kiosk_devices k join public.locations l on l.id = k.location_id
  where k.id = v_tok.device_id;
  return jsonb_build_object('studio', v_loc);
end $function$
;

CREATE OR REPLACE FUNCTION public.pc_plan_claim(p_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tok  public.pc_plan_tokens;
  v_auth uuid;
  v_home uuid;
begin
  select t.* into v_tok from public.pc_plan_tokens t
  join public.kiosk_devices k on k.id = t.device_id and k.auth_user_id = (select auth.uid()) and k.is_active
  where t.token = p_token for update of t;
  if not found or v_tok.unlocked_by is null or v_tok.claimed_at is not null
     or v_tok.unlocked_at < now() - interval '2 minutes' then
    raise exception 'Freigabe nicht gültig – bitte erneut scannen.' using errcode = '42501';
  end if;
  update public.pc_plan_tokens set claimed_at = now() where token = p_token;
  select u.auth_user_id, u.home_location_id into v_auth, v_home
  from public.users u where u.id = v_tok.unlocked_by and u.is_active and (u.role = 'manager' or private.is_studio_lead(u.id));
  if v_auth is null then
    raise exception 'Studioleitung nicht mehr aktiv.' using errcode = '42501';
  end if;
  return jsonb_build_object('auth_user_id', v_auth, 'user_id', v_tok.unlocked_by, 'home_location_id', v_home);
end $function$
;

CREATE OR REPLACE FUNCTION public.qr_login_unlock(p_token text, p_phone_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user public.users;
  v_tok  public.qr_logins;
begin
  select * into v_user from public.users where id = private.current_user_id() and is_active;
  if not found or (v_user.role <> 'manager' and not private.is_studio_lead(v_user.id)) then
    raise exception 'Die Anmeldung per QR-Code ist für die Studioleitung.' using errcode = '42501';
  end if;
  if coalesce(p_phone_key, '') = '' or not exists (
       select 1 from public.stamp_phones
       where user_id = v_user.id and key_hash = encode(extensions.digest(p_phone_key, 'sha256'), 'hex')) then
    raise exception 'Bitte mit deinem registrierten Stempel-Handy scannen.' using errcode = '42501';
  end if;
  select * into v_tok from public.qr_logins where token = p_token for update;
  if not found or v_tok.created_at < now() - interval '2 minutes' or v_tok.claimed_at is not null then
    raise exception 'QR-Code abgelaufen – bitte am PC neu laden.';
  end if;
  update public.qr_logins set unlocked_by = v_user.id, unlocked_at = now() where token = p_token;
  return jsonb_build_object('ok', true);
end $function$
;

CREATE OR REPLACE FUNCTION public.qr_login_claim(p_token text, p_secret text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_tok  public.qr_logins;
  v_auth uuid;
begin
  select * into v_tok from public.qr_logins
  where token = p_token and secret_hash = encode(extensions.digest(coalesce(p_secret, ''), 'sha256'), 'hex')
  for update;
  if not found or v_tok.unlocked_by is null or v_tok.claimed_at is not null
     or v_tok.unlocked_at < now() - interval '2 minutes' then
    raise exception 'Freigabe nicht gültig – bitte erneut scannen.' using errcode = '42501';
  end if;
  update public.qr_logins set claimed_at = now() where token = p_token;
  select u.auth_user_id into v_auth from public.users u
  where u.id = v_tok.unlocked_by and u.is_active and (u.role = 'manager' or private.is_studio_lead(u.id));
  if v_auth is null then
    raise exception 'Studioleitung nicht mehr aktiv.' using errcode = '42501';
  end if;
  return v_auth;
end $function$
;

CREATE OR REPLACE FUNCTION public.vacation_request_create(p_from date, p_to date, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_me    public.users;
  v_today date := (now() at time zone 'Europe/Berlin')::date;
  v_days  integer;
  v_left  numeric;
  v_id    uuid;
  v_lead  boolean;
  v_text  text;
  m       record;
begin
  select * into v_me from public.users where id = private.current_user_id() and is_active;
  if v_me.id is null then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  if p_from is null or p_to is null or p_to < p_from then
    raise exception 'Urlaub: Bitte „von“ und „bis“ richtig angeben.';
  end if;
  if p_from < v_today then
    raise exception 'Urlaub: Der Zeitraum muss in der Zukunft liegen.';
  end if;
  if p_to - p_from > 62 then
    raise exception 'Urlaub: Höchstens 9 Wochen auf einmal.';
  end if;
  if extract(year from p_from) <> extract(year from p_to) then
    raise exception 'Urlaub über den Jahreswechsel: Bitte je Jahr einen eigenen Antrag stellen.';
  end if;
  -- nur Tage zählen, an denen noch kein Urlaub eingetragen ist
  select count(*) into v_days from private.vacation_days(p_from, p_to) d
  where not exists (select 1 from public.shifts s where s.user_id = v_me.id and s.shift_type = 'vacation' and s.shift_date = d);
  if v_days = 0 then
    raise exception 'Urlaub: In diesem Zeitraum ist kein freier Urlaubstag (Wochenende oder schon eingetragen).';
  end if;
  if exists (select 1 from public.vacation_requests q
             where q.user_id = v_me.id and q.status in ('pending_lead', 'pending_final')
               and q.from_day <= p_to and q.to_day >= p_from) then
    raise exception 'Urlaub: Für diesen Zeitraum läuft schon ein Antrag.';
  end if;
  v_left := private.vacation_left(v_me.id, extract(year from p_from)::integer);
  if v_days > v_left then
    raise exception 'Urlaub: % Tage beantragt, aber nur noch % übrig.', v_days, trim(to_char(greatest(v_left, 0), 'FM990.0'), '.0');
  end if;

  -- Studioleitung zuerst – außer man ist selbst Leitung/Admin oder das Heimatstudio hat keine (andere) Leitung
  v_lead := v_me.role not in ('manager', 'admin') and not private.is_studio_lead(v_me.id) and exists (
    select 1 from public.location_managers lm join public.users u on u.id = lm.user_id and u.is_active
    where lm.location_id = v_me.home_location_id and lm.user_id <> v_me.id);

  insert into public.vacation_requests (user_id, from_day, to_day, days, note, status)
  values (v_me.id, p_from, p_to, v_days, nullif(trim(coalesce(p_note, '')), ''), case when v_lead then 'pending_lead' else 'pending_final' end)
  returning id into v_id;

  v_text := v_me.first_name || ' ' || v_me.last_name || ': ' || to_char(p_from, 'DD.MM.') || '–' || to_char(p_to, 'DD.MM.YYYY')
            || ' (' || v_days || case when v_days = 1 then ' Tag)' else ' Tage)' end;
  if v_lead then
    for m in select lm.user_id from public.location_managers lm where lm.location_id = v_me.home_location_id and lm.user_id <> v_me.id loop
      perform private.notify_user(m.user_id, 'vacation', 'Urlaubsantrag wartet auf dich', v_text || ' – bitte zustimmen oder ablehnen (Mitteilungen oder Verwaltung → Freigaben).');
    end loop;
  else
    perform private.call_telegram(jsonb_build_object('type', 'vacation_request', 'id', v_id));
  end if;
  return v_id;
end $function$
;

create or replace function public.i_am_lead()
returns boolean
language sql
stable security definer
set search_path to ''
as $$ select coalesce(private.is_studio_lead(private.current_user_id()), false) $$;
revoke execute on function public.i_am_lead() from public, anon;
grant execute on function public.i_am_lead() to authenticated;
