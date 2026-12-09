-- Blitzi: 138 Items statt 100 (20 Frisuren, „Keine Kappe“, 17 Blitzi-Farben dazu)
alter table public.blitzi_profiles drop constraint if exists blitzi_profiles_prestige_check;
alter table public.blitzi_profiles add constraint blitzi_profiles_prestige_check check (prestige between 0 and 138);

create or replace function public.blitzi_prestige(p_user uuid, p_item text, p_nickname text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_prof public.blitzi_profiles;
  v_nick text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_days integer;
  v_uid  uuid;
begin
  select u.id into v_uid from public.users u where u.auth_user_id = p_user and u.is_active;
  if v_uid is null then
    raise exception 'Person nicht gefunden.';
  end if;
  if not (p_user = (select auth.uid())
          or (private.is_studio_pc() and private.is_checked_in(v_uid))) then
    raise exception 'Nur für den eigenen Blitzi.' using errcode = '42501';
  end if;
  if p_item is null or p_item !~ '^[a-z0-9-]{2,40}$' then
    raise exception 'Unbekanntes Item.';
  end if;
  insert into public.blitzi_profiles (user_id) values (p_user) on conflict do nothing;
  select * into v_prof from public.blitzi_profiles where user_id = p_user for update;
  if v_prof.prestige >= 138 then
    raise exception 'Alle 138 Items sind schon gesammelt.';
  end if;
  if p_item = any (v_prof.items) then
    raise exception 'Dieses Item hat Blitzi schon.';
  end if;
  if v_prof.reset_day = (now() at time zone 'Europe/Berlin')::date then
    raise exception 'Heute gab es schon ein Prestige.';
  end if;
  if v_prof.prestige = 0 then
    if v_nick is null or char_length(v_nick) not between 2 and 20 or v_nick !~ '^[[:alnum:]äöüÄÖÜß .\-_]+$' then
      raise exception 'Spitzname: 2–20 Zeichen (Buchstaben, Zahlen, Leerzeichen, - . _).';
    end if;
  end if;
  select count(distinct (e.done_at at time zone 'Europe/Berlin')::date) into v_days
  from public.note_task_events e
  where e.user_id = p_user
    and (v_prof.reset_day is null or (e.done_at at time zone 'Europe/Berlin')::date > v_prof.reset_day);
  if v_days < 29 then
    raise exception 'Blitzi ist noch nicht auf Stufe 30.';
  end if;
  update public.blitzi_profiles
     set prestige = prestige + 1, items = items || p_item,
         nickname = coalesce(nickname, v_nick), reset_day = (now() at time zone 'Europe/Berlin')::date, updated_at = now()
   where user_id = p_user
  returning * into v_prof;
  return to_jsonb(v_prof);
end $$;
