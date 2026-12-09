-- Blitzi: 142 Items (schwarze Sneaker, blonde Frisuren) + optionale Mindest-Stufe (min_stage)
alter table public.blitzi_profiles add column if not exists min_stage integer check (min_stage between 1 and 30);
alter table public.blitzi_profiles drop constraint if exists blitzi_profiles_prestige_check;
alter table public.blitzi_profiles add constraint blitzi_profiles_prestige_check check (prestige between 0 and 142);

CREATE OR REPLACE FUNCTION public.blitzi_prestige(p_user uuid, p_items text[], p_nickname text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_prof public.blitzi_profiles;
  v_nick text := nullif(btrim(coalesce(p_nickname, '')), '');
  v_days integer;
  v_uid  uuid;
  v_need integer;
begin
  select u.id into v_uid from public.users u where u.auth_user_id = p_user and u.is_active;
  if v_uid is null then
    raise exception 'Person nicht gefunden.';
  end if;
  if not (p_user = (select auth.uid())
          or (private.is_studio_pc() and private.is_checked_in(v_uid))) then
    raise exception 'Nur für den eigenen Blitzi.' using errcode = '42501';
  end if;
  if p_items is null or exists (select 1 from unnest(p_items) i where i is null or i !~ '^[a-z0-9-]{2,40}$') then
    raise exception 'Unbekanntes Item.';
  end if;
  insert into public.blitzi_profiles (user_id) values (p_user) on conflict do nothing;
  select * into v_prof from public.blitzi_profiles where user_id = p_user for update;
  if cardinality(v_prof.items) >= 142 then
    raise exception 'Alle 142 Items sind schon gesammelt.';
  end if;
  -- Beim ersten Prestige 3 Items, danach 1 (höchstens so viele, wie noch fehlen)
  v_need := least(case when v_prof.prestige = 0 then 3 else 1 end, 142 - cardinality(v_prof.items));
  if cardinality(p_items) <> v_need or (select count(distinct i) from unnest(p_items) i) <> v_need then
    raise exception 'Bitte genau % Item(s) wählen.', v_need;
  end if;
  if p_items && v_prof.items then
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
     set prestige = prestige + 1, items = items || p_items,
         nickname = coalesce(nickname, v_nick), reset_day = (now() at time zone 'Europe/Berlin')::date, updated_at = now()
   where user_id = p_user
  returning * into v_prof;
  return to_jsonb(v_prof);
end $function$;

grant execute on function public.blitzi_prestige(uuid, text[], text) to authenticated, service_role;
