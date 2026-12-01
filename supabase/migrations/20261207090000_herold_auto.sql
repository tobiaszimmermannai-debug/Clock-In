-- =============================================================================
-- Clock-In · Herold-Termine automatisch für die Studioleitung (mehrfach ausführbar)
-- =============================================================================
-- herold_dates: die festen Herold-Termine (Studio Krailling, Standard 10–14 Uhr).
-- Wer Studioleitung ist (aktiv, Rolle „Studioleitung“, leitet ein Studio), hat an jedem künftigen Termin eine
-- Herold-Schicht. Neue Studioleitung → Termine werden eingetragen. Keine Studioleitung mehr (Rolle geändert,
-- deaktiviert, Studio abgegeben) → ihre künftigen Herold-Termine werden entfernt. Vergangenes bleibt unverändert.
-- =============================================================================

create table if not exists public.herold_dates (
  day    date primary key,
  starts time not null default '10:00',
  ends   time not null default '14:00',
  check (ends > starts)
);
alter table public.herold_dates enable row level security;
drop policy if exists herold_dates_read on public.herold_dates;
create policy herold_dates_read on public.herold_dates for select to authenticated using (true);
drop policy if exists herold_dates_admin on public.herold_dates;
create policy herold_dates_admin on public.herold_dates for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
grant select, insert, update, delete on public.herold_dates to authenticated;

insert into public.herold_dates (day) values
  ('2027-01-13'), ('2027-02-03'), ('2027-03-03'), ('2027-04-07'), ('2027-05-05'), ('2027-06-02'),
  ('2027-07-07'), ('2027-08-04'), ('2027-09-01'), ('2027-10-06'), ('2027-11-03'), ('2027-12-01')
on conflict (day) do nothing;

-- Ist die Person Studioleitung?
create or replace function private.is_studio_lead(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.users u join public.location_managers m on m.user_id = u.id
    where u.id = p_user and u.is_active and u.role = 'manager')
$$;

-- Herold-Schichten einer Person an den Stand anpassen (nur künftige Termine)
create or replace function private.herold_sync(p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_krailling uuid := (select id from public.locations where name = 'Studio Krailling' limit 1);
begin
  if p_user is null or v_krailling is null then
    return;
  end if;
  if private.is_studio_lead(p_user) then
    insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, is_herold)
    select p_user, v_krailling, 'work',
           (h.day + h.starts) at time zone 'Europe/Berlin', (h.day + h.ends) at time zone 'Europe/Berlin', 'Herold', true
    from public.herold_dates h
    where (h.day + h.starts) at time zone 'Europe/Berlin' > now()
      and not exists (select 1 from public.shifts s where s.user_id = p_user and s.is_herold and s.shift_date = h.day);
  else
    delete from public.shifts s
    using public.herold_dates h
    where s.user_id = p_user and s.is_herold and s.shift_date = h.day and s.starts_at > now();
  end if;
end $$;

create or replace function private.herold_users_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (old.role is distinct from new.role or old.is_active is distinct from new.is_active) then
    perform private.herold_sync(new.id);
  end if;
  return null;
end $$;
drop trigger if exists herold_sync on public.users;
create trigger herold_sync after update of role, is_active on public.users
  for each row execute function private.herold_users_trg();

create or replace function private.herold_managers_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.herold_sync(case when tg_op = 'DELETE' then old.user_id else new.user_id end);
  if tg_op = 'UPDATE' and old.user_id is distinct from new.user_id then
    perform private.herold_sync(old.user_id);
  end if;
  return null;
end $$;
drop trigger if exists herold_sync on public.location_managers;
create trigger herold_sync after insert or update or delete on public.location_managers
  for each row execute function private.herold_managers_trg();

-- Neue Herold-Termine → bei allen Studioleitungen eintragen
create or replace function private.herold_dates_trg() returns trigger
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  for r in select distinct m.user_id from public.location_managers m loop
    perform private.herold_sync(r.user_id);
  end loop;
  return null;
end $$;
drop trigger if exists herold_sync on public.herold_dates;
create trigger herold_sync after insert on public.herold_dates
  for each statement execute function private.herold_dates_trg();

revoke execute on function private.is_studio_lead(uuid), private.herold_sync(uuid), private.herold_users_trg(),
  private.herold_managers_trg(), private.herold_dates_trg() from public, anon, authenticated;
