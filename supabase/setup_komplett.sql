-- =============================================================================
-- Clock-In · KOMPLETT-SETUP für den Supabase SQL Editor (Ersteinrichtung)
-- Enthält alle Dateien aus supabase/migrations in richtiger Reihenfolge.
-- Kann nach einem fehlgeschlagenen Versuch einfach erneut ausgeführt werden.
-- Bricht automatisch ab, sobald echte Stempeldaten existieren (kein Datenverlust).
-- =============================================================================

do $$
declare
  v_has_data boolean := false;
begin
  if to_regclass('public.time_logs') is not null then
    execute 'select exists (select 1 from public.time_logs)' into v_has_data;
  end if;
  if v_has_data then
    raise exception 'Abbruch: Es gibt bereits Stempeldaten – dieses Skript ist nur für die Ersteinrichtung.';
  end if;
end $$;

-- Reste eines vorherigen Versuchs entfernen (nur Clock-In-Objekte)
drop table if exists
  public.note_notify_log, public.note_task_events, public.note_doc_updates, public.note_docs, public.note_versions, public.note_favorites, public.note_pages, public.vacation_allowances, public.help_requests, public.no_show_alerts, public.kiosk_qr, public.kiosk_networks, public.stamp_phones, public.staffing_alerts, public.rule_settings, public.biometric_consents, public.telegram_links, public.audit_log, public.swap_requests, public.time_logs, public.shifts,
  public.face_embeddings, public.kiosk_devices, public.location_managers, public.employment_details,
  public.users, public.locations
  cascade;
drop function if exists public.kiosk_roster();
drop function if exists public.am_i_admin();
drop function if exists public.absence_candidates(date);
drop function if exists public.work_day_summary(uuid, date, date);
drop function if exists public.weekly_report(date, date);
drop function if exists public.is_first_checkin(uuid);
drop function if exists public.kiosk_ping(uuid, timestamptz);
drop function if exists public.stamp_check(text, text);
drop function if exists public.stamp(text, public.time_event_type, text);
drop function if exists public.delete_tablet(uuid);
drop function if exists public.vacation_overview(integer);
drop function if exists public.report_sick(uuid, timestamptz);
drop function if exists public.fill_help_request(uuid, uuid);
drop schema if exists private cascade;
drop type if exists
  public.approval_status, public.swap_status, public.time_log_source,
  public.time_event_type, public.shift_type, public.user_role
  cascade;



-- >>> 20261005120000_initial_schema.sql

-- =============================================================================
-- Clock-In · Schritt 1: Datenbankschema (Supabase / PostgreSQL 15+)
-- Zeiterfassung & Dienstplan für 4 Studios
-- =============================================================================
-- Rollenmodell
--   admin    : Geschäftsführung/Verwaltung (eigener Login) – Vollzugriff, Nachträge, Freigaben
--   manager  : Studioleitung, verwaltet die Studios aus location_managers
--   employee : Mitarbeiter, Read-Only-Portal + Schichttausch-Anträge
--   trainee  : Azubi, wie employee + Berufsschul-Gutschrift
--   Kiosk    : Tablet mit eigenem Auth-Account (kiosk_devices), KEIN users-Eintrag
--
-- Buchungsregeln (time_logs)
--   * Kiosk live       : nur Echtzeit (±5 Min.)                    → sofort gültig
--   * Kiosk offline    : Nachsync vom selben Tag                   → sofort gültig
--                        Nachsync von Vortagen (max. 7 Tage)       → wartet auf Admin-OK
--   * Nachtrag Admin   : bis 7 Tage rückwirkend                    → sofort gültig
--   * Nachtrag Leitung : nur mit Recht can_backdate, bis 7 Tage   → wartet auf Admin-OK
--   * Es zählen nur Buchungen mit approval_status = 'approved'
--
-- Konventionen
--   * Zeitpunkte als timestamptz (UTC), Darstellung Europe/Berlin
--   * Dauern als integer-Minuten (keine Rundungsfehler)
--   * RLS-Hilfsfunktionen liegen im nicht per API erreichbaren Schema "private"
--   * Mitarbeiter werden deaktiviert (is_active = false), nie gelöscht
--     (Aufbewahrungspflicht für Arbeitszeitnachweise)
-- =============================================================================


-- -----------------------------------------------------------------------------
-- 0. Extensions & Schemas
-- -----------------------------------------------------------------------------
create extension if not exists btree_gist with schema extensions;  -- Overlap-Constraint für Schichten

create schema if not exists private;
revoke all on schema private from public;
grant usage on schema private to authenticated, service_role;


-- -----------------------------------------------------------------------------
-- 1. Enums
-- -----------------------------------------------------------------------------
create type public.user_role       as enum ('admin', 'manager', 'employee', 'trainee');
create type public.shift_type      as enum ('work', 'vocational_school', 'vacation', 'sick');
create type public.time_event_type as enum ('clock_in', 'break_start', 'break_end', 'clock_out');
create type public.time_log_source as enum ('kiosk', 'offline_sync', 'auto_checkout', 'manual');
create type public.swap_status     as enum ('pending', 'approved', 'rejected', 'cancelled');
create type public.approval_status as enum ('approved', 'pending', 'rejected');


-- -----------------------------------------------------------------------------
-- 2. Tabellen
-- -----------------------------------------------------------------------------

-- Studios
create table public.locations (
  id         uuid primary key default gen_random_uuid(),
  code       text not null unique check (code ~ '^[A-Z]{2,10}$'),
  name       text not null,
  address    text,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Mitarbeiter-Stammdaten: für alle Mitarbeiter sichtbar (Namen im Dienstplan).
-- Sensible Vertragsdaten liegen getrennt in employment_details.
create table public.users (
  id               uuid primary key default gen_random_uuid(),
  auth_user_id     uuid unique references auth.users (id) on delete set null,
  first_name       text not null,
  last_name        text not null,
  role             public.user_role not null default 'employee',
  home_location_id uuid references public.locations (id) on delete set null,
  is_active        boolean not null default true,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index users_home_location_idx on public.users (home_location_id);

-- Vertragsdaten (nur eigene Zeile / Studioleitung / Admin)
create table public.employment_details (
  user_id                   uuid primary key references public.users (id) on delete cascade,
  weekly_target_minutes     integer  not null default 2400 check (weekly_target_minutes between 0 and 3600),
  work_days_per_week        smallint not null default 5    check (work_days_per_week between 1 and 6),
  -- Azubi: Gutschrift pro Berufsschultag (480 = 8 h Pauschale), null = keine
  school_day_credit_minutes integer check (school_day_credit_minutes between 0 and 720),
  employment_start          date,
  employment_end            date,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  constraint employment_period check (employment_end is null or employment_start is null or employment_end >= employment_start)
);

-- Studioleitung ↔ Studio (n:m, z. B. Leitung für zwei Studios)
create table public.location_managers (
  user_id      uuid not null references public.users (id) on delete cascade,
  location_id  uuid not null references public.locations (id) on delete cascade,
  can_backdate boolean not null default false,  -- darf Nachträge erfassen (immer mit Admin-OK)
  created_at   timestamptz not null default now(),
  primary key (user_id, location_id)
);
create index location_managers_location_idx on public.location_managers (location_id);

-- Kiosk-Tablets: je Tablet ein eigener Supabase-Auth-Account
create table public.kiosk_devices (
  id           uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null unique references auth.users (id) on delete cascade,
  name         text not null,
  location_id  uuid references public.locations (id) on delete set null,  -- null = Standort am Tablet wählbar
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

-- Biometrie (Art. 9 DSGVO): nur 128-d Embeddings, keine Fotos.
-- Kiosk liest ausschließlich über RPC kiosk_roster(); Widerruf = Zeile löschen.
create table public.face_embeddings (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.users (id) on delete cascade,
  descriptor       real[] not null check (
                     array_ndims(descriptor) = 1
                     and array_length(descriptor, 1) = 128
                     and array_position(descriptor, null) is null
                   ),
  model            text not null default 'face-api.js/faceRecognitionNet',
  consent_given_at timestamptz not null,  -- schriftliche Einwilligung liegt vor
  created_by       uuid references public.users (id) on delete set null,
  created_at       timestamptz not null default now()
);
create index face_embeddings_user_idx on public.face_embeddings (user_id);

-- Dienstplan (inkl. Abwesenheiten / Berufsschule)
create table public.shifts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.users (id) on delete restrict,
  location_id uuid references public.locations (id) on delete restrict,
  shift_type  public.shift_type not null default 'work',
  starts_at   timestamptz not null,
  ends_at     timestamptz not null,
  shift_date  date generated always as ((starts_at at time zone 'Europe/Berlin')::date) stored,
  note        text,
  created_by  uuid references public.users (id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint shifts_time_range        check (ends_at > starts_at and ends_at - starts_at <= interval '24 hours'),
  constraint shifts_location_required check (shift_type <> 'work' or location_id is not null),
  -- keine überlappenden Einträge pro Mitarbeiter; deferrable für atomaren Schichttausch
  constraint shifts_no_overlap exclude using gist (
    user_id extensions.gist_uuid_ops with =,
    tstzrange(starts_at, ends_at) with &&
  ) deferrable initially immediate
);
create index shifts_location_start_idx on public.shifts (location_id, starts_at);
create index shifts_date_idx           on public.shifts (shift_date);

-- Stempelbuchungen (append-only; Korrekturen & Freigaben nur Admin, auditiert)
create table public.time_logs (
  id              uuid primary key default gen_random_uuid(),
  -- vom Tablet erzeugt (IndexedDB) → idempotenter Offline-Sync via ON CONFLICT DO NOTHING
  client_event_id uuid not null default gen_random_uuid() unique,
  user_id         uuid not null references public.users (id) on delete restrict,
  location_id     uuid not null references public.locations (id) on delete restrict,
  event_type      public.time_event_type not null,
  recorded_at     timestamptz not null,  -- reale Stempelzeit (Gerätezeit, auch offline)
  effective_at    timestamptz,           -- gekappte, abrechnungsrelevante Zeit (Regel-Engine, Schritt 3)
  shift_id        uuid references public.shifts (id) on delete set null,
  source          public.time_log_source not null default 'kiosk',
  kiosk_device_id uuid references public.kiosk_devices (id) on delete restrict,
  match_distance  real check (match_distance >= 0),  -- Face-Match-Distanz zur Qualitätskontrolle
  note            text,
  approval_status public.approval_status not null default 'approved',  -- serverseitig gesetzt (Trigger)
  reviewed_by     uuid references public.users (id) on delete set null,
  reviewed_at     timestamptz,
  review_note     text,
  created_by      uuid references public.users (id) on delete set null,
  received_at     timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint time_logs_kiosk_device check (source not in ('kiosk', 'offline_sync') or kiosk_device_id is not null),
  constraint time_logs_manual_note  check (source <> 'manual' or note is not null)
);
create index time_logs_user_time_idx     on public.time_logs (user_id, recorded_at desc);
create index time_logs_location_time_idx on public.time_logs (location_id, recorded_at desc);
create index time_logs_shift_idx         on public.time_logs (shift_id);
create index time_logs_pending_idx       on public.time_logs (received_at) where approval_status = 'pending';

-- Schichttausch: target_shift_id null = reine Übernahme, sonst Tausch
create table public.swap_requests (
  id                 uuid primary key default gen_random_uuid(),
  requester_id       uuid not null references public.users (id) on delete restrict,
  requester_shift_id uuid not null references public.shifts (id) on delete cascade,
  target_user_id     uuid not null references public.users (id) on delete restrict,
  target_shift_id    uuid references public.shifts (id) on delete cascade,
  status             public.swap_status not null default 'pending',
  reason             text,
  decided_by         uuid references public.users (id) on delete set null,
  decided_at         timestamptz,
  decision_note      text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint swap_distinct_users  check (requester_id <> target_user_id),
  constraint swap_distinct_shifts check (target_shift_id is distinct from requester_shift_id),
  constraint swap_decision        check ((status in ('approved', 'rejected')) = (decided_at is not null))
);
create unique index swap_requests_one_pending_idx on public.swap_requests (requester_shift_id) where status = 'pending';
create index swap_requests_requester_idx on public.swap_requests (requester_id);
create index swap_requests_target_idx    on public.swap_requests (target_user_id);
create index swap_requests_tshift_idx    on public.swap_requests (target_shift_id);

-- Revisionssicheres Änderungsprotokoll (nur per Trigger beschreibbar)
create table public.audit_log (
  id         bigint generated always as identity primary key,
  table_name text not null,
  record_id  text not null,
  action     text not null check (action in ('INSERT', 'UPDATE', 'DELETE')),
  old_data   jsonb,
  new_data   jsonb,
  changed_by uuid,  -- auth.uid(); null = System / Service-Role
  changed_at timestamptz not null default now()
);
create index audit_log_record_idx on public.audit_log (table_name, record_id);


-- -----------------------------------------------------------------------------
-- 3. RLS-Hilfsfunktionen (security definer → keine RLS-Rekursion)
-- -----------------------------------------------------------------------------
create function private.current_user_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select u.id from public.users u
  where u.auth_user_id = (select auth.uid()) and u.is_active
$$;

create function private.is_staff() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.current_user_id() is not null
$$;

create function private.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.users u
    where u.auth_user_id = (select auth.uid()) and u.is_active and u.role = 'admin'
  )
$$;

create function private.current_kiosk_id() returns uuid
language sql stable security definer set search_path = '' as $$
  select k.id from public.kiosk_devices k
  where k.auth_user_id = (select auth.uid()) and k.is_active
$$;

-- Admin oder Studioleitung des Standorts
create function private.manages_location(p_location_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin() or exists (
    select 1
    from public.location_managers lm
    join public.users u on u.id = lm.user_id
    where u.auth_user_id = (select auth.uid())
      and u.is_active and u.role = 'manager'
      and lm.location_id = p_location_id
  )
$$;

-- Admin oder Studioleitung des Heimatstudios des Mitarbeiters
create function private.manages_user(p_user_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin() or exists (
    select 1 from public.users t
    where t.id = p_user_id and private.manages_location(t.home_location_id)
  )
$$;

-- Darf Schicht planen? Standort-Schicht → Standortleitung, Abwesenheit → Leitung des Heimatstudios
create function private.can_plan_shift(p_location_id uuid, p_user_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when p_location_id is null then private.manages_user(p_user_id)
              else private.manages_location(p_location_id) end
$$;

create function private.manages_shift(p_shift_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.shifts s
    where s.id = p_shift_id and private.can_plan_shift(s.location_id, s.user_id)
  )
$$;

-- Studioleitung mit Nachtrags-Recht für diesen Standort (Admins dürfen immer)
create function private.may_backdate(p_location_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1
    from public.location_managers lm
    join public.users u on u.id = lm.user_id
    where u.auth_user_id = (select auth.uid())
      and u.is_active and u.role = 'manager'
      and lm.location_id = p_location_id and lm.can_backdate
  )
$$;

-- Kiosk darf für aktiven Mitarbeiter an aktivem (bzw. seinem fest zugewiesenen) Standort buchen
create function private.kiosk_may_book(p_device_id uuid, p_location_id uuid, p_user_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
           select 1 from public.kiosk_devices k
           where k.id = p_device_id and k.auth_user_id = (select auth.uid()) and k.is_active
             and (k.location_id is null or k.location_id = p_location_id))
     and exists (select 1 from public.locations l where l.id = p_location_id and l.is_active)
     and exists (select 1 from public.users u where u.id = p_user_id and u.is_active)
$$;

-- -----------------------------------------------------------------------------
-- 4. Trigger
-- -----------------------------------------------------------------------------
create function private.set_updated_at() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

-- created_by immer serverseitig setzen (nicht fälschbar)
create function private.set_created_by() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.created_by := private.current_user_id();
  return new;
end $$;

-- Buchungen: Freigabestatus immer serverseitig bestimmen (Client-Werte werden ignoriert)
create function private.time_logs_approval() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_me    uuid := private.current_user_id();
  v_today date := (now() at time zone 'Europe/Berlin')::date;
begin
  -- System / Service-Role (Auto-Checkout, Freigabe per Telegram-Bot): Werte wie übergeben
  if auth.uid() is null then
    if tg_op = 'UPDATE' and new.approval_status is distinct from old.approval_status then
      new.reviewed_at := now();
    end if;
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.created_by  := v_me;
    new.reviewed_by := null;
    new.reviewed_at := null;
    new.review_note := null;
    if new.source = 'manual' and private.is_admin() then
      new.approval_status := 'approved';            -- Nachtrag Admin: sofort gültig
      new.reviewed_by := v_me;
      new.reviewed_at := now();
    elsif new.source = 'manual'
       or (new.recorded_at at time zone 'Europe/Berlin')::date < v_today then
      new.approval_status := 'pending';             -- Nachtrag Leitung / Offline-Sync vom Vortag
    else
      new.approval_status := 'approved';            -- Kiosk, selber Tag
    end if;
    return new;
  end if;

  -- UPDATE (per RLS nur Admin): Freigabe/Ablehnung protokollieren
  if new.approval_status is distinct from old.approval_status then
    new.reviewed_by := v_me;
    new.reviewed_at := now();
  end if;
  return new;
end $$;

create function private.audit_changes() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_row jsonb := case when tg_op = 'DELETE' then to_jsonb(old) else to_jsonb(new) end;
begin
  insert into public.audit_log (table_name, record_id, action, old_data, new_data, changed_by)
  values (
    tg_table_name,
    coalesce(v_row ->> 'id', v_row ->> 'user_id'),
    tg_op,
    case when tg_op <> 'INSERT' then to_jsonb(old) end,
    case when tg_op <> 'DELETE' then to_jsonb(new) end,
    auth.uid()
  );
  return null;
end $$;

-- Schichttausch: Validierung & erlaubte Statusübergänge
create function private.swap_requests_validate() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_me  uuid := private.current_user_id();
  v_req public.shifts;
  v_tgt public.shifts;
begin
  -- interne Folge-Updates (Auto-Storno aus swap_requests_apply) nicht erneut prüfen
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  select * into v_req from public.shifts where id = new.requester_shift_id;
  if new.target_shift_id is not null then
    select * into v_tgt from public.shifts where id = new.target_shift_id;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'pending';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;

    if v_req.user_id is distinct from new.requester_id then
      raise exception 'Schichttausch: Die angegebene Schicht gehört nicht dem Antragsteller.';
    end if;
    if v_req.shift_type <> 'work' or v_req.starts_at <= now() then
      raise exception 'Schichttausch: Nur zukünftige Arbeitsschichten können getauscht werden.';
    end if;
    if not exists (select 1 from public.users where id = new.target_user_id and is_active) then
      raise exception 'Schichttausch: Ziel-Mitarbeiter ist nicht aktiv.';
    end if;
    if new.target_shift_id is not null and (
         v_tgt.user_id is distinct from new.target_user_id
         or v_tgt.shift_type <> 'work' or v_tgt.starts_at <= now()) then
      raise exception 'Schichttausch: Ungültige Gegenschicht.';
    end if;
    return new;
  end if;

  -- UPDATE
  if (new.requester_id, new.requester_shift_id, new.target_user_id, new.target_shift_id, new.created_at)
     is distinct from
     (old.requester_id, old.requester_shift_id, old.target_user_id, old.target_shift_id, old.created_at) then
    raise exception 'Schichttausch: Antragsdaten sind unveränderlich.';
  end if;
  if old.status <> 'pending' then
    raise exception 'Schichttausch: Antrag ist bereits abgeschlossen (%).', old.status;
  end if;

  case new.status
    when 'pending' then
      new.decided_by := null; new.decided_at := null;

    when 'cancelled' then
      if v_me is distinct from old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Nur der Antragsteller kann stornieren.';
      end if;

    else  -- approved / rejected
      if not (private.manages_shift(new.requester_shift_id)
              and (new.target_shift_id is null or private.manages_shift(new.target_shift_id))) then
        raise exception 'Schichttausch: Freigabe nur durch Studioleitung oder Admin.';
      end if;
      if v_me = old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Eigene Anträge können nicht selbst freigegeben werden.';
      end if;
      if new.status = 'approved' and (
           v_req.user_id <> old.requester_id or v_req.starts_at <= now()
           or (new.target_shift_id is not null
               and (v_tgt.user_id <> old.target_user_id or v_tgt.starts_at <= now()))) then
        raise exception 'Schichttausch: Schichten haben sich zwischenzeitlich geändert.';
      end if;
      new.decided_by := v_me;
      new.decided_at := now();
  end case;

  return new;
end $$;

-- Schichttausch: bei Freigabe Schichten atomar umschreiben, konkurrierende Anträge stornieren
create function private.swap_requests_apply() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'approved' and old.status = 'pending' then
    set constraints public.shifts_no_overlap deferred;

    update public.shifts set user_id = new.target_user_id where id = new.requester_shift_id;
    if new.target_shift_id is not null then
      update public.shifts set user_id = new.requester_id where id = new.target_shift_id;
    end if;

    update public.swap_requests
       set status = 'cancelled',
           decision_note = 'Automatisch storniert: Schicht wurde anderweitig getauscht.'
     where status = 'pending' and id <> new.id
       and (requester_shift_id in (new.requester_shift_id, new.target_shift_id)
            or target_shift_id in (new.requester_shift_id, new.target_shift_id));
  end if;
  return null;
end $$;

-- updated_at
create trigger set_updated_at before update on public.locations          for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.users              for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.employment_details for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.kiosk_devices      for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.shifts             for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.time_logs          for each row execute function private.set_updated_at();
create trigger set_updated_at before update on public.swap_requests      for each row execute function private.set_updated_at();

-- created_by
create trigger set_created_by before insert on public.shifts          for each row execute function private.set_created_by();
create trigger set_created_by before insert on public.face_embeddings for each row execute function private.set_created_by();

-- Freigabe-Workflow für Buchungen (setzt auch created_by)
create trigger approval before insert or update on public.time_logs for each row execute function private.time_logs_approval();

-- Audit (Biometrie bewusst NICHT, damit Widerruf die Daten wirklich entfernt)
create trigger audit after insert or update or delete on public.shifts             for each row execute function private.audit_changes();
create trigger audit after update or delete           on public.time_logs          for each row execute function private.audit_changes();
create trigger audit after insert or update or delete on public.employment_details for each row execute function private.audit_changes();
create trigger audit after update or delete           on public.users              for each row execute function private.audit_changes();
create trigger audit after update                     on public.swap_requests      for each row execute function private.audit_changes();
create trigger audit after insert or update or delete on public.location_managers  for each row execute function private.audit_changes();

-- Schichttausch-Workflow
create trigger validate before insert or update on public.swap_requests for each row execute function private.swap_requests_validate();
create trigger apply    after update             on public.swap_requests for each row execute function private.swap_requests_apply();


-- -----------------------------------------------------------------------------
-- 5. Row Level Security
-- -----------------------------------------------------------------------------
alter table public.locations          enable row level security;
alter table public.users              enable row level security;
alter table public.employment_details enable row level security;
alter table public.location_managers  enable row level security;
alter table public.kiosk_devices      enable row level security;
alter table public.face_embeddings    enable row level security;
alter table public.shifts             enable row level security;
alter table public.time_logs          enable row level security;
alter table public.swap_requests      enable row level security;
alter table public.audit_log          enable row level security;

-- locations: lesen Personal + Kiosk, schreiben Admin
create policy locations_select on public.locations for select to authenticated
  using ((select private.is_staff()) or (select private.current_kiosk_id()) is not null);
create policy locations_insert on public.locations for insert to authenticated
  with check ((select private.is_admin()));
create policy locations_update on public.locations for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy locations_delete on public.locations for delete to authenticated
  using ((select private.is_admin()));

-- users: Namen für alle (Dienstplan/Kiosk), Pflege nur Admin
create policy users_select on public.users for select to authenticated
  using ((select private.is_staff()) or (select private.current_kiosk_id()) is not null);
create policy users_insert on public.users for insert to authenticated
  with check ((select private.is_admin()));
create policy users_update on public.users for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy users_delete on public.users for delete to authenticated
  using ((select private.is_admin()));

-- employment_details: eigene Zeile, Studioleitung (Heimatstudio), Admin
create policy employment_select on public.employment_details for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
create policy employment_insert on public.employment_details for insert to authenticated
  with check ((select private.is_admin()));
create policy employment_update on public.employment_details for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy employment_delete on public.employment_details for delete to authenticated
  using ((select private.is_admin()));

-- location_managers: lesen Personal, schreiben Admin
create policy location_managers_select on public.location_managers for select to authenticated
  using ((select private.is_staff()));
create policy location_managers_insert on public.location_managers for insert to authenticated
  with check ((select private.is_admin()));
create policy location_managers_update on public.location_managers for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy location_managers_delete on public.location_managers for delete to authenticated
  using ((select private.is_admin()));

-- kiosk_devices: Admin + das Tablet selbst
create policy kiosk_devices_select on public.kiosk_devices for select to authenticated
  using (auth_user_id = (select auth.uid()) or (select private.is_admin()));
create policy kiosk_devices_insert on public.kiosk_devices for insert to authenticated
  with check ((select private.is_admin()));
create policy kiosk_devices_update on public.kiosk_devices for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy kiosk_devices_delete on public.kiosk_devices for delete to authenticated
  using ((select private.is_admin()));

-- face_embeddings: Auskunft/Widerruf durch Betroffene, Erfassung durch Leitung/Admin
create policy face_select on public.face_embeddings for select to authenticated
  using (user_id = (select private.current_user_id()) or (select private.is_admin()));
create policy face_insert on public.face_embeddings for insert to authenticated
  with check (private.manages_user(user_id));
create policy face_delete on public.face_embeddings for delete to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));

-- shifts: Dienstplan aller 4 Studios für alle Mitarbeiter; Kiosk nur ±1 Tag
create policy shifts_select on public.shifts for select to authenticated
  using (
    (select private.is_staff())
    or ((select private.current_kiosk_id()) is not null
        and starts_at between now() - interval '1 day' and now() + interval '1 day')
  );
create policy shifts_insert on public.shifts for insert to authenticated
  with check (private.can_plan_shift(location_id, user_id));
create policy shifts_update on public.shifts for update to authenticated
  using (private.can_plan_shift(location_id, user_id))
  with check (private.can_plan_shift(location_id, user_id));
create policy shifts_delete on public.shifts for delete to authenticated
  using (private.can_plan_shift(location_id, user_id));

-- time_logs: Mitarbeiter nur eigene (read-only), Leitung ihr Studio.
-- Kiosk: alle der letzten 36 h (Stempelstatus inkl. Nachtschicht) + eigene 8 Tage
-- (nötig, weil ON CONFLICT DO NOTHING beim Offline-Sync die Lese-Policy prüft)
create policy time_logs_select on public.time_logs for select to authenticated
  using (
    user_id = (select private.current_user_id())
    or private.manages_location(location_id)
    or ((select private.current_kiosk_id()) is not null and (
          recorded_at > now() - interval '36 hours'
          or (kiosk_device_id = (select private.current_kiosk_id()) and recorded_at > now() - interval '8 days')))
  );
-- Kiosk: live nur Echtzeit (±5 Min.), Offline-Nachsync max. 7 Tage (Vortage → Admin-OK per Trigger)
create policy time_logs_insert_kiosk on public.time_logs for insert to authenticated
  with check (
    source in ('kiosk', 'offline_sync')
    and private.kiosk_may_book(kiosk_device_id, location_id, user_id)
    and recorded_at <= now() + interval '5 minutes'
    and recorded_at >= now() - case when source = 'kiosk' then interval '5 minutes' else interval '7 days' end
  );
-- Nachtrag (note = Pflicht): Admin sofort gültig, Studioleitung nur mit can_backdate → Admin-OK
create policy time_logs_insert_manual on public.time_logs for insert to authenticated
  with check (
    source = 'manual' and kiosk_device_id is null
    and ((select private.is_admin()) or private.may_backdate(location_id))
    and recorded_at between now() - interval '7 days' and now() + interval '5 minutes'
  );
-- Korrekturen & Freigaben nur Admin (auditiert)
create policy time_logs_update on public.time_logs for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy time_logs_delete on public.time_logs for delete to authenticated
  using ((select private.is_admin()));

-- swap_requests: Beteiligte + zuständige Leitung; Statuslogik im Trigger
create policy swap_select on public.swap_requests for select to authenticated
  using (
    requester_id = (select private.current_user_id())
    or target_user_id = (select private.current_user_id())
    or private.manages_shift(requester_shift_id)
    or (target_shift_id is not null and private.manages_shift(target_shift_id))
  );
create policy swap_insert on public.swap_requests for insert to authenticated
  with check (requester_id = (select private.current_user_id()));
create policy swap_update on public.swap_requests for update to authenticated
  using (
    requester_id = (select private.current_user_id())
    or private.manages_shift(requester_shift_id)
    or (target_shift_id is not null and private.manages_shift(target_shift_id))
  );
create policy swap_delete on public.swap_requests for delete to authenticated
  using ((select private.is_admin()));

-- audit_log: nur Admin lesend
create policy audit_select on public.audit_log for select to authenticated
  using ((select private.is_admin()));


-- -----------------------------------------------------------------------------
-- 6. RPC für den Kiosk
-- -----------------------------------------------------------------------------
-- Liefert aktive Mitarbeiter inkl. Embeddings für den clientseitigen Abgleich.
-- Nur für Kiosk-Accounts (und Admin zum Testen).
create function public.kiosk_roster()
returns table (user_id uuid, first_name text, last_name text, descriptors jsonb)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, jsonb_agg(f.descriptor order by f.created_at)
  from public.users u
  join public.face_embeddings f on f.user_id = u.id
  where u.is_active
    and (private.current_kiosk_id() is not null or private.is_admin())
  group by u.id
$$;


-- -----------------------------------------------------------------------------
-- 7. Rechte (Defense in Depth)
-- -----------------------------------------------------------------------------
revoke all on all tables in schema public from anon;
revoke truncate on all tables in schema public from authenticated;  -- TRUNCATE umgeht RLS
revoke insert, update, delete on public.audit_log from authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

revoke execute on function public.kiosk_roster() from public, anon;
grant execute on function public.kiosk_roster() to authenticated;


-- -----------------------------------------------------------------------------
-- 8. Realtime (Dienstplan, Buchungen, Tauschanträge; RLS gilt auch hier)
-- -----------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.shifts, public.time_logs, public.swap_requests;
  end if;
end $$;


-- -----------------------------------------------------------------------------
-- 9. Stammdaten
-- -----------------------------------------------------------------------------
insert into public.locations (code, name) values
  ('KRAILLING', 'Studio Krailling'),
  ('GERMERING', 'Studio Germering'),
  ('STARNBERG', 'Studio Starnberg'),
  ('MOOSACH',   'Studio Moosach')
on conflict (code) do nothing;

-- Ersten Admin anlegen (nach Registrierung in Supabase Auth, im SQL-Editor):
--   insert into public.users (auth_user_id, first_name, last_name, role)
--   values ('<auth.users.id>', '<Vorname>', '<Nachname>', 'admin');
--
-- Kiosk-Tablet registrieren (eigener Auth-User je Tablet):
--   insert into public.kiosk_devices (auth_user_id, name, location_id)
--   values ('<auth.users.id>', 'Tablet Krailling', (select id from public.locations where code = 'KRAILLING'));


-- >>> 20261005130000_admin_mfa.sql

-- =============================================================================
-- Clock-In · 2FA für Admins
-- Admin-Rechte gelten nur in Sitzungen mit zweitem Faktor (Supabase MFA/TOTP,
-- JWT-Claim aal = 'aal2'). Ohne 2FA hat ein Admin-Konto nur Mitarbeiter-Rechte.
-- Wirkt automatisch auf alle Policies/Trigger, die private.is_admin() nutzen.
-- SQL-Editor / Service-Role sind nicht betroffen (umgehen RLS).
-- =============================================================================
create or replace function private.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select auth.jwt()) ->> 'aal', '') = 'aal2'
     and exists (
       select 1 from public.users u
       where u.auth_user_id = (select auth.uid()) and u.is_active and u.role = 'admin'
     )
$$;


-- >>> 20261005140000_telegram.sql

-- =============================================================================
-- Clock-In · Schritt 1b: Telegram-Benachrichtigungen
-- =============================================================================
-- Ablauf
--   time_logs INSERT → Trigger → pg_net → Edge Function "telegram" → Telegram
--   Button ✅/❌ in Telegram → Edge Function "telegram" → Freigabe in time_logs
--
-- Einmalige Einrichtung: docs/einrichtung.md (Vault-Secrets
-- edge_functions_url + notify_secret). Ohne diese Secrets bleibt der Trigger stumm.
-- =============================================================================

create extension if not exists pg_net;

-- Telegram-Chat ↔ Person (privater Chat: chat_id = Telegram-User-ID)
create table public.telegram_links (
  user_id         uuid primary key references public.users (id) on delete cascade,
  chat_id         bigint not null unique,
  notify_bookings boolean not null default true,  -- jede Stempelung melden; Freigabe-Anfragen kommen immer
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);

create trigger set_updated_at before update on public.telegram_links
  for each row execute function private.set_updated_at();
create trigger audit after insert or update or delete on public.telegram_links
  for each row execute function private.audit_changes();

alter table public.telegram_links enable row level security;

-- Verknüpfen nur Admin (mit 2FA); abmelden darf jeder selbst
create policy telegram_links_select on public.telegram_links for select to authenticated
  using (user_id = (select private.current_user_id()) or (select private.is_admin()));
create policy telegram_links_insert on public.telegram_links for insert to authenticated
  with check ((select private.is_admin()));
create policy telegram_links_update on public.telegram_links for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
create policy telegram_links_delete on public.telegram_links for delete to authenticated
  using (user_id = (select private.current_user_id()) or (select private.is_admin()));

revoke all on public.telegram_links from anon;
revoke truncate on public.telegram_links from authenticated;

-- Neue Buchung → Edge Function (asynchron über pg_net, blockiert das Stempeln nie)
create function private.notify_time_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_secret text;
begin
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'edge_functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret';
  if v_url is null or v_secret is null then
    return null;  -- Telegram noch nicht eingerichtet
  end if;

  perform net.http_post(
    url     := v_url || '/telegram',
    body    := jsonb_build_object('type', 'time_log', 'id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
  return null;
exception when others then
  raise warning 'Telegram-Benachrichtigung fehlgeschlagen: %', sqlerrm;
  return null;  -- Stempeln darf nie an Telegram scheitern
end $$;

create trigger notify_telegram after insert on public.time_logs
  for each row execute function private.notify_time_log();


-- >>> 20261006090000_consent_kiosk_accounts.sql

-- =============================================================================
-- Clock-In · Digitale Einwilligung (Biometrie) & Tablet-Konten mit Benutzernamen
-- =============================================================================
-- * Gesichtsdaten dürfen nur mit gültiger, unterschriebener Einwilligung gespeichert werden
-- * Widerruf oder Deaktivierung des Mitarbeiters löscht die Gesichtsdaten sofort
-- * Einwilligungen bleiben als Nachweis erhalten (nur widerrufbar, nicht änderbar)
-- =============================================================================

-- Einwilligung nach Art. 9 Abs. 2 lit. a DSGVO i. V. m. § 26 Abs. 2 BDSG
create table public.biometric_consents (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.users (id) on delete cascade,
  version       text not null,                                      -- Version des Einwilligungstexts
  consent_text  text not null check (length(consent_text) between 200 and 20000),  -- exakt angezeigter Text
  signed_name   text not null check (length(trim(signed_name)) >= 3),
  signature_svg text not null check (signature_svg like '<svg%' and length(signature_svg) <= 200000),
  given_at      timestamptz not null default now(),
  recorded_by   uuid references public.users (id) on delete set null,  -- anwesende Leitung/Admin
  revoked_at    timestamptz,
  revoked_by    uuid references public.users (id) on delete set null
);
create unique index biometric_consents_active_idx on public.biometric_consents (user_id) where revoked_at is null;

alter table public.face_embeddings
  add column consent_id uuid references public.biometric_consents (id) on delete cascade;

-- Tablet-Konten: Anmeldung per Benutzername (intern <name>@kiosk.clockin.invalid)
alter table public.kiosk_devices
  add column username text unique check (username ~ '^[a-z0-9][a-z0-9_-]{2,30}$');


-- -----------------------------------------------------------------------------
-- Trigger
-- -----------------------------------------------------------------------------

-- Neue Einwilligung: Zeitpunkt & aufnehmende Person serverseitig setzen
create function private.consent_before_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  new.given_at    := now();
  new.recorded_by := private.current_user_id();
  new.revoked_at  := null;
  new.revoked_by  := null;
  return new;
end $$;

-- Einwilligung ist unveränderlich; einzig erlaubte Änderung: Widerruf
create function private.consent_before_update() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if old.revoked_at is not null then
    raise exception 'Diese Einwilligung wurde bereits widerrufen.';
  end if;
  if (new.user_id, new.version, new.consent_text, new.signed_name, new.signature_svg, new.given_at, new.recorded_by)
     is distinct from
     (old.user_id, old.version, old.consent_text, old.signed_name, old.signature_svg, old.given_at, old.recorded_by) then
    raise exception 'Eine Einwilligung kann nicht geändert, nur widerrufen werden.';
  end if;
  if new.revoked_at is null then
    raise exception 'Eine Einwilligung kann nicht geändert, nur widerrufen werden.';
  end if;
  new.revoked_at := now();
  new.revoked_by := private.current_user_id();
  return new;
end $$;

-- Widerruf → Gesichtsdaten sofort löschen
create function private.consent_after_revoke() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.face_embeddings where user_id = new.user_id;
  return null;
end $$;

-- Gesichtsdaten nur mit gültiger Einwilligung; Verknüpfung serverseitig setzen
create function private.face_require_consent() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_consent public.biometric_consents;
begin
  select * into v_consent from public.biometric_consents
  where user_id = new.user_id and revoked_at is null;
  if v_consent.id is null then
    raise exception 'Keine gültige Einwilligung für biometrische Daten vorhanden.';
  end if;
  new.consent_id       := v_consent.id;
  new.consent_given_at := v_consent.given_at;
  return new;
end $$;

-- Mitarbeiter deaktiviert (Austritt) → Einwilligung beenden, Gesichtsdaten löschen
create function private.user_deactivated() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  update public.biometric_consents set revoked_at = now()
  where user_id = new.id and revoked_at is null;
  delete from public.face_embeddings where user_id = new.id;
  return null;
end $$;

create trigger before_insert before insert on public.biometric_consents
  for each row execute function private.consent_before_insert();
create trigger before_update before update on public.biometric_consents
  for each row execute function private.consent_before_update();
create trigger after_revoke after update of revoked_at on public.biometric_consents
  for each row when (old.revoked_at is null and new.revoked_at is not null)
  execute function private.consent_after_revoke();
create trigger require_consent before insert on public.face_embeddings
  for each row execute function private.face_require_consent();
create trigger deactivated after update of is_active on public.users
  for each row when (old.is_active and not new.is_active)
  execute function private.user_deactivated();


-- -----------------------------------------------------------------------------
-- RLS
-- -----------------------------------------------------------------------------
alter table public.biometric_consents enable row level security;

-- Betroffene sehen ihre eigene, Leitung/Admin die ihrer Mitarbeiter
create policy consents_select on public.biometric_consents for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
-- Unterschrift wird im Beisein der Leitung/Admin auf deren Gerät erfasst
create policy consents_insert on public.biometric_consents for insert to authenticated
  with check (private.manages_user(user_id));
-- Widerruf: Betroffene selbst oder Leitung/Admin (Inhalt sichert der Trigger)
create policy consents_update on public.biometric_consents for update to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id))
  with check (user_id = (select private.current_user_id()) or private.manages_user(user_id));

revoke all on public.biometric_consents from anon;
revoke truncate on public.biometric_consents from authenticated;


-- -----------------------------------------------------------------------------
-- RPC: Admin-Prüfung für Edge Functions (inkl. 2FA, siehe private.is_admin)
-- -----------------------------------------------------------------------------
create function public.am_i_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin()
$$;
revoke execute on function public.am_i_admin() from public, anon;
grant execute on function public.am_i_admin() to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261006120000_rules_engine.sql

-- =============================================================================
-- Clock-In · Schritt 3: Regel-Engine
-- =============================================================================
-- Regeln (Werte in rule_settings, durch Admins änderbar)
--   * Zu früh eingestempelt   → Arbeitszeit zählt ab Schichtbeginn
--   * Bis 5 Min. zu spät      → gilt als pünktlich (zählt ab Schichtbeginn)
--   * Mehr als 5 Min. zu spät → echte Zeit zählt, Verspätung wird ausgewiesen
--   * Nach Schichtende (> 5 Min.) → Überstunden nur nach Freigabe (Tobias/Dominik, Telegram)
--   * Kein Ausstempeln        → Auto-Checkout zur geplanten Endzeit (abends)
--   * Pausen nach § 4 ArbZG   → jede Pause zählt mind. 15 Min.; > 6 Std. Arbeit: 30 Min.,
--                               > 9 Std.: 45 Min.; Fehlendes wird abgezogen
--   * Einstempeln ohne Schicht → Aushilfsschicht wird automatisch im Dienstplan eingetragen
--   * Ohne Schicht & ohne Stempelung → 18 Uhr Telegram-Frage: Krank / IST / Urlaub (je 6,5 Std.) / Frei
-- =============================================================================

-- -----------------------------------------------------------------------------
-- Einstellungen (eine Zeile)
-- -----------------------------------------------------------------------------
create table public.rule_settings (
  id                         boolean primary key default true check (id),
  late_tolerance_minutes     integer not null default 5   check (late_tolerance_minutes between 0 and 60),
  overtime_threshold_minutes integer not null default 5   check (overtime_threshold_minutes between 0 and 120),
  min_break_minutes          integer not null default 15  check (min_break_minutes between 0 and 60),
  absence_credit_minutes     integer not null default 390 check (absence_credit_minutes between 0 and 720),  -- Krank/IST/Urlaub
  help_shift_minutes         integer not null default 390 check (help_shift_minutes between 60 and 720),     -- Länge Aushilfsschicht
  absence_check_hour         integer not null default 18  check (absence_check_hour between 0 and 23),
  auto_checkout_hour         integer not null default 23  check (auto_checkout_hour between 0 and 23),
  updated_at                 timestamptz not null default now()
);
insert into public.rule_settings default values;

create trigger set_updated_at before update on public.rule_settings
  for each row execute function private.set_updated_at();
create trigger audit after update on public.rule_settings
  for each row execute function private.audit_changes();

alter table public.rule_settings enable row level security;
create policy rule_settings_select on public.rule_settings for select to authenticated
  using ((select private.is_staff()) or (select private.current_kiosk_id()) is not null);
create policy rule_settings_update on public.rule_settings for update to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
revoke all on public.rule_settings from anon;
revoke truncate on public.rule_settings from authenticated;

-- -----------------------------------------------------------------------------
-- Anpassungen bestehender Tabellen
-- -----------------------------------------------------------------------------
-- Gutschrift gilt einheitlich über rule_settings; berechnet wird live (work_day_summary)
alter table public.employment_details drop column school_day_credit_minutes;
alter table public.time_logs drop column effective_at;

-- Überstunden-Freigabe am Ausstempeln
alter table public.time_logs
  add column overtime_status      text check (overtime_status in ('pending', 'approved', 'rejected')),
  add column overtime_reviewed_by uuid references public.users (id) on delete set null,
  add column overtime_reviewed_at timestamptz;
create index time_logs_overtime_pending_idx on public.time_logs (received_at) where overtime_status = 'pending';

-- -----------------------------------------------------------------------------
-- Hilfsfunktionen
-- -----------------------------------------------------------------------------
-- Pflichtpause (§ 4 ArbZG) für eine Anwesenheit in Minuten. Abzug höchstens so weit,
-- dass nicht unter 6 bzw. 9 Std. gekürzt wird (z. B. 6:10 Std. ohne Pause → 6:00 Std.).
create function private.required_break(p_presence integer) returns integer
language sql immutable set search_path = '' as $$
  select case
    when p_presence <= 360 then 0
    when p_presence <= 390 then p_presence - 360
    when p_presence <= 570 then 30
    when p_presence <= 585 then p_presence - 540
    else 45
  end
$$;

-- Beginn eines Kalendertags in Berlin als Zeitpunkt
create function private.berlin_day_start(p_day date) returns timestamptz
language sql immutable set search_path = '' as $$
  select p_day::timestamp at time zone 'Europe/Berlin'
$$;

-- Aufruf der Edge Function "telegram" (asynchron, darf nie Fehler werfen)
create function private.call_telegram(p_body jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_secret text;
begin
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'edge_functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret';
  if v_url is null or v_secret is null then
    return;
  end if;
  perform net.http_post(
    url     := v_url || '/telegram',
    body    := p_body,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
exception when others then
  raise warning 'Telegram-Aufruf fehlgeschlagen: %', sqlerrm;
end $$;

-- -----------------------------------------------------------------------------
-- Buchung → Schicht zuordnen, Aushilfsschicht anlegen, Überstunden markieren
-- -----------------------------------------------------------------------------
create function private.time_logs_assign_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    public.shifts;
  v_clock_in public.time_logs;
begin
  select * into v_settings from public.rule_settings;

  if new.event_type = 'clock_in' then
    -- passende Arbeitsschicht: Beginn bis 3 Std. später als jetzt, noch nicht vorbei
    select * into v_shift from public.shifts
    where user_id = new.user_id and shift_type = 'work'
      and new.recorded_at >= starts_at - interval '3 hours' and new.recorded_at < ends_at
    order by abs(extract(epoch from starts_at - new.recorded_at))
    limit 1;

    -- keine Schicht → Aushilfsschicht im Dienstplan eintragen (nur für gültige Buchungen)
    if v_shift.id is null and new.approval_status = 'approved' then
      begin
        insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
        values (new.user_id, new.location_id, 'work', new.recorded_at,
                new.recorded_at + make_interval(mins => v_settings.help_shift_minutes),
                'Aushilfsschicht (automatisch eingetragen)')
        returning * into v_shift;
      exception when exclusion_violation then
        v_shift := null;  -- überschneidet sich mit anderer Schicht → ohne Schicht buchen
      end;
    end if;
    new.shift_id := coalesce(new.shift_id, v_shift.id);
    return new;
  end if;

  -- Pause/Gehen gehören zur Schicht des letzten Einstempelns
  if new.shift_id is null then
    select * into v_clock_in from public.time_logs
    where user_id = new.user_id and event_type = 'clock_in' and approval_status <> 'rejected'
      and recorded_at <= new.recorded_at and recorded_at > new.recorded_at - interval '16 hours'
    order by recorded_at desc
    limit 1;
    new.shift_id := v_clock_in.shift_id;
  end if;

  -- Gehen deutlich nach Schichtende → Überstunden brauchen Freigabe
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source <> 'auto_checkout' then
    select * into v_shift from public.shifts where id = new.shift_id;
    if new.recorded_at > v_shift.ends_at + make_interval(mins => v_settings.overtime_threshold_minutes) then
      new.overtime_status := case when new.source = 'manual' and private.is_admin() then 'approved' else 'pending' end;
    else
      new.overtime_status := null;
    end if;
  end if;
  return new;
end $$;

-- Überstunden-Entscheidung protokollieren
create function private.time_logs_overtime_review() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.overtime_status is distinct from old.overtime_status then
    new.overtime_reviewed_by := coalesce(private.current_user_id(), new.overtime_reviewed_by);
    new.overtime_reviewed_at := now();
  end if;
  return new;
end $$;

create trigger assign_shift before insert on public.time_logs
  for each row execute function private.time_logs_assign_shift();
create trigger overtime_review before update on public.time_logs
  for each row execute function private.time_logs_overtime_review();

-- -----------------------------------------------------------------------------
-- Tagesauswertung (Soll/Ist-Basis für Handy-Portal und Wochenbericht)
-- -----------------------------------------------------------------------------
create function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / IST / Urlaub
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    select s.shift_type into absence
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts
    limit 1;
    credit_minutes := case when absence is null then 0 else v_settings.absence_credit_minutes end;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          if v_prev_end is not null and v_start > v_prev_end then
            v_gaps := v_gaps + floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);
    return next;
  end loop;
end $$;

-- -----------------------------------------------------------------------------
-- Abendliche Jobs
-- -----------------------------------------------------------------------------
-- Offene Einsätze nach Schichtende automatisch zur geplanten Endzeit ausstempeln
create function private.auto_checkout() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_open  record;
  v_count integer := 0;
begin
  for v_open in
    select distinct on (t.user_id) t.user_id, t.event_type, t.recorded_at, t.location_id, t.shift_id, s.ends_at
    from public.time_logs t
    left join public.shifts s on s.id = t.shift_id
    where t.approval_status = 'approved' and t.recorded_at > now() - interval '20 hours'
    order by t.user_id, t.recorded_at desc
  loop
    continue when v_open.event_type = 'clock_out' or v_open.ends_at is null or v_open.ends_at > now();
    insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, shift_id, note)
    values (v_open.user_id, v_open.location_id, 'clock_out', greatest(v_open.ends_at, v_open.recorded_at),
            'auto_checkout', v_open.shift_id, 'Automatisch zur geplanten Endzeit ausgestempelt');
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Wer hatte heute weder Schicht noch Abwesenheit noch Stempelung – obwohl die Woche
-- noch nicht voll verplant ist? (Regelmäßige freie Tage lösen so keine Frage aus.)
create function public.absence_candidates(p_day date)
returns table (user_id uuid, first_name text, last_name text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  where u.is_active and u.role <> 'admin'
    and (e.employment_start is null or e.employment_start <= p_day)
    and (e.employment_end is null or e.employment_end >= p_day)
    and not exists (
      select 1 from public.shifts s
      where s.user_id = u.id and s.starts_at >= private.berlin_day_start(p_day) and s.starts_at < private.berlin_day_start(p_day + 1))
    and not exists (
      select 1 from public.time_logs t
      where t.user_id = u.id and t.approval_status <> 'rejected'
        and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1))
    and (
      select count(distinct s.shift_date) from public.shifts s
      where s.user_id = u.id
        and s.shift_date between date_trunc('week', p_day)::date and date_trunc('week', p_day)::date + 6
    ) < coalesce(e.work_days_per_week, 5)
  order by u.last_name, u.first_name
$$;

-- Antwort aus Telegram: Abwesenheit als Eintrag im Dienstplan (08:00 + Gutschrift)
create function public.record_absence(p_user uuid, p_day date, p_type public.shift_type, p_decided_by uuid)
returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  v_minutes integer;
  v_name    text;
begin
  if p_type = 'work' then
    raise exception 'Nur Krank, IST oder Urlaub.';
  end if;
  if exists (
    select 1 from public.shifts
    where user_id = p_user and starts_at >= private.berlin_day_start(p_day) and starts_at < private.berlin_day_start(p_day + 1)
  ) then
    return false;  -- bereits erfasst (z. B. vom anderen Admin)
  end if;
  select absence_credit_minutes into v_minutes from public.rule_settings;
  select first_name into v_name from public.users where id = p_decided_by;
  insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by)
  values (p_user, null, p_type, private.berlin_day_start(p_day) + interval '8 hours',
          private.berlin_day_start(p_day) + interval '8 hours' + make_interval(mins => v_minutes),
          'Per Telegram eingetragen' || coalesce(' von ' || v_name, ''), p_decided_by);
  return true;
end $$;

-- Stündlich aufgerufen; handelt zur eingestellten Berliner Uhrzeit (sommer-/winterzeitfest)
create function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_hour     integer := extract(hour from now() at time zone 'Europe/Berlin');
begin
  select * into v_settings from public.rule_settings;
  if v_hour = v_settings.auto_checkout_hour then
    perform private.auto_checkout();
  end if;
  if v_hour = v_settings.absence_check_hour then
    perform private.call_telegram(jsonb_build_object(
      'type', 'absence_check', 'date', (now() at time zone 'Europe/Berlin')::date));
  end if;
end $$;

-- Nur für System (Telegram-Function mit Service-Role) bzw. Angemeldete
revoke execute on function public.absence_candidates(date) from public, anon, authenticated;
revoke execute on function public.record_absence(uuid, date, public.shift_type, uuid) from public, anon, authenticated;
grant execute on function public.absence_candidates(date) to service_role;
grant execute on function public.record_absence(uuid, date, public.shift_type, uuid) to service_role;
revoke execute on function public.work_day_summary(uuid, date, date) from public, anon;
grant execute on function public.work_day_summary(uuid, date, date) to authenticated, service_role;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- Zeitplan (pg_cron): stündlich zur vollen Stunde
do $$
begin
  create extension if not exists pg_cron;
exception when others then
  raise notice 'pg_cron bitte unter Database → Extensions aktivieren: %', sqlerrm;
end $$;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-hourly', '0 * * * *', 'select private.hourly_jobs()')$job$;
  end if;
end $$;


-- >>> 20261006150000_portal_swaps_report.sql

-- =============================================================================
-- Clock-In · Schritt 4/5: Mitarbeiter-Zugänge, Schichttausch per Telegram, Wochenbericht
-- =============================================================================

-- Mitarbeiter melden sich im Handy-Portal mit Benutzername an (intern <name>@team.clockin.invalid)
alter table public.users
  add column username text unique check (username ~ '^[a-z0-9][a-z0-9._-]{2,30}$');

-- Zeitpunkt des Wochenberichts (ISO-Wochentag: 1 = Mo … 5 = Fr)
alter table public.rule_settings
  add column weekly_report_dow  integer not null default 5  check (weekly_report_dow between 1 and 7),
  add column weekly_report_hour integer not null default 19 check (weekly_report_hour between 0 and 23);


-- -----------------------------------------------------------------------------
-- Schichttausch: primär im eigenen Studio. Studioübergreifend braucht die Freigabe
-- BEIDER Studioleitungen (Admin oder Telegram-Button eines Admins = beide).
-- -----------------------------------------------------------------------------
alter table public.swap_requests
  add column is_cross_studio   boolean not null default false,
  add column other_location_id uuid references public.locations (id) on delete set null,
  add column approved_own_by   uuid references public.users (id) on delete set null,  -- Leitung Studio der abgegebenen Schicht
  add column approved_other_by uuid references public.users (id) on delete set null;  -- Leitung des anderen Studios

-- Leitung des anderen Studios sieht und entscheidet den Antrag mit
drop policy swap_select on public.swap_requests;
drop policy swap_update on public.swap_requests;
create policy swap_select on public.swap_requests for select to authenticated
  using (
    requester_id = (select private.current_user_id())
    or target_user_id = (select private.current_user_id())
    or private.manages_shift(requester_shift_id)
    or (target_shift_id is not null and private.manages_shift(target_shift_id))
    or (other_location_id is not null and private.manages_location(other_location_id))
  );
create policy swap_update on public.swap_requests for update to authenticated
  using (
    requester_id = (select private.current_user_id())
    or private.manages_shift(requester_shift_id)
    or (target_shift_id is not null and private.manages_shift(target_shift_id))
    or (other_location_id is not null and private.manages_location(other_location_id))
  );
create or replace function private.swap_requests_validate() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_me     uuid := private.current_user_id();
  v_system boolean := auth.uid() is null;  -- Service-Role (Telegram-Button eines Admins)
  v_full   boolean;                         -- Admin/System: gibt für beide Studios frei
  v_own    boolean;
  v_other  boolean;
  v_req    public.shifts;
  v_tgt    public.shifts;
begin
  -- interne Folge-Updates (Auto-Storno aus swap_requests_apply) nicht erneut prüfen
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  select * into v_req from public.shifts where id = new.requester_shift_id;
  if new.target_shift_id is not null then
    select * into v_tgt from public.shifts where id = new.target_shift_id;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'pending';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
    new.approved_own_by := null; new.approved_other_by := null;
    -- anderes Studio = Studio der Gegenschicht bzw. Heimatstudio der übernehmenden Person
    new.other_location_id := coalesce(
      v_tgt.location_id,
      (select home_location_id from public.users where id = new.target_user_id));
    new.is_cross_studio := new.other_location_id is not null
                           and new.other_location_id is distinct from v_req.location_id;
    if not new.is_cross_studio then
      new.other_location_id := null;
    end if;

    if v_req.user_id is distinct from new.requester_id then
      raise exception 'Schichttausch: Die angegebene Schicht gehört nicht dem Antragsteller.';
    end if;
    if v_req.shift_type <> 'work' or v_req.starts_at <= now() then
      raise exception 'Schichttausch: Nur zukünftige Arbeitsschichten können getauscht werden.';
    end if;
    if not exists (select 1 from public.users where id = new.target_user_id and is_active) then
      raise exception 'Schichttausch: Ziel-Mitarbeiter ist nicht aktiv.';
    end if;
    if new.target_shift_id is not null and (
         v_tgt.user_id is distinct from new.target_user_id
         or v_tgt.shift_type <> 'work' or v_tgt.starts_at <= now()) then
      raise exception 'Schichttausch: Ungültige Gegenschicht.';
    end if;
    return new;
  end if;

  -- UPDATE
  if (new.requester_id, new.requester_shift_id, new.target_user_id, new.target_shift_id, new.created_at,
      new.is_cross_studio, new.other_location_id)
     is distinct from
     (old.requester_id, old.requester_shift_id, old.target_user_id, old.target_shift_id, old.created_at,
      old.is_cross_studio, old.other_location_id) then
    raise exception 'Schichttausch: Antragsdaten sind unveränderlich.';
  end if;
  if old.status <> 'pending' then
    raise exception 'Schichttausch: Antrag ist bereits abgeschlossen (%).', old.status;
  end if;

  case new.status
    when 'pending' then
      new.decided_by := null; new.decided_at := null;
      new.approved_own_by := old.approved_own_by; new.approved_other_by := old.approved_other_by;

    when 'cancelled' then
      if not v_system and v_me is distinct from old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Nur der Antragsteller kann stornieren.';
      end if;

    else  -- approved / rejected
      v_full := v_system or private.is_admin();
      v_own := v_full or private.manages_location(v_req.location_id);
      v_other := v_full or (old.is_cross_studio and private.manages_location(old.other_location_id));
      if not (v_own or v_other) then
        raise exception 'Schichttausch: Freigabe nur durch die beteiligte Studioleitung oder Admin.';
      end if;
      if not v_system and v_me = old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Eigene Anträge können nicht selbst freigegeben werden.';
      end if;

      -- Freigabe pro Studio vermerken; studioübergreifend erst komplett, wenn beide zugestimmt haben
      if new.status = 'approved' then
        new.approved_own_by   := coalesce(old.approved_own_by, case when v_own then coalesce(v_me, new.decided_by) end);
        new.approved_other_by := coalesce(old.approved_other_by, case when v_other then coalesce(v_me, new.decided_by) end);
        if old.is_cross_studio and (new.approved_own_by is null or new.approved_other_by is null) then
          new.status := 'pending';
          new.decided_by := null;
          new.decided_at := null;
          return new;
        end if;
      end if;

      if new.status = 'approved' and (
           v_req.user_id <> old.requester_id or v_req.starts_at <= now()
           or (new.target_shift_id is not null
               and (v_tgt.user_id <> old.target_user_id or v_tgt.starts_at <= now()))) then
        raise exception 'Schichttausch: Schichten haben sich zwischenzeitlich geändert.';
      end if;
      new.decided_by := coalesce(v_me, new.decided_by);
      new.decided_at := now();
  end case;

  return new;
end $$;

-- Neuer Tauschantrag → Telegram an die Admins (mit Freigabe-Buttons)
create function private.notify_swap_request() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  perform private.call_telegram(jsonb_build_object('type', 'swap_request', 'id', new.id));
  return null;
end $$;

create trigger notify_telegram after insert on public.swap_requests
  for each row execute function private.notify_swap_request();


-- -----------------------------------------------------------------------------
-- Wochenbericht (Freitag): Stunden, Verspätungen, Überstunden je Mitarbeiter
-- -----------------------------------------------------------------------------
create function public.weekly_report(p_from date, p_to date)
returns table (
  user_id                   uuid,
  first_name                text,
  last_name                 text,
  role                      public.user_role,
  target_minutes            integer,
  worked_minutes            integer,
  credit_minutes            integer,
  late_count                integer,
  late_minutes              integer,
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_days                 integer
)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, u.role,
         coalesce(e.weekly_target_minutes, 0),
         coalesce(sum(s.worked_minutes), 0)::integer,
         coalesce(sum(s.credit_minutes), 0)::integer,
         (count(*) filter (where s.late_minutes > 0))::integer,
         coalesce(sum(s.late_minutes), 0)::integer,
         coalesce(sum(s.overtime_pending_minutes), 0)::integer,
         coalesce(sum(s.overtime_approved_minutes), 0)::integer,
         (count(*) filter (where s.open_session))::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  cross join lateral public.work_day_summary(u.id, p_from, p_to) s
  where u.is_active and u.role <> 'admin'
  group by u.id, u.first_name, u.last_name, u.role, e.weekly_target_minutes
  order by u.last_name, u.first_name
$$;
revoke execute on function public.weekly_report(date, date) from public, anon, authenticated;
grant execute on function public.weekly_report(date, date) to service_role;

-- Stündlicher Job: Auto-Checkout, 18-Uhr-Abfrage, Wochenbericht
create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_hour     integer := extract(hour from v_local);
begin
  select * into v_settings from public.rule_settings;
  if v_hour = v_settings.auto_checkout_hour then
    perform private.auto_checkout();
  end if;
  if v_hour = v_settings.absence_check_hour then
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_local::date));
  end if;
  if extract(isodow from v_local) = v_settings.weekly_report_dow and v_hour = v_settings.weekly_report_hour then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_local)::date, 'to', v_local::date));
  end if;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261006180000_studio_staffing.sql

-- =============================================================================
-- Clock-In · Studio besetzt? Morgendliche Telegram-Meldungen
-- =============================================================================
-- * Erstes Einstempeln des Tages je Studio → "🟢 Studio Krailling ist besetzt"
-- * 10 Min. nach der ersten geplanten Schicht noch niemand da → "🔴 noch nicht besetzt"
-- * Je Admin abschaltbar (Bot-Befehl /kurz bzw. /alle steuert Einzelmeldungen)
-- =============================================================================

alter table public.telegram_links
  add column notify_studio_status boolean not null default true;

-- Bereits gesendete Warnungen (höchstens eine je Studio und Tag)
create table public.staffing_alerts (
  location_id uuid not null references public.locations (id) on delete cascade,
  day         date not null,
  sent_at     timestamptz not null default now(),
  primary key (location_id, day)
);
alter table public.staffing_alerts enable row level security;
create policy staffing_alerts_select on public.staffing_alerts for select to authenticated
  using ((select private.is_admin()));
revoke all on public.staffing_alerts from anon;
revoke insert, update, delete, truncate on public.staffing_alerts from authenticated;

-- Ist diese Buchung das erste Einstempeln des Tages im Studio? (für die Telegram-Function)
create function public.is_first_checkin(p_log_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.time_logs me
    where me.id = p_log_id and me.event_type = 'clock_in' and me.approval_status = 'approved'
      and not exists (
        select 1 from public.time_logs t
        where t.location_id = me.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
          and t.id <> me.id
          and t.recorded_at >= private.berlin_day_start((me.recorded_at at time zone 'Europe/Berlin')::date)
          and t.recorded_at <= me.recorded_at
      )
  )
$$;
revoke execute on function public.is_first_checkin(uuid) from public, anon, authenticated;
grant execute on function public.is_first_checkin(uuid) to service_role;

-- Alle 5 Min.: Studios mit geplanter Schicht, aber ohne Einstempeln → Warnung (einmal pro Tag)
create function private.staffing_check() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_today    date := (now() at time zone 'Europe/Berlin')::date;
  v_plan     record;
  v_names    jsonb;
  v_count    integer := 0;
begin
  select * into v_settings from public.rule_settings;

  for v_plan in
    select s.location_id, l.name, min(s.starts_at) as first_start
    from public.shifts s
    join public.locations l on l.id = s.location_id and l.is_active
    where s.shift_type = 'work'
      and s.starts_at >= private.berlin_day_start(v_today)
      and s.starts_at < private.berlin_day_start(v_today + 1)
    group by s.location_id, l.name
  loop
    -- erst nach Toleranz + 5 Min. warnen, nicht mehr nach 3 Std.
    continue when now() < v_plan.first_start + make_interval(mins => v_settings.late_tolerance_minutes + 5)
               or now() > v_plan.first_start + interval '3 hours';
    continue when exists (
      select 1 from public.time_logs t
      where t.location_id = v_plan.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
        and t.recorded_at >= private.berlin_day_start(v_today));

    insert into public.staffing_alerts (location_id, day) values (v_plan.location_id, v_today)
    on conflict do nothing;
    continue when not found;  -- heute schon gewarnt

    select jsonb_agg(u.first_name || ' ' || u.last_name order by u.first_name) into v_names
    from public.shifts s join public.users u on u.id = s.user_id
    where s.location_id = v_plan.location_id and s.shift_type = 'work' and s.starts_at = v_plan.first_start;

    perform private.call_telegram(jsonb_build_object(
      'type', 'studio_unstaffed',
      'location', v_plan.name,
      'start', to_char(v_plan.first_start at time zone 'Europe/Berlin', 'HH24:MI'),
      'names', coalesce(v_names, '[]'::jsonb)));
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-staffing', '*/5 * * * *', 'select private.staffing_check()')$job$;
  end if;
end $$;


-- >>> 20261007120000_phone_stamping.sql

-- =============================================================================
-- Clock-In · Stempeln mit Handy + Tablet (ersetzt die Gesichtserkennung)
-- =============================================================================
-- Zwei Faktoren je Buchung:
--   1. das eigene, registrierte Handy des Mitarbeiters (angemeldet im Portal)
--   2. der QR-Code am Tablet vor Ort – wechselt alle 30 Sek., also nur vor Ort lesbar
-- Zusätzlich muss das Handy im selben Netz (Studio-WLAN) sein wie das Tablet:
-- verglichen wird die öffentliche Adresse (IPv4 bzw. IPv6-/64-Präfix), mit der beide
-- bei Supabase ankommen. Browser können den WLAN-Namen nicht auslesen.
-- =============================================================================

-- Gesichtserkennung wird nicht mehr genutzt → Einwilligungen beenden, Gesichtsdaten löschen
update public.biometric_consents set revoked_at = now() where revoked_at is null;
delete from public.face_embeddings;

-- Aktueller QR-Code je Tablet (eigene Tabelle: kein Audit-Eintrag alle 30 Sek.)
create table public.kiosk_qr (
  device_id    uuid primary key references public.kiosk_devices (id) on delete cascade,
  token        text not null,
  prev_token   text,
  issued_at    timestamptz not null default now(),
  location_id  uuid not null references public.locations (id) on delete cascade,
  last_seen_at timestamptz not null default now()
);

-- Netze, in denen ein Tablet online war (öffentliche IPv4 /32 bzw. IPv6 /64)
create table public.kiosk_networks (
  device_id    uuid not null references public.kiosk_devices (id) on delete cascade,
  network      cidr not null,
  last_seen_at timestamptz not null default now(),
  primary key (device_id, network)
);

-- Registriertes Stempel-Handy je Mitarbeiter (nur Hash des Geräteschlüssels).
-- Ein Konto stempelt nur mit seinem Handy, ein Handy gehört nur zu einem Konto:
-- Kollegen können niemanden mit dem eigenen Handy einstempeln.
create table public.stamp_phones (
  user_id       uuid primary key references public.users (id) on delete cascade,
  key_hash      text not null unique,
  registered_at timestamptz not null default now()
);

alter table public.kiosk_qr       enable row level security;
alter table public.kiosk_networks enable row level security;
alter table public.stamp_phones   enable row level security;

create policy kiosk_qr_select on public.kiosk_qr for select to authenticated
  using ((select private.is_admin()));
create policy kiosk_networks_select on public.kiosk_networks for select to authenticated
  using ((select private.is_admin()));
-- Handy-Registrierung: sehen die Person selbst und ihre Leitung; zurücksetzen nur Leitung/Admin
create policy stamp_phones_select on public.stamp_phones for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
create policy stamp_phones_delete on public.stamp_phones for delete to authenticated
  using (private.manages_user(user_id));

revoke all on public.kiosk_qr, public.kiosk_networks, public.stamp_phones from anon;
revoke insert, update, delete, truncate on public.kiosk_qr, public.kiosk_networks from authenticated;
revoke insert, update, truncate on public.stamp_phones from authenticated;

create trigger audit after insert or delete on public.stamp_phones
  for each row execute function private.audit_changes();


-- Öffentliche Adresse des Aufrufers als Netz (IPv4 /32, IPv6 /64)
create function private.client_network() returns cidr
language plpgsql stable set search_path = '' as $$
declare
  v_headers jsonb := coalesce(nullif(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_ip      inet;
begin
  begin
    v_ip := trim(coalesce(
      v_headers ->> 'cf-connecting-ip',
      v_headers ->> 'x-real-ip',
      split_part(v_headers ->> 'x-forwarded-for', ',', 1)))::inet;
  exception when others then
    return null;
  end;
  return network(set_masklen(v_ip, case when family(v_ip) = 6 then 64 else 32 end));
end $$;

-- Tablet meldet sich alle paar Sekunden: Netz merken, QR-Code erneuern,
-- neue Buchungen an diesem Tablet zurückgeben (für die Begrüßung am Bildschirm)
create function public.kiosk_ping(p_location_id uuid default null, p_since timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_device public.kiosk_devices;
  v_net    cidr := private.client_network();
  v_loc    uuid;
  v_qr     public.kiosk_qr;
  v_recent jsonb;
begin
  select * into v_device from public.kiosk_devices where auth_user_id = auth.uid() and is_active;
  if not found then
    raise exception 'Dieses Konto ist kein aktives Tablet.';
  end if;
  v_loc := coalesce(v_device.location_id, p_location_id);
  if not exists (select 1 from public.locations where id = v_loc and is_active) then
    raise exception 'Bitte am Tablet ein Studio wählen.';
  end if;

  if v_net is not null then
    insert into public.kiosk_networks (device_id, network) values (v_device.id, v_net)
    on conflict (device_id, network) do update set last_seen_at = now()
      where public.kiosk_networks.last_seen_at < now() - interval '1 minute';
  end if;

  select * into v_qr from public.kiosk_qr where device_id = v_device.id;
  if not found or v_qr.issued_at < now() - interval '30 seconds' or v_qr.location_id <> v_loc then
    insert into public.kiosk_qr (device_id, token, prev_token, issued_at, location_id, last_seen_at)
    values (v_device.id, encode(extensions.gen_random_bytes(12), 'hex'), null, now(), v_loc, now())
    on conflict (device_id) do update
      set prev_token = public.kiosk_qr.token, token = excluded.token, issued_at = now(),
          location_id = excluded.location_id, last_seen_at = now()
    returning * into v_qr;
  elsif v_qr.last_seen_at < now() - interval '1 minute' then
    update public.kiosk_qr set last_seen_at = now() where device_id = v_device.id;
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'first_name', u.first_name, 'event_type', t.event_type, 'recorded_at', t.recorded_at)
           order by t.received_at), '[]'::jsonb)
    into v_recent
  from public.time_logs t
  join public.users u on u.id = t.user_id
  where t.kiosk_device_id = v_device.id
    and t.received_at > greatest(coalesce(p_since, now()), now() - interval '1 minute');

  return jsonb_build_object('token', v_qr.token, 'location_id', v_loc, 'now', now(), 'recent', v_recent);
end $$;

-- Gemeinsame Prüfung für Handy-Stempelungen: Anmeldung, QR-Code, Netz, registriertes Handy
create function private.stamp_context(
  p_token text, p_phone_key text,
  out o_device uuid, out o_location uuid, out o_user uuid, out o_registered boolean)
language plpgsql security definer set search_path = '' as $$
declare
  v_net    cidr := private.client_network();
  v_hash   text;
  v_known  text;
  v_tablet text;
begin
  o_user := private.current_user_id();
  if o_user is null or not exists (select 1 from public.users where id = o_user and is_active) then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;

  select q.device_id, q.location_id into o_device, o_location
  from public.kiosk_qr q
  join public.kiosk_devices k on k.id = q.device_id and k.is_active
  where (q.token = p_token and q.issued_at > now() - interval '90 seconds')
     or (q.prev_token = p_token and q.issued_at > now() - interval '30 seconds');
  if o_device is null then
    raise exception 'QR-Code abgelaufen – bitte den aktuellen Code am Tablet scannen.';
  end if;

  if v_net is null or not exists (
       select 1 from public.kiosk_networks n
       where n.device_id = o_device and n.network = v_net and n.last_seen_at > now() - interval '12 hours') then
    select string_agg(host(n.network), ', ' order by n.last_seen_at desc) into v_tablet
    from public.kiosk_networks n where n.device_id = o_device and n.last_seen_at > now() - interval '12 hours';
    raise exception 'Dein Handy ist nicht im WLAN des Studios. Bitte mit dem Studio-WLAN verbinden (mobile Daten aus) und erneut scannen. [Handy %, Tablet %]',
      coalesce(host(v_net), '?'), coalesce(v_tablet, '?');
  end if;

  if coalesce(length(p_phone_key), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  v_hash := encode(extensions.digest(p_phone_key, 'sha256'), 'hex');
  select key_hash into v_known from public.stamp_phones where user_id = o_user;
  o_registered := false;
  if v_known is null then
    if exists (select 1 from public.stamp_phones where key_hash = v_hash) then
      raise exception 'Dieses Handy ist bereits für eine andere Person registriert. Bitte mit deinem eigenen Handy stempeln.';
    end if;
    insert into public.stamp_phones (user_id, key_hash) values (o_user, v_hash);
    o_registered := true;
    perform private.call_telegram(jsonb_build_object(
      'type', 'phone_registered',
      'name', (select first_name || ' ' || last_name from public.users where id = o_user),
      'location', (select name from public.locations where id = o_location)));
  elsif v_known <> v_hash then
    raise exception 'Stempeln geht nur mit deinem registrierten Handy. Neues Handy? Bitte Tobias oder Dominik, die Registrierung zurückzusetzen.';
  end if;
end $$;

-- Aktueller Stempelstatus: out / in / break (ältere offene Zustände gelten als vergessen)
create function private.stamp_state(p_user uuid, out o_state text, out o_since timestamptz)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_last public.time_logs;
begin
  select * into v_last from public.time_logs t
  where t.user_id = p_user and t.approval_status <> 'rejected' and t.recorded_at > now() - interval '16 hours'
  order by t.recorded_at desc limit 1;
  o_state := case v_last.event_type when 'clock_in' then 'in' when 'break_end' then 'in'
                                    when 'break_start' then 'break' else 'out' end;
  o_since := case when o_state <> 'out' then v_last.recorded_at end;
end $$;

-- Nach dem Scannen: prüfen (und Handy beim ersten Mal registrieren), Status zurückgeben
create function public.stamp_check(p_token text, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  select * into v_state from private.stamp_state(v_ctx.o_user);
  return jsonb_build_object(
    'location', (select name from public.locations where id = v_ctx.o_location),
    'state', v_state.o_state, 'since', v_state.o_since, 'registered', v_ctx.o_registered);
end $$;

-- Buchen: Kommen / Pause Start / Pause Ende / Gehen – Zeitpunkt setzt der Server
create function public.stamp(p_token text, p_event public.time_event_type, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
  v_seit  text;
  v_log   public.time_logs;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  select * into v_state from private.stamp_state(v_ctx.o_user);
  v_seit := coalesce(' (seit ' || to_char(v_state.o_since at time zone 'Europe/Berlin', 'HH24:MI') || ')', '');

  if p_event = 'clock_in' and v_state.o_state = 'in' then
    raise exception 'Du bist bereits eingestempelt%.', v_seit;
  elsif p_event = 'clock_in' and v_state.o_state = 'break' then
    raise exception 'Du bist gerade in der Pause%. Bitte „Pause Ende“ wählen.', v_seit;
  elsif p_event = 'break_start' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt. Bitte zuerst „Kommen“ wählen.';
  elsif p_event = 'break_start' and v_state.o_state = 'break' then
    raise exception 'Du bist bereits in der Pause%.', v_seit;
  elsif p_event = 'break_end' and v_state.o_state <> 'break' then
    raise exception 'Du bist gerade nicht in der Pause.';
  elsif p_event = 'clock_out' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt.';
  end if;

  insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, kiosk_device_id)
  values (v_ctx.o_user, v_ctx.o_location, p_event, now(), 'kiosk', v_ctx.o_device)
  returning * into v_log;

  return jsonb_build_object(
    'id', v_log.id, 'event_type', v_log.event_type, 'recorded_at', v_log.recorded_at,
    'location', (select name from public.locations where id = v_ctx.o_location));
end $$;

revoke execute on function public.kiosk_ping(uuid, timestamptz) from public, anon;
revoke execute on function public.stamp_check(text, text) from public, anon;
revoke execute on function public.stamp(text, public.time_event_type, text) from public, anon;
grant execute on function public.kiosk_ping(uuid, timestamptz) to authenticated;
grant execute on function public.stamp_check(text, text) to authenticated;
grant execute on function public.stamp(text, public.time_event_type, text) to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261007150000_forgotten_checkout.sql

-- =============================================================================
-- Clock-In · Ausstempeln vergessen = nur mit Freigabe
-- =============================================================================
-- Wer nicht ausstempelt, wird weiterhin automatisch zur geplanten Endzeit ausgestempelt –
-- die Zeit zählt aber erst, wenn Tobias oder Dominik per Telegram zustimmen.
-- Wer früher geht, ohne zu stempeln, bekommt so nicht automatisch bis Schichtende bezahlt.
-- Der Wochenbericht zeigt, wie oft jemand nicht ausgestempelt hat.
-- =============================================================================

create or replace function private.auto_checkout() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_open  record;
  v_count integer := 0;
begin
  -- letzte nicht abgelehnte Buchung je Person (offene Freigaben zählen mit → keine Doppel-Einträge)
  for v_open in
    select distinct on (t.user_id) t.user_id, t.event_type, t.recorded_at, t.location_id, t.shift_id, s.ends_at
    from public.time_logs t
    left join public.shifts s on s.id = t.shift_id
    where t.approval_status <> 'rejected' and t.recorded_at > now() - interval '20 hours'
    order by t.user_id, t.recorded_at desc
  loop
    continue when v_open.event_type = 'clock_out' or v_open.ends_at is null or v_open.ends_at > now();
    insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, shift_id, note, approval_status)
    values (v_open.user_id, v_open.location_id, 'clock_out', greatest(v_open.ends_at, v_open.recorded_at),
            'auto_checkout', v_open.shift_id, 'Ausstempeln vergessen – automatisch zur geplanten Endzeit eingetragen',
            'pending');
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Wochenbericht: zusätzlich Anzahl „nicht ausgestempelt“
drop function public.weekly_report(date, date);
create function public.weekly_report(p_from date, p_to date)
returns table (
  user_id                   uuid,
  first_name                text,
  last_name                 text,
  role                      public.user_role,
  target_minutes            integer,
  worked_minutes            integer,
  credit_minutes            integer,
  late_count                integer,
  late_minutes              integer,
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_days                 integer,
  forgotten_count           integer
)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, u.role,
         coalesce(e.weekly_target_minutes, 0),
         coalesce(sum(s.worked_minutes), 0)::integer,
         coalesce(sum(s.credit_minutes), 0)::integer,
         (count(*) filter (where s.late_minutes > 0))::integer,
         coalesce(sum(s.late_minutes), 0)::integer,
         coalesce(sum(s.overtime_pending_minutes), 0)::integer,
         coalesce(sum(s.overtime_approved_minutes), 0)::integer,
         (count(*) filter (where s.open_session))::integer,
         (select count(*) from public.time_logs t
          where t.user_id = u.id and t.source = 'auto_checkout'
            and t.recorded_at >= private.berlin_day_start(p_from)
            and t.recorded_at < private.berlin_day_start(p_to + 1))::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  cross join lateral public.work_day_summary(u.id, p_from, p_to) s
  where u.is_active and u.role <> 'admin'
  group by u.id, u.first_name, u.last_name, u.role, e.weekly_target_minutes
  order by u.last_name, u.first_name
$$;
revoke execute on function public.weekly_report(date, date) from public, anon, authenticated;
grant execute on function public.weekly_report(date, date) to service_role;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261008090000_tablet_delete.sql

-- =============================================================================
-- Clock-In · Tablets löschen (Verwaltung → Tablets → Löschen, nur Admin)
-- =============================================================================
-- Ohne Stempelungen: Tablet und Login werden komplett gelöscht.
-- Mit Stempelungen: Tablet wird gesperrt und aus der Übersicht entfernt (archiviert) –
-- die Buchungen bleiben als Arbeitszeitnachweis mit ihrem Tablet verknüpft.
-- =============================================================================

alter table public.kiosk_devices add column archived_at timestamptz;

create function public.delete_tablet(p_device_id uuid) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_auth uuid;
begin
  if not private.is_admin() then
    raise exception 'Nur Admins dürfen Tablets löschen.';
  end if;
  select auth_user_id into v_auth from public.kiosk_devices where id = p_device_id;
  if not found then
    raise exception 'Tablet nicht gefunden.';
  end if;

  if exists (select 1 from public.time_logs where kiosk_device_id = p_device_id) then
    update public.kiosk_devices set is_active = false, archived_at = now() where id = p_device_id;
    return 'archived';
  end if;

  delete from public.kiosk_devices where id = p_device_id;
  begin
    delete from auth.users where id = v_auth;
  exception when others then
    null;  -- Login bleibt dann übrig, ist ohne Tablet-Eintrag aber nutzlos
  end;
  return 'deleted';
end $$;

revoke execute on function public.delete_tablet(uuid) from public, anon;
grant execute on function public.delete_tablet(uuid) to authenticated;


-- >>> 20261008120000_acquisition_shifts.sql

-- =============================================================================
-- Clock-In · Akquise-Schichten
-- =============================================================================
-- * Schalter „Akquise“ beim Planen: normale Arbeitsschicht (Stempeln, Stunden, Pausen wie
--   immer), das Studio zeigt, wo die Akquise stattfindet.
-- * Studioleitung plant normale Schichten nur im eigenen Studio. Akquise-Schichten darf sie
--   für ihre eigenen Leute auch in anderen Studios planen (z. B. Moosach → Krailling).
-- * Akquise zählt nicht als „Studio besetzt“ (betreut keine Trainings).
-- =============================================================================

alter table public.shifts
  add column is_acquisition boolean not null default false,
  add constraint shifts_acquisition_work check (not is_acquisition or shift_type = 'work');

-- Darf planen? Wie bisher – zusätzlich: Akquise für eigene Leute in jedem Studio
create function private.can_plan_shift(p_location_id uuid, p_user_id uuid, p_acquisition boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.can_plan_shift(p_location_id, p_user_id)
      or (p_acquisition and p_location_id is not null and private.manages_user(p_user_id))
$$;

drop policy shifts_insert on public.shifts;
drop policy shifts_update on public.shifts;
drop policy shifts_delete on public.shifts;
create policy shifts_insert on public.shifts for insert to authenticated
  with check (private.can_plan_shift(location_id, user_id, is_acquisition));
create policy shifts_update on public.shifts for update to authenticated
  using (private.can_plan_shift(location_id, user_id, is_acquisition))
  with check (private.can_plan_shift(location_id, user_id, is_acquisition));
create policy shifts_delete on public.shifts for delete to authenticated
  using (private.can_plan_shift(location_id, user_id, is_acquisition));

-- Schichttausch-Freigaben: Studioleitung, die die Schicht planen darf
create or replace function private.manages_shift(p_shift_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.shifts s
    where s.id = p_shift_id and private.can_plan_shift(s.location_id, s.user_id, s.is_acquisition)
  )
$$;

-- Erstes Einstempeln des Tages im Studio – Akquise-Stempelungen zählen nicht
create or replace function public.is_first_checkin(p_log_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.time_logs me
    where me.id = p_log_id and me.event_type = 'clock_in' and me.approval_status = 'approved'
      and not exists (select 1 from public.shifts a where a.id = me.shift_id and a.is_acquisition)
      and not exists (
        select 1 from public.time_logs t
        where t.location_id = me.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
          and t.id <> me.id
          and t.recorded_at >= private.berlin_day_start((me.recorded_at at time zone 'Europe/Berlin')::date)
          and t.recorded_at <= me.recorded_at
          and not exists (select 1 from public.shifts a where a.id = t.shift_id and a.is_acquisition)
      )
  )
$$;

-- Studio noch nicht besetzt? Nur Trainer-Schichten zählen, Akquise nicht
create or replace function private.staffing_check() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_today    date := (now() at time zone 'Europe/Berlin')::date;
  v_plan     record;
  v_names    jsonb;
  v_count    integer := 0;
begin
  select * into v_settings from public.rule_settings;

  for v_plan in
    select s.location_id, l.name, min(s.starts_at) as first_start
    from public.shifts s
    join public.locations l on l.id = s.location_id and l.is_active
    where s.shift_type = 'work' and not s.is_acquisition
      and s.starts_at >= private.berlin_day_start(v_today)
      and s.starts_at < private.berlin_day_start(v_today + 1)
    group by s.location_id, l.name
  loop
    -- erst nach Toleranz + 5 Min. warnen, nicht mehr nach 3 Std.
    continue when now() < v_plan.first_start + make_interval(mins => v_settings.late_tolerance_minutes + 5)
               or now() > v_plan.first_start + interval '3 hours';
    continue when exists (
      select 1 from public.time_logs t
      where t.location_id = v_plan.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
        and t.recorded_at >= private.berlin_day_start(v_today)
        and not exists (select 1 from public.shifts a where a.id = t.shift_id and a.is_acquisition));

    insert into public.staffing_alerts (location_id, day) values (v_plan.location_id, v_today)
    on conflict do nothing;
    continue when not found;  -- heute schon gewarnt

    select jsonb_agg(u.first_name || ' ' || u.last_name order by u.first_name) into v_names
    from public.shifts s join public.users u on u.id = s.user_id
    where s.location_id = v_plan.location_id and s.shift_type = 'work' and not s.is_acquisition
      and s.starts_at = v_plan.first_start;

    perform private.call_telegram(jsonb_build_object(
      'type', 'studio_unstaffed',
      'location', v_plan.name,
      'start', to_char(v_plan.first_start at time zone 'Europe/Berlin', 'HH24:MI'),
      'names', coalesce(v_names, '[]'::jsonb)));
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261008150000_vacation_sick.sql

-- =============================================================================
-- Clock-In · Urlaub, Krank, Schule
-- =============================================================================
-- * Urlaubsanspruch (Tage pro Jahr) im Arbeitsvertrag; Zähler je Person:
--   Anspruch, genommen (bis heute), geplant, übrig – für Admin, Studioleitung und die Person selbst
-- * Krank: Studioleitung/Admin tauscht eine geplante Schicht gegen eine Krankheitsschicht – ganz
--   oder ab Uhrzeit (davor Gearbeitetes bleibt Arbeitsschicht). Die Studioleitung darf das für
--   Schichten in ihrem Studio und für alle Schichten ihrer eigenen Leute (auch Aushilfe/Akquise woanders).
-- * Gutschrift:
--   - Azubis: je Urlaubs-, Krank- und Schultag Wochenstunden ÷ 5,25 (einstellbar in
--     rule_settings.absence_week_days); Krank ab Uhrzeit anteilig (Krank-Zeit ÷ Schichtlänge).
--   - Alle anderen: Dauer des Eintrags – Urlaub/Schule ganztags 6,5 Std., Krank statt Schicht
--     mit den Stunden der (restlichen) Schicht.
--   Gegen Missbrauch: keine Selbst-Krankmeldung durch Mitarbeiter; Krank-Einträge ohne geplante
--   Schicht anlegen oder verlängern nur Admin.
-- =============================================================================

alter table public.employment_details
  add column vacation_days_per_year numeric(4,1) check (vacation_days_per_year between 0 and 365);

alter table public.rule_settings
  add column absence_week_days numeric(3,2) not null default 5.25 check (absence_week_days between 1 and 7);

-- Anteil eines Abwesenheitstags für Azubis (1 = ganzer Tag; Krank ab Uhrzeit = Krank-Zeit ÷ Schichtlänge)
alter table public.shifts
  add column credit_share numeric(4,3) not null default 1 check (credit_share > 0 and credit_share <= 1);

-- Urlaubstage im Jahr: Anspruch, genommen (bis heute), noch geplant – ein Urlaubstag je Kalendertag
create function public.vacation_overview(p_year integer)
returns table (user_id uuid, allowance numeric, taken integer, planned integer)
language sql stable security definer set search_path = '' as $$
  select u.id, e.vacation_days_per_year,
         count(distinct s.shift_date) filter (where s.shift_date <= (now() at time zone 'Europe/Berlin')::date)::integer,
         count(distinct s.shift_date) filter (where s.shift_date > (now() at time zone 'Europe/Berlin')::date)::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  left join public.shifts s on s.user_id = u.id and s.shift_type = 'vacation'
        and s.shift_date >= make_date(p_year, 1, 1) and s.shift_date < make_date(p_year + 1, 1, 1)
  where u.is_active and (u.id = private.current_user_id() or private.manages_user(u.id))
  group by u.id, e.vacation_days_per_year
$$;

-- Krank-Einträge: anlegen/ändern nur Admin; Studioleitung nur über report_sick (Schicht tauschen)
drop policy shifts_insert on public.shifts;
drop policy shifts_update on public.shifts;
create policy shifts_insert on public.shifts for insert to authenticated
  with check (private.can_plan_shift(location_id, user_id, is_acquisition)
              and (shift_type <> 'sick' or private.is_admin()));
create policy shifts_update on public.shifts for update to authenticated
  using (private.can_plan_shift(location_id, user_id, is_acquisition) and (shift_type <> 'sick' or private.is_admin()))
  with check (private.can_plan_shift(location_id, user_id, is_acquisition) and (shift_type <> 'sick' or private.is_admin()));

-- Geplante Schicht gegen Krankheitsschicht tauschen: Leitung des Studios der Schicht, Leitung des
-- Heimatstudios der Person (auch die eigene Schicht) bzw. Admin.
-- p_from = krank ab; leer oder Schichtbeginn → ganze Schicht.
create function public.report_sick(p_shift_id uuid, p_from timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_shift public.shifts;
  v_from  timestamptz;
  v_loc   uuid;
  v_id    uuid;
begin
  select * into v_shift from public.shifts where id = p_shift_id for update;
  if not found or v_shift.shift_type <> 'work' then
    raise exception 'Nur geplante Schichten können gegen Krank getauscht werden.';
  end if;
  if not (private.can_plan_shift(v_shift.location_id, v_shift.user_id, v_shift.is_acquisition)
          or private.manages_user(v_shift.user_id)) then
    raise exception 'Dafür fehlt die Berechtigung.' using errcode = '42501';
  end if;
  v_from := greatest(coalesce(p_from, v_shift.starts_at), v_shift.starts_at);
  if v_from >= v_shift.ends_at then
    raise exception '„Krank ab“ muss vor dem Schichtende liegen.';
  end if;
  -- Krank-Eintrag beim Studio der Schicht; Akquise oder fremdes Studio → beim Heimatstudio
  v_loc := case when v_shift.is_acquisition or not private.manages_location(v_shift.location_id)
                then null else v_shift.location_id end;

  if v_from = v_shift.starts_at then
    update public.shifts
       set shift_type = 'sick', is_acquisition = false, location_id = v_loc, note = 'Krank statt Schicht', credit_share = 1
     where id = p_shift_id
    returning id into v_id;
  else
    update public.shifts set ends_at = v_from where id = p_shift_id;
    insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by, credit_share)
    values (v_shift.user_id, v_loc, 'sick', v_from, v_shift.ends_at, 'Krank statt Schicht', private.current_user_id(),
            round((extract(epoch from v_shift.ends_at - v_from) / extract(epoch from v_shift.ends_at - v_shift.starts_at))::numeric, 3))
    returning id into v_id;
  end if;
  return v_id;
end $$;

-- -----------------------------------------------------------------------------
-- Tagesauswertung: neue Gutschrift-Regel (sonst unverändert)
-- -----------------------------------------------------------------------------
create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Azubis Tagesanteil (höchstens ein Tag), sonst Dauer der Einträge
    select (array_agg(s.shift_type order by s.starts_at))[1],
           round(case when v_daily is null
                      then coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)
                      else least(coalesce(sum(s.credit_share), 0), 1) * v_daily end)::integer
      into absence, credit_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          if v_prev_end is not null and v_start > v_prev_end then
            v_gaps := v_gaps + floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);
    return next;
  end loop;
end $$;

revoke execute on function public.vacation_overview(integer) from public, anon;
revoke execute on function public.report_sick(uuid, timestamptz) from public, anon;
grant execute on function public.vacation_overview(integer) to authenticated;
grant execute on function public.report_sick(uuid, timestamptz) to authenticated;


-- >>> 20261009090000_sick_days_good_boy.sql

-- =============================================================================
-- Clock-In · Krank-Tage durch die Studioleitung, „Good Boy“ am Tablet, „Noch nicht da“-Meldung
-- =============================================================================
-- * Studioleitung darf ihre Leute auch für ganze Tage ohne geplante Schicht krank eintragen.
--   Gutschrift dafür pauschal (6,5 Std. bzw. Azubis Wochenstunden ÷ 5,25) – unabhängig von den
--   eingetragenen Uhrzeiten, damit sich nichts „verlängern“ lässt.
-- * Krank statt Schicht (report_sick) wird markiert (from_shift) und zählt weiter mit der Schichtdauer;
--   setzen kann die Markierung nur report_sick bzw. ein Admin.
-- (Mehrfach ausführbar.)
-- * Tablet: beim Gehen spätestens zum Schichtende erscheint 3 Sekunden das „Good Boy“-Bild.
-- * Telegram: 5 Min. (Verspätungs-Toleranz) nach Schichtbeginn noch nicht eingestempelt → Meldung,
--   je Schicht einmal. Prüfung läuft jede Minute (Job clockin-staffing).
-- =============================================================================

alter table public.shifts add column if not exists from_shift boolean not null default false;
update public.shifts set from_shift = true where shift_type = 'sick' and note = 'Krank statt Schicht';

-- Krank-Einträge anlegen: Studioleitung und Admin; ändern weiterhin nur Admin (Studioleitung: löschen + neu)
drop policy if exists shifts_insert on public.shifts;
drop policy if exists shifts_update on public.shifts;
create policy shifts_insert on public.shifts for insert to authenticated
  with check (private.can_plan_shift(location_id, user_id, is_acquisition) and (not from_shift or private.is_admin()));
create policy shifts_update on public.shifts for update to authenticated
  using (private.can_plan_shift(location_id, user_id, is_acquisition) and (shift_type <> 'sick' or private.is_admin()))
  with check (private.can_plan_shift(location_id, user_id, is_acquisition) and (shift_type <> 'sick' or private.is_admin())
              and (not from_shift or private.is_admin()));

create or replace function public.report_sick(p_shift_id uuid, p_from timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_shift public.shifts;
  v_from  timestamptz;
  v_loc   uuid;
  v_id    uuid;
begin
  select * into v_shift from public.shifts where id = p_shift_id for update;
  if not found or v_shift.shift_type <> 'work' then
    raise exception 'Nur geplante Schichten können gegen Krank getauscht werden.';
  end if;
  if not (private.can_plan_shift(v_shift.location_id, v_shift.user_id, v_shift.is_acquisition)
          or private.manages_user(v_shift.user_id)) then
    raise exception 'Dafür fehlt die Berechtigung.' using errcode = '42501';
  end if;
  v_from := greatest(coalesce(p_from, v_shift.starts_at), v_shift.starts_at);
  if v_from >= v_shift.ends_at then
    raise exception '„Krank ab“ muss vor dem Schichtende liegen.';
  end if;
  -- Krank-Eintrag beim Studio der Schicht; Akquise oder fremdes Studio → beim Heimatstudio
  v_loc := case when v_shift.is_acquisition or not private.manages_location(v_shift.location_id)
                then null else v_shift.location_id end;

  if v_from = v_shift.starts_at then
    update public.shifts
       set shift_type = 'sick', is_acquisition = false, location_id = v_loc, note = 'Krank statt Schicht', credit_share = 1, from_shift = true
     where id = p_shift_id
    returning id into v_id;
  else
    update public.shifts set ends_at = v_from where id = p_shift_id;
    insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by, credit_share, from_shift)
    values (v_shift.user_id, v_loc, 'sick', v_from, v_shift.ends_at, 'Krank statt Schicht', private.current_user_id(),
            round((extract(epoch from v_shift.ends_at - v_from) / extract(epoch from v_shift.ends_at - v_shift.starts_at))::numeric, 3), true)
    returning id into v_id;
  end if;
  return v_id;
end $$;

create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Azubis Tagesanteil (höchstens ein Tag), sonst Pauschale bzw. Schichtdauer
    select (array_agg(s.shift_type order by s.starts_at))[1],
           round(case when v_daily is null
                      -- ganzer Tag pauschal (höchstens einmal), Krank statt Schicht mit der Schichtdauer
                      then least(count(*) filter (where not s.from_shift), 1) * v_settings.absence_credit_minutes
                           + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                      else least(coalesce(sum(s.credit_share), 0), 1) * v_daily end)::integer
      into absence, credit_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          if v_prev_end is not null and v_start > v_prev_end then
            v_gaps := v_gaps + floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);
    return next;
  end loop;
end $$;

create or replace function public.kiosk_ping(p_location_id uuid default null, p_since timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_device public.kiosk_devices;
  v_net    cidr := private.client_network();
  v_loc    uuid;
  v_qr     public.kiosk_qr;
  v_recent jsonb;
  v_grace  integer;
begin
  select * into v_device from public.kiosk_devices where auth_user_id = auth.uid() and is_active;
  if not found then
    raise exception 'Dieses Konto ist kein aktives Tablet.';
  end if;
  v_loc := coalesce(v_device.location_id, p_location_id);
  if not exists (select 1 from public.locations where id = v_loc and is_active) then
    raise exception 'Bitte am Tablet ein Studio wählen.';
  end if;

  if v_net is not null then
    insert into public.kiosk_networks (device_id, network) values (v_device.id, v_net)
    on conflict (device_id, network) do update set last_seen_at = now()
      where public.kiosk_networks.last_seen_at < now() - interval '1 minute';
  end if;

  select * into v_qr from public.kiosk_qr where device_id = v_device.id;
  if not found or v_qr.issued_at < now() - interval '30 seconds' or v_qr.location_id <> v_loc then
    insert into public.kiosk_qr (device_id, token, prev_token, issued_at, location_id, last_seen_at)
    values (v_device.id, encode(extensions.gen_random_bytes(12), 'hex'), null, now(), v_loc, now())
    on conflict (device_id) do update
      set prev_token = public.kiosk_qr.token, token = excluded.token, issued_at = now(),
          location_id = excluded.location_id, last_seen_at = now()
    returning * into v_qr;
  elsif v_qr.last_seen_at < now() - interval '1 minute' then
    update public.kiosk_qr set last_seen_at = now() where device_id = v_device.id;
  end if;

  -- on_time: Gehen spätestens zum Schichtende (+ Überstunden-Schwelle) → Tablet zeigt „Good Boy“
  select overtime_threshold_minutes into v_grace from public.rule_settings;
  select coalesce(jsonb_agg(jsonb_build_object(
           'first_name', u.first_name, 'event_type', t.event_type, 'recorded_at', t.recorded_at,
           'on_time', t.event_type = 'clock_out' and s.id is not null
                      and t.recorded_at <= s.ends_at + make_interval(mins => coalesce(v_grace, 5)))
           order by t.received_at), '[]'::jsonb)
    into v_recent
  from public.time_logs t
  join public.users u on u.id = t.user_id
  left join public.shifts s on s.id = t.shift_id
  where t.kiosk_device_id = v_device.id
    and t.received_at > greatest(coalesce(p_since, now()), now() - interval '1 minute');

  return jsonb_build_object('token', v_qr.token, 'location_id', v_loc, 'now', now(), 'recent', v_recent);
end $$;

-- -----------------------------------------------------------------------------
-- Noch nicht da? (je Schicht eine Telegram-Meldung)
-- -----------------------------------------------------------------------------
create table if not exists public.no_show_alerts (
  shift_id uuid primary key references public.shifts (id) on delete cascade,
  sent_at  timestamptz not null default now()
);
alter table public.no_show_alerts enable row level security;  -- nur intern (keine Policies)

create or replace function private.no_show_check() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    record;
  v_count    integer := 0;
begin
  select * into v_settings from public.rule_settings;
  for v_shift in
    select s.id, s.user_id, s.starts_at, s.is_acquisition, u.first_name, u.last_name, l.name as location
    from public.shifts s
    join public.users u on u.id = s.user_id and u.is_active
    join public.locations l on l.id = s.location_id
    where s.shift_type = 'work'
      and s.starts_at <= now() - make_interval(mins => v_settings.late_tolerance_minutes)
      and s.starts_at > now() - interval '2 hours'
      and s.ends_at > now()
      and s.created_at < s.starts_at                                    -- nachträglich geplant → keine Meldung
      and (s.note is null or s.note not like 'Aushilfsschicht%')        -- entsteht erst beim Einstempeln
      -- eingestempelt (ab 1 Std. vor Beginn) …
      and not exists (
        select 1 from public.time_logs t
        where t.user_id = s.user_id and t.event_type = 'clock_in' and t.approval_status <> 'rejected'
          and t.recorded_at >= s.starts_at - interval '1 hour')
      -- … oder noch von vorher anwesend
      and coalesce((
        select t.event_type <> 'clock_out' from public.time_logs t
        where t.user_id = s.user_id and t.approval_status <> 'rejected' and t.recorded_at > now() - interval '14 hours'
        order by t.recorded_at desc limit 1), false) = false
  loop
    insert into public.no_show_alerts (shift_id) values (v_shift.id) on conflict do nothing;
    continue when not found;
    perform private.call_telegram(jsonb_build_object(
      'type', 'not_checked_in',
      'name', v_shift.first_name || ' ' || v_shift.last_name,
      'location', v_shift.location,
      'start', to_char(v_shift.starts_at at time zone 'Europe/Berlin', 'HH24:MI'),
      'acquisition', v_shift.is_acquisition));
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Jede Minute: Studio besetzt? + Wer ist noch nicht da?
create or replace function private.minute_checks() returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform private.staffing_check();
  perform private.no_show_check();
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-staffing', '* * * * *', 'select private.minute_checks()')$job$;
  end if;
end $$;


-- >>> 20261009120000_help_requests.sql

-- =============================================================================
-- Clock-In · Aushilfe anfragen und stellen
-- =============================================================================
-- * Studioleitung fragt für ihr Studio eine Aushilfe an (Tag, von–bis, Hinweis).
--   Alle sehen offene Anfragen im Dienstplan („Aushilfe gesucht“).
-- * Leitung eines anderen Studios „stellt“ die Aushilfe: wählt eigenen Mitarbeiter → Schicht wird
--   direkt im anfragenden Studio eingetragen (fill_help_request). Ohne Anfrage bleiben normale
--   Schichten in fremden Studios gesperrt.
-- * Wird die gestellte Schicht gelöscht, ist die Anfrage automatisch wieder offen.
-- (Mehrfach ausführbar.)
-- =============================================================================

create table if not exists public.help_requests (
  id              uuid primary key default gen_random_uuid(),
  location_id     uuid not null references public.locations (id) on delete cascade,
  starts_at       timestamptz not null,
  ends_at         timestamptz not null,
  note            text check (char_length(note) <= 200),
  status          text not null default 'open' check (status in ('open', 'filled')),
  created_by      uuid default private.current_user_id() references public.users (id) on delete set null,
  created_at      timestamptz not null default now(),
  filled_shift_id uuid references public.shifts (id) on delete set null,
  filled_by       uuid references public.users (id) on delete set null,
  filled_at       timestamptz,
  constraint help_requests_time check (ends_at > starts_at and ends_at - starts_at <= interval '24 hours')
);
create index if not exists help_requests_start_idx on public.help_requests (starts_at);

alter table public.help_requests enable row level security;
-- sehen: alle Angemeldeten aus dem Team; anfragen/zurückziehen: Leitung des Studios
drop policy if exists help_requests_select on public.help_requests;
drop policy if exists help_requests_insert on public.help_requests;
drop policy if exists help_requests_delete on public.help_requests;
create policy help_requests_select on public.help_requests for select to authenticated
  using ((select private.is_staff()));
create policy help_requests_insert on public.help_requests for insert to authenticated
  with check (private.manages_location(location_id) and status = 'open'
              and filled_shift_id is null and filled_by is null and filled_at is null);
create policy help_requests_delete on public.help_requests for delete to authenticated
  using (private.manages_location(location_id) and status = 'open');
grant select, insert, delete on public.help_requests to authenticated;

-- Gestellte Schicht gelöscht → Anfrage wieder offen
create or replace function private.help_request_reopen() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.filled_shift_id is not null and new.filled_shift_id is null and new.status = 'filled' then
    new.status := 'open';
    new.filled_by := null;
    new.filled_at := null;
  end if;
  return new;
end $$;
drop trigger if exists help_request_reopen on public.help_requests;
create trigger help_request_reopen before update on public.help_requests
  for each row execute function private.help_request_reopen();

-- Aushilfe stellen: eigener Mitarbeiter (bzw. Admin: jeder) übernimmt die angefragte Zeit
create or replace function public.fill_help_request(p_request_id uuid, p_user_id uuid) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_req   public.help_requests;
  v_home  text;
  v_shift uuid;
begin
  select * into v_req from public.help_requests where id = p_request_id for update;
  if not found then
    raise exception 'Anfrage nicht gefunden.';
  end if;
  if v_req.status <> 'open' then
    raise exception 'Diese Anfrage ist schon vergeben.';
  end if;
  if not private.manages_user(p_user_id) then
    raise exception 'Du kannst nur eigene Mitarbeiter als Aushilfe stellen.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.users where id = p_user_id and is_active and role <> 'admin') then
    raise exception 'Mitarbeiter nicht gefunden.';
  end if;

  select l.name into v_home from public.users u join public.locations l on l.id = u.home_location_id where u.id = p_user_id;
  insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by)
  values (p_user_id, v_req.location_id, 'work', v_req.starts_at, v_req.ends_at,
          'Aushilfe' || coalesce(' aus ' || regexp_replace(v_home, '^Studio\s+', ''), ''), private.current_user_id())
  returning id into v_shift;

  update public.help_requests
     set status = 'filled', filled_shift_id = v_shift, filled_by = private.current_user_id(), filled_at = now()
   where id = p_request_id;
  return v_shift;
end $$;

revoke execute on function public.fill_help_request(uuid, uuid) from public, anon;
grant execute on function public.fill_help_request(uuid, uuid) to authenticated;
revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261009150000_help_without_request.sql

-- =============================================================================
-- Clock-In · Aushilfe stellen ohne Anfrage
-- =============================================================================
-- Studioleitung darf ihre eigenen Leute in jedem Studio einplanen (Aushilfe, telefonisch/WhatsApp
-- abgesprochen) – normale Schichten wie Akquise. Fremde Leute in fremden Studios bleiben gesperrt.
-- Die Leitung des Studios, in dem gearbeitet wird, kann die Schicht weiterhin ändern/löschen.
-- Anfragen im Programm („Aushilfe gesucht“) bleiben optional.
-- =============================================================================

create or replace function private.can_plan_shift(p_location_id uuid, p_user_id uuid, p_acquisition boolean) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.can_plan_shift(p_location_id, p_user_id)
      or (p_location_id is not null and private.manages_user(p_user_id))
$$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261009180000_sick_documents.sql

-- =============================================================================
-- Clock-In · Krankheit: Attest / Karenztag-Zettel abhaken (nur Admin)
-- =============================================================================
-- Je Krank-Eintrag zwei Haken; die Übersicht „Krankheit“ fasst zusammenhängende Tage zu einem
-- Fall zusammen und setzt die Haken für alle Tage des Falls. Studioleitung kann sie nicht setzen.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.shifts
  add column if not exists attest_received boolean not null default false,
  add column if not exists karenz_received boolean not null default false;

alter table public.shifts drop constraint if exists shifts_sick_documents;
alter table public.shifts add constraint shifts_sick_documents
  check (shift_type = 'sick' or (not attest_received and not karenz_received));

-- Anlegen: Haken nur durch Admin (Ändern von Krank-Einträgen ist ohnehin nur Admin erlaubt)
drop policy if exists shifts_insert on public.shifts;
create policy shifts_insert on public.shifts for insert to authenticated
  with check (private.can_plan_shift(location_id, user_id, is_acquisition)
              and (not from_shift or private.is_admin())
              and ((not attest_received and not karenz_received) or private.is_admin()));


-- >>> 20261010090000_unknown_phone.sql

-- =============================================================================
-- Clock-In · Anderes Handy: Buchung zur Freigabe statt Sperre
-- =============================================================================
-- Der Handy-Schlüssel liegt im Browser-Speicher. Beim iPhone haben die installierte App und Safari
-- (Kamera-Scan) getrennten Speicher; eine andere App-Adresse hat ebenfalls eigenen Speicher. Dann
-- wirkt das Handy „neu“. Statt zu sperren: Buchung wird gespeichert, wartet aber auf Freigabe
-- (Telegram ✅/❌ oder Verwaltung → Freigaben). Mit ✅ zählt sie und dieses Handy/dieser Browser wird
-- für die Person gemerkt (mehrere möglich); weitere offene Buchungen davon werden mit freigegeben.
-- Ein Handy, das einer anderen Person gehört, bleibt gesperrt. (Mehrfach ausführbar.)
-- =============================================================================

-- Mehrere Handys/Browser je Person
alter table public.stamp_phones drop constraint if exists stamp_phones_pkey;
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'stamp_phones_key_pkey') then
    alter table public.stamp_phones add constraint stamp_phones_key_pkey primary key (key_hash);
  end if;
end $$;
create index if not exists stamp_phones_user_idx on public.stamp_phones (user_id);

alter table public.time_logs
  add column if not exists device_unverified boolean not null default false,
  add column if not exists device_key_hash text;

create or replace function private.time_logs_approval() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_me    uuid := private.current_user_id();
  v_today date := (now() at time zone 'Europe/Berlin')::date;
begin
  -- System / Service-Role (Auto-Checkout, Freigabe per Telegram-Bot): Werte wie übergeben
  if auth.uid() is null then
    if tg_op = 'UPDATE' and new.approval_status is distinct from old.approval_status then
      new.reviewed_at := now();
    end if;
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.created_by  := v_me;
    new.reviewed_by := null;
    new.reviewed_at := null;
    new.review_note := null;
    if new.source = 'manual' and private.is_admin() then
      new.approval_status := 'approved';            -- Nachtrag Admin: sofort gültig
      new.reviewed_by := v_me;
      new.reviewed_at := now();
    elsif new.source = 'manual'
       or (new.recorded_at at time zone 'Europe/Berlin')::date < v_today then
      new.approval_status := 'pending';             -- Nachtrag Leitung / Offline-Sync vom Vortag
    elsif new.device_unverified then
      new.approval_status := 'pending';             -- anderes Handy/Browser: erst nach Freigabe
    else
      new.approval_status := 'approved';            -- Kiosk, selber Tag
    end if;
    return new;
  end if;

  -- UPDATE (per RLS nur Admin): Freigabe/Ablehnung protokollieren
  if new.approval_status is distinct from old.approval_status then
    new.reviewed_by := v_me;
    new.reviewed_at := now();
  end if;
  return new;
end $$;

drop function if exists private.stamp_context(text, text);
create function private.stamp_context(
  p_token text, p_phone_key text,
  out o_device uuid, out o_location uuid, out o_user uuid, out o_registered boolean,
  out o_unverified boolean, out o_key_hash text)
language plpgsql security definer set search_path = '' as $$
declare
  v_net    cidr := private.client_network();
  v_hash   text;
  v_tablet text;
begin
  o_user := private.current_user_id();
  if o_user is null or not exists (select 1 from public.users where id = o_user and is_active) then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;

  select q.device_id, q.location_id into o_device, o_location
  from public.kiosk_qr q
  join public.kiosk_devices k on k.id = q.device_id and k.is_active
  where (q.token = p_token and q.issued_at > now() - interval '90 seconds')
     or (q.prev_token = p_token and q.issued_at > now() - interval '30 seconds');
  if o_device is null then
    raise exception 'QR-Code abgelaufen – bitte den aktuellen Code am Tablet scannen.';
  end if;

  if v_net is null or not exists (
       select 1 from public.kiosk_networks n
       where n.device_id = o_device and n.network = v_net and n.last_seen_at > now() - interval '12 hours') then
    select string_agg(host(n.network), ', ' order by n.last_seen_at desc) into v_tablet
    from public.kiosk_networks n where n.device_id = o_device and n.last_seen_at > now() - interval '12 hours';
    raise exception 'Dein Handy ist nicht im WLAN des Studios. Bitte mit dem Studio-WLAN verbinden (mobile Daten aus) und erneut scannen. [Handy %, Tablet %]',
      coalesce(host(v_net), '?'), coalesce(v_tablet, '?');
  end if;

  if coalesce(length(p_phone_key), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  v_hash := encode(extensions.digest(p_phone_key, 'sha256'), 'hex');
  o_key_hash := v_hash;
  o_registered := false;
  o_unverified := false;
  if exists (select 1 from public.stamp_phones where key_hash = v_hash and user_id <> o_user) then
    raise exception 'Dieses Handy ist bereits für eine andere Person registriert. Bitte mit deinem eigenen Handy stempeln.';
  end if;
  if not exists (select 1 from public.stamp_phones where user_id = o_user) then
    -- erstes Handy: automatisch registrieren, Admins bekommen eine Meldung
    insert into public.stamp_phones (user_id, key_hash) values (o_user, v_hash);
    o_registered := true;
    perform private.call_telegram(jsonb_build_object(
      'type', 'phone_registered',
      'name', (select first_name || ' ' || last_name from public.users where id = o_user),
      'location', (select name from public.locations where id = o_location)));
  elsif not exists (select 1 from public.stamp_phones where user_id = o_user and key_hash = v_hash) then
    -- anderes Handy/Browser (z. B. iPhone: Kamera-Scan öffnet Safari statt der App) → Buchung zur Freigabe
    o_unverified := true;
  end if;
end $$;

create or replace function public.stamp_check(p_token text, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  select * into v_state from private.stamp_state(v_ctx.o_user);
  return jsonb_build_object(
    'location', (select name from public.locations where id = v_ctx.o_location),
    'state', v_state.o_state, 'since', v_state.o_since, 'registered', v_ctx.o_registered,
    'unverified', v_ctx.o_unverified);
end $$;

create or replace function public.stamp(p_token text, p_event public.time_event_type, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
  v_seit  text;
  v_log   public.time_logs;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  select * into v_state from private.stamp_state(v_ctx.o_user);
  v_seit := coalesce(' (seit ' || to_char(v_state.o_since at time zone 'Europe/Berlin', 'HH24:MI') || ')', '');

  if p_event = 'clock_in' and v_state.o_state = 'in' then
    raise exception 'Du bist bereits eingestempelt%.', v_seit;
  elsif p_event = 'clock_in' and v_state.o_state = 'break' then
    raise exception 'Du bist gerade in der Pause%. Bitte „Pause Ende“ wählen.', v_seit;
  elsif p_event = 'break_start' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt. Bitte zuerst „Kommen“ wählen.';
  elsif p_event = 'break_start' and v_state.o_state = 'break' then
    raise exception 'Du bist bereits in der Pause%.', v_seit;
  elsif p_event = 'break_end' and v_state.o_state <> 'break' then
    raise exception 'Du bist gerade nicht in der Pause.';
  elsif p_event = 'clock_out' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt.';
  end if;

  insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, kiosk_device_id,
                                device_unverified, device_key_hash)
  values (v_ctx.o_user, v_ctx.o_location, p_event, now(), 'kiosk', v_ctx.o_device,
          v_ctx.o_unverified, case when v_ctx.o_unverified then v_ctx.o_key_hash end)
  returning * into v_log;

  return jsonb_build_object(
    'id', v_log.id, 'event_type', v_log.event_type, 'recorded_at', v_log.recorded_at,
    'pending', v_log.approval_status = 'pending',
    'location', (select name from public.locations where id = v_ctx.o_location));
end $$;

-- Freigabe einer „anderes Handy“-Buchung → Handy merken, weitere offene Buchungen davon freigeben
create or replace function private.time_logs_trust_device() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.approval_status = 'approved' and old.approval_status = 'pending'
     and new.device_unverified and new.device_key_hash is not null and new.source = 'kiosk' then
    insert into public.stamp_phones (user_id, key_hash) values (new.user_id, new.device_key_hash)
    on conflict do nothing;
    if pg_trigger_depth() = 1 then
      update public.time_logs
         set approval_status = 'approved', review_note = 'Handy freigegeben'
       where user_id = new.user_id and device_key_hash = new.device_key_hash
         and approval_status = 'pending' and id <> new.id;
    end if;
  end if;
  return null;
end $$;
drop trigger if exists trust_device on public.time_logs;
create trigger trust_device after update of approval_status on public.time_logs
  for each row execute function private.time_logs_trust_device();

revoke execute on function public.stamp_check(text, text) from public, anon;
revoke execute on function public.stamp(text, public.time_event_type, text) from public, anon;
grant execute on function public.stamp_check(text, text) to authenticated;
grant execute on function public.stamp(text, public.time_event_type, text) to authenticated;
revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261010120000_vacation_allowances.sql

-- =============================================================================
-- Clock-In · Urlaubsanspruch je Jahr (Admin trägt ihn ein, Standard 20 Tage)
-- =============================================================================
-- * Je Person und Jahr ein Anspruch (z. B. anteilig im Eintrittsjahr). Ohne Eintrag gilt der Standard
--   aus rule_settings.default_vacation_days (20).
-- * Bisherige Werte aus dem Arbeitsvertrag werden fürs laufende Jahr übernommen.
-- * Resturlaub = Anspruch − genommen − eingetragen (zählt runter, sobald Urlaub im Dienstplan steht).
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.rule_settings
  add column if not exists default_vacation_days numeric(4,1) not null default 20
    check (default_vacation_days between 0 and 365);

create table if not exists public.vacation_allowances (
  user_id    uuid not null references public.users (id) on delete cascade,
  year       integer not null check (year between 2000 and 2100),
  days       numeric(4,1) not null check (days between 0 and 365),
  updated_at timestamptz not null default now(),
  primary key (user_id, year)
);
alter table public.vacation_allowances enable row level security;
drop policy if exists vacation_allowances_select on public.vacation_allowances;
drop policy if exists vacation_allowances_write on public.vacation_allowances;
-- sehen: die Person selbst und ihre Leitung; ändern: nur Admin
create policy vacation_allowances_select on public.vacation_allowances for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
create policy vacation_allowances_write on public.vacation_allowances for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
grant select, insert, update, delete on public.vacation_allowances to authenticated;

insert into public.vacation_allowances (user_id, year, days)
select e.user_id, extract(year from now() at time zone 'Europe/Berlin')::integer, e.vacation_days_per_year
from public.employment_details e
where e.vacation_days_per_year is not null
on conflict do nothing;

create or replace function public.vacation_overview(p_year integer)
returns table (user_id uuid, allowance numeric, taken integer, planned integer)
language sql stable security definer set search_path = '' as $$
  select u.id,
         coalesce(a.days, (select r.default_vacation_days from public.rule_settings r), 20),
         count(distinct s.shift_date) filter (where s.shift_date <= (now() at time zone 'Europe/Berlin')::date)::integer,
         count(distinct s.shift_date) filter (where s.shift_date > (now() at time zone 'Europe/Berlin')::date)::integer
  from public.users u
  left join public.vacation_allowances a on a.user_id = u.id and a.year = p_year
  left join public.shifts s on s.user_id = u.id and s.shift_type = 'vacation'
        and s.shift_date >= make_date(p_year, 1, 1) and s.shift_date < make_date(p_year + 1, 1, 1)
  where u.is_active and (u.id = private.current_user_id() or private.manages_user(u.id))
  group by u.id, a.days
$$;


-- >>> 20261011090000_school_import.sql

-- =============================================================================
-- Clock-In · Schul-Abgleich mit dem IST-Bildungspartner-Portal
-- =============================================================================
-- Importierte Schultage werden markiert (import_source = 'ist'), damit der nächste Abgleich sie
-- anpassen oder entfernen kann. Von Hand eingetragene Schultage (import_source leer) bleiben unberührt.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.shifts add column if not exists import_source text;
create index if not exists shifts_import_source_idx on public.shifts (import_source) where import_source is not null;


-- >>> 20261011120000_saturday_auto_free.sql

-- =============================================================================
-- Clock-In · Samstag: automatisch frei
-- =============================================================================
-- 18-Uhr-Abfrage („Was war los?“): Am Samstag arbeitet meist nur eine Person je Studio. Wer am Samstag
-- weder Schicht noch Abwesenheit noch Stempelung hat, gilt automatisch als frei – es wird nur nachgefragt,
-- wenn im eigenen Studio an dem Tag niemand eingestempelt hat. (Mehrfach ausführbar.)
-- =============================================================================

create or replace function public.absence_candidates(p_day date)
returns table (user_id uuid, first_name text, last_name text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  where u.is_active and u.role <> 'admin'
    and (e.employment_start is null or e.employment_start <= p_day)
    and (e.employment_end is null or e.employment_end >= p_day)
    and not exists (
      select 1 from public.shifts s
      where s.user_id = u.id and s.starts_at >= private.berlin_day_start(p_day) and s.starts_at < private.berlin_day_start(p_day + 1))
    and not exists (
      select 1 from public.time_logs t
      where t.user_id = u.id and t.approval_status <> 'rejected'
        and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1))
    and (
      select count(distinct s.shift_date) from public.shifts s
      where s.user_id = u.id
        and s.shift_date between date_trunc('week', p_day)::date and date_trunc('week', p_day)::date + 6
    ) < coalesce(e.work_days_per_week, 5)
    -- Samstag arbeitet meist nur eine Person: alle anderen automatisch frei (keine Frage) –
    -- außer im eigenen Studio hat an dem Tag niemand eingestempelt
    and not (
      extract(isodow from p_day) = 6
      and exists (
        select 1 from public.time_logs t
        where t.location_id = u.home_location_id and t.event_type = 'clock_in' and t.approval_status <> 'rejected'
          and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1)))
  order by u.last_name, u.first_name
$$;

revoke execute on function public.absence_candidates(date) from public, anon, authenticated;
grant execute on function public.absence_candidates(date) to service_role;


-- >>> 20261012090000_herold_shifts.sql

-- =============================================================================
-- Clock-In · Schichttyp „Herold + Schicht“
-- =============================================================================
-- Zwei Teile an einem Tag: erst Herold im Studio Krailling (dort ein- und auschecken), danach die Schicht
-- im eigenen Studio (dort noch einmal ein- und auschecken). Beide Teile sind normale Arbeitsschichten;
-- der Krailling-Teil ist als Herold markiert. Studioleitung trägt beides für ihre Leute ein.
-- * Herold zählt – wie Akquise – nicht als Besetzung des Studios Krailling.
-- * Einstempeln wird bevorzugt der Schicht im selben Studio zugeordnet (auch bei Verspätung).
-- * Krank statt Herold: Eintrag beim Heimatstudio.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.shifts add column if not exists is_herold boolean not null default false;
alter table public.shifts drop constraint if exists shifts_herold_work;
alter table public.shifts add constraint shifts_herold_work
  check (not is_herold or (shift_type = 'work' and not is_acquisition));

-- Einstempeln → passende Schicht: zuerst im selben Studio, dann die mit dem nächsten Beginn
create or replace function private.time_logs_assign_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    public.shifts;
  v_clock_in public.time_logs;
begin
  select * into v_settings from public.rule_settings;

  if new.event_type = 'clock_in' then
    -- passende Arbeitsschicht: Beginn bis 3 Std. später als jetzt, noch nicht vorbei
    select * into v_shift from public.shifts
    where user_id = new.user_id and shift_type = 'work'
      and new.recorded_at >= starts_at - interval '3 hours' and new.recorded_at < ends_at
    order by (location_id is not distinct from new.location_id) desc,
             abs(extract(epoch from starts_at - new.recorded_at))
    limit 1;

    -- keine Schicht → Aushilfsschicht im Dienstplan eintragen (nur für gültige Buchungen)
    if v_shift.id is null and new.approval_status = 'approved' then
      begin
        insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
        values (new.user_id, new.location_id, 'work', new.recorded_at,
                new.recorded_at + make_interval(mins => v_settings.help_shift_minutes),
                'Aushilfsschicht (automatisch eingetragen)')
        returning * into v_shift;
      exception when exclusion_violation then
        v_shift := null;  -- überschneidet sich mit anderer Schicht → ohne Schicht buchen
      end;
    end if;
    new.shift_id := coalesce(new.shift_id, v_shift.id);
    return new;
  end if;

  -- Pause/Gehen gehören zur Schicht des letzten Einstempelns
  if new.shift_id is null then
    select * into v_clock_in from public.time_logs
    where user_id = new.user_id and event_type = 'clock_in' and approval_status <> 'rejected'
      and recorded_at <= new.recorded_at and recorded_at > new.recorded_at - interval '16 hours'
    order by recorded_at desc
    limit 1;
    new.shift_id := v_clock_in.shift_id;
  end if;

  -- Gehen deutlich nach Schichtende → Überstunden brauchen Freigabe
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source <> 'auto_checkout' then
    select * into v_shift from public.shifts where id = new.shift_id;
    if new.recorded_at > v_shift.ends_at + make_interval(mins => v_settings.overtime_threshold_minutes) then
      new.overtime_status := case when new.source = 'manual' and private.is_admin() then 'approved' else 'pending' end;
    else
      new.overtime_status := null;
    end if;
  end if;
  return new;
end $$;

-- Erstes Einstempeln des Tages im Studio – Akquise- und Herold-Stempelungen zählen nicht
create or replace function public.is_first_checkin(p_log_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.time_logs me
    where me.id = p_log_id and me.event_type = 'clock_in' and me.approval_status = 'approved'
      and not exists (select 1 from public.shifts a where a.id = me.shift_id and (a.is_acquisition or a.is_herold))
      and not exists (
        select 1 from public.time_logs t
        where t.location_id = me.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
          and t.id <> me.id
          and t.recorded_at >= private.berlin_day_start((me.recorded_at at time zone 'Europe/Berlin')::date)
          and t.recorded_at <= me.recorded_at
          and not exists (select 1 from public.shifts a where a.id = t.shift_id and (a.is_acquisition or a.is_herold))
      )
  )
$$;

-- Studio noch nicht besetzt? Nur Trainer-Schichten zählen, Akquise und Herold nicht
create or replace function private.staffing_check() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_today    date := (now() at time zone 'Europe/Berlin')::date;
  v_plan     record;
  v_names    jsonb;
  v_count    integer := 0;
begin
  select * into v_settings from public.rule_settings;

  for v_plan in
    select s.location_id, l.name, min(s.starts_at) as first_start
    from public.shifts s
    join public.locations l on l.id = s.location_id and l.is_active
    where s.shift_type = 'work' and not s.is_acquisition and not s.is_herold
      and s.starts_at >= private.berlin_day_start(v_today)
      and s.starts_at < private.berlin_day_start(v_today + 1)
    group by s.location_id, l.name
  loop
    -- erst nach Toleranz + 5 Min. warnen, nicht mehr nach 3 Std.
    continue when now() < v_plan.first_start + make_interval(mins => v_settings.late_tolerance_minutes + 5)
               or now() > v_plan.first_start + interval '3 hours';
    continue when exists (
      select 1 from public.time_logs t
      where t.location_id = v_plan.location_id and t.event_type = 'clock_in' and t.approval_status = 'approved'
        and t.recorded_at >= private.berlin_day_start(v_today)
        and not exists (select 1 from public.shifts a where a.id = t.shift_id and (a.is_acquisition or a.is_herold)));

    insert into public.staffing_alerts (location_id, day) values (v_plan.location_id, v_today)
    on conflict do nothing;
    continue when not found;  -- heute schon gewarnt

    select jsonb_agg(u.first_name || ' ' || u.last_name order by u.first_name) into v_names
    from public.shifts s join public.users u on u.id = s.user_id
    where s.location_id = v_plan.location_id and s.shift_type = 'work' and not s.is_acquisition and not s.is_herold
      and s.starts_at = v_plan.first_start;

    perform private.call_telegram(jsonb_build_object(
      'type', 'studio_unstaffed',
      'location', v_plan.name,
      'start', to_char(v_plan.first_start at time zone 'Europe/Berlin', 'HH24:MI'),
      'names', coalesce(v_names, '[]'::jsonb)));
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- Krank statt Schicht: Herold-Markierung entfällt, Eintrag (wie bei Akquise) beim Heimatstudio
create or replace function public.report_sick(p_shift_id uuid, p_from timestamptz default null) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_shift public.shifts;
  v_from  timestamptz;
  v_loc   uuid;
  v_id    uuid;
begin
  select * into v_shift from public.shifts where id = p_shift_id for update;
  if not found or v_shift.shift_type <> 'work' then
    raise exception 'Nur geplante Schichten können gegen Krank getauscht werden.';
  end if;
  if not (private.can_plan_shift(v_shift.location_id, v_shift.user_id, v_shift.is_acquisition)
          or private.manages_user(v_shift.user_id)) then
    raise exception 'Dafür fehlt die Berechtigung.' using errcode = '42501';
  end if;
  v_from := greatest(coalesce(p_from, v_shift.starts_at), v_shift.starts_at);
  if v_from >= v_shift.ends_at then
    raise exception '„Krank ab“ muss vor dem Schichtende liegen.';
  end if;
  -- Krank-Eintrag beim Studio der Schicht; Akquise, Herold oder fremdes Studio → beim Heimatstudio
  v_loc := case when v_shift.is_acquisition or v_shift.is_herold or not private.manages_location(v_shift.location_id)
                then null else v_shift.location_id end;

  if v_from = v_shift.starts_at then
    update public.shifts
       set shift_type = 'sick', is_acquisition = false, is_herold = false, location_id = v_loc,
           note = 'Krank statt Schicht', credit_share = 1, from_shift = true
     where id = p_shift_id
    returning id into v_id;
  else
    update public.shifts set ends_at = v_from where id = p_shift_id;
    insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by, credit_share, from_shift)
    values (v_shift.user_id, v_loc, 'sick', v_from, v_shift.ends_at, 'Krank statt Schicht', private.current_user_id(),
            round((extract(epoch from v_shift.ends_at - v_from) / extract(epoch from v_shift.ends_at - v_shift.starts_at))::numeric, 3), true)
    returning id into v_id;
  end if;
  return v_id;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261012120000_school_7h_day_off.sql

-- =============================================================================
-- Clock-In · Schule 7 Std. · „Frei“ für Vollzeitkräfte
-- =============================================================================
-- * Schule zählt je Tag pauschal 7 Std. (rule_settings.school_credit_minutes) – für alle, auch Azubis
--   (bisher Wochenstunden ÷ 5,25, z. B. 7:37 Std.). Krank/Urlaub bleiben wie gehabt.
-- * Neuer Eintrag „Frei“ (day_off): bewusst freier Tag, zählt keine Stunden; der Dienstplan zeigt
--   Mitarbeiter ohne Eintrag unter „Noch ohne Schicht“ – Vollzeitkräfte lassen sich dort auf frei setzen.
--   Wer frei hat, wird um 18 Uhr nicht nachgefragt.
-- (Mehrfach ausführbar. Der neue Wert wird hier nur als Text verglichen – so läuft alles in einem Durchgang.)
-- =============================================================================

alter type public.shift_type add value if not exists 'day_off';

alter table public.rule_settings
  add column if not exists school_credit_minutes integer not null default 420
    check (school_credit_minutes between 0 and 720);

create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub (Frei: 0)
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Schule pauschal (7 Std., für alle); sonst Azubis Tagesanteil (höchstens ein Tag),
    -- sonst Pauschale bzw. Schichtdauer. „Frei“ zählt nichts.
    select (array_agg(s.shift_type order by s.starts_at))[1],
           round(case when bool_or(s.shift_type::text = 'vocational_school')
                      then v_settings.school_credit_minutes
                      when v_daily is null
                      -- ganzer Tag pauschal (höchstens einmal), Krank statt Schicht mit der Schichtdauer
                      then least(count(*) filter (where not s.from_shift and s.shift_type::text <> 'day_off'), 1)
                             * v_settings.absence_credit_minutes
                           + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                      else least(coalesce(sum(s.credit_share) filter (where s.shift_type::text <> 'day_off'), 0), 1)
                             * v_daily end)::integer
      into absence, credit_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          if v_prev_end is not null and v_start > v_prev_end then
            v_gaps := v_gaps + floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);
    return next;
  end loop;
end $$;


-- >>> 20261012150000_monthly_report_network.sql

-- =============================================================================
-- Clock-In · Netz-Check lockerer · Monatsübersicht per Mail
-- =============================================================================
-- * Stempeln per Handy: Handy und Tablet müssen nicht mehr exakt dieselbe öffentliche IPv4-Adresse haben,
--   es reicht derselbe Adressbereich (/16, z. B. 93.104.x.x). Grund: Anbieter wie M-net vergeben Adressen
--   aus einem gemeinsamen Pool (CGNAT) – Geräte im selben WLAN erscheinen dann mit verschiedenen Adressen.
--   IPv6 bleibt beim /64-Netz des Studios. Der QR-Code (90 Sek. gültig) bleibt der eigentliche Nachweis.
-- * Monatsübersicht: am 1. jedes Monats (7 Uhr) Mail an rule_settings.monthly_report_email mit Vormonat,
--   aktuellem und kommendem Monat – alle Schichten mit Zeiten, Abwesenheiten, Urlaub genommen/übrig.
--   Versand über die Telegram-Function (Resend, Secret RESEND_API_KEY).
-- (Mehrfach ausführbar.)
-- =============================================================================

-- Gleiches Netz? IPv4: gleicher /16-Bereich, IPv6: gleiches /64-Netz
create or replace function private.same_network(a cidr, b cidr) returns boolean
language sql immutable set search_path = '' as $$
  select family(a) = family(b)
     and set_masklen(a, case when family(a) = 4 then 16 else 64 end)
       = set_masklen(b, case when family(b) = 4 then 16 else 64 end)
$$;

create or replace function private.stamp_context(
  p_token text, p_phone_key text,
  out o_device uuid, out o_location uuid, out o_user uuid, out o_registered boolean,
  out o_unverified boolean, out o_key_hash text)
language plpgsql security definer set search_path = '' as $$
declare
  v_net    cidr := private.client_network();
  v_hash   text;
  v_tablet text;
begin
  o_user := private.current_user_id();
  if o_user is null or not exists (select 1 from public.users where id = o_user and is_active) then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;

  select q.device_id, q.location_id into o_device, o_location
  from public.kiosk_qr q
  join public.kiosk_devices k on k.id = q.device_id and k.is_active
  where (q.token = p_token and q.issued_at > now() - interval '90 seconds')
     or (q.prev_token = p_token and q.issued_at > now() - interval '30 seconds');
  if o_device is null then
    raise exception 'QR-Code abgelaufen – bitte den aktuellen Code am Tablet scannen.';
  end if;

  if v_net is null or not exists (
       select 1 from public.kiosk_networks n
       where n.device_id = o_device and private.same_network(n.network, v_net)
         and n.last_seen_at > now() - interval '12 hours') then
    select string_agg(host(n.network), ', ' order by n.last_seen_at desc) into v_tablet
    from public.kiosk_networks n where n.device_id = o_device and n.last_seen_at > now() - interval '12 hours';
    raise exception 'Dein Handy ist nicht im WLAN des Studios. Bitte mit dem Studio-WLAN verbinden (mobile Daten aus) und erneut scannen. [Handy %, Tablet %]',
      coalesce(host(v_net), '?'), coalesce(v_tablet, '?');
  end if;

  if coalesce(length(p_phone_key), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  v_hash := encode(extensions.digest(p_phone_key, 'sha256'), 'hex');
  o_key_hash := v_hash;
  o_registered := false;
  o_unverified := false;
  if exists (select 1 from public.stamp_phones where key_hash = v_hash and user_id <> o_user) then
    raise exception 'Dieses Handy ist bereits für eine andere Person registriert. Bitte mit deinem eigenen Handy stempeln.';
  end if;
  if not exists (select 1 from public.stamp_phones where user_id = o_user) then
    -- erstes Handy: automatisch registrieren, Admins bekommen eine Meldung
    insert into public.stamp_phones (user_id, key_hash) values (o_user, v_hash);
    o_registered := true;
    perform private.call_telegram(jsonb_build_object(
      'type', 'phone_registered',
      'name', (select first_name || ' ' || last_name from public.users where id = o_user),
      'location', (select name from public.locations where id = o_location)));
  elsif not exists (select 1 from public.stamp_phones where user_id = o_user and key_hash = v_hash) then
    -- anderes Handy/Browser (z. B. iPhone: Kamera-Scan öffnet Safari statt der App) → Buchung zur Freigabe
    o_unverified := true;
  end if;
end $$;

alter table public.rule_settings
  add column if not exists monthly_report_email text default 'gf@bsnewfitness.de',
  add column if not exists monthly_report_hour integer not null default 7 check (monthly_report_hour between 0 and 23);

-- Daten der Monatsübersicht (nur Service-Role / Telegram-Function): p_month = 1. des aktuellen Monats
create or replace function public.monthly_report(p_month date)
returns jsonb
language sql stable security definer set search_path = '' as $$
  with bounds as (
    select (date_trunc('month', p_month) - interval '1 month')::date as d_from,
           (date_trunc('month', p_month) + interval '2 months')::date as d_to,
           (now() at time zone 'Europe/Berlin')::date as today
  ),
  people as (
    select u.id, u.first_name, u.last_name, u.role, l.name as studio, e.weekly_target_minutes
    from public.users u
    left join public.locations l on l.id = u.home_location_id
    left join public.employment_details e on e.user_id = u.id
    where u.is_active and u.role <> 'admin'
  ),
  entries as (
    select s.user_id, s.shift_type::text as type, s.starts_at, s.ends_at, s.note, s.is_acquisition,
           coalesce(s.is_herold, false) as is_herold, l.name as studio,
           (s.starts_at at time zone 'Europe/Berlin')::date as day
    from public.shifts s
    join people p on p.id = s.user_id
    left join public.locations l on l.id = s.location_id, bounds b
    where s.starts_at >= private.berlin_day_start(b.d_from) and s.starts_at < private.berlin_day_start(b.d_to)
  ),
  years as (
    select distinct extract(year from d)::integer as y
    from bounds b, generate_series(b.d_from, b.d_to - 1, interval '1 month') d
  ),
  vacation as (
    select p.id as user_id, y.y as year,
           coalesce(a.days, (select r.default_vacation_days from public.rule_settings r), 20) as allowance,
           count(distinct s.shift_date) filter (where s.shift_date <= b.today) as taken,
           count(distinct s.shift_date) filter (where s.shift_date > b.today) as planned
    from people p cross join years y cross join bounds b
    left join public.vacation_allowances a on a.user_id = p.id and a.year = y.y
    left join public.shifts s on s.user_id = p.id and s.shift_type = 'vacation'
          and s.shift_date >= make_date(y.y, 1, 1) and s.shift_date < make_date(y.y + 1, 1, 1)
    group by p.id, y.y, a.days
  )
  select jsonb_build_object(
    'from', (select d_from from bounds),
    'to', (select d_to from bounds),
    'today', (select today from bounds),
    'people', coalesce((select jsonb_agg(to_jsonb(p) order by p.studio nulls last, p.first_name, p.last_name) from people p), '[]'),
    'entries', coalesce((select jsonb_agg(to_jsonb(e) order by e.starts_at) from entries e), '[]'),
    'vacation', coalesce((select jsonb_agg(to_jsonb(v) order by v.year) from vacation v), '[]')
  )
$$;
revoke execute on function public.monthly_report(date) from public, anon, authenticated;
grant execute on function public.monthly_report(date) to service_role;

-- Stündlich: … + am 1. des Monats die Monatsübersicht
create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_hour     integer := extract(hour from v_local);
begin
  select * into v_settings from public.rule_settings;
  if v_hour = v_settings.auto_checkout_hour then
    perform private.auto_checkout();
  end if;
  if v_hour = v_settings.absence_check_hour then
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_local::date));
  end if;
  if extract(isodow from v_local) = v_settings.weekly_report_dow and v_hour = v_settings.weekly_report_hour then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_local)::date, 'to', v_local::date));
  end if;
  if extract(day from v_local) = 1 and v_hour = v_settings.monthly_report_hour
     and coalesce(v_settings.monthly_report_email, '') <> '' then
    perform private.call_telegram(jsonb_build_object('type', 'monthly_report', 'month', date_trunc('month', v_local)::date));
  end if;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261013090000_pc_terminals.sql

-- =============================================================================
-- Clock-In · PC als zweites Terminal je Studio · Stempeln nur mit dem eigenen Handy
-- =============================================================================
-- * Am PC die App öffnen → „PC als Terminal einrichten“ → mit dem eigenen Clock-In-Zugang anmelden, Studio
--   wählen → Anfrage. Tobias/Dominik sagen per Telegram-Button (oder in Einstellungen) „Ja, passt“ – dann
--   legt die Telegram-Function das Terminal-Konto an und der PC zeigt den QR-Code wie das Tablet.
--   Die persönliche Anmeldung am PC wird direkt nach der Anfrage wieder beendet.
-- * Stempeln nur noch vom Handy (Browser-Kennung „Mobile“/iPhone): Am Studio-PC oder -Tablet – auch per
--   Kamera auf den QR-Code des anderen Geräts – geht es nicht. Jeder nimmt sein eigenes Handy.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.kiosk_devices add column if not exists kind text not null default 'tablet';
alter table public.kiosk_devices drop constraint if exists kiosk_devices_kind;
alter table public.kiosk_devices add constraint kiosk_devices_kind check (kind in ('tablet', 'pc'));

-- Anfragen: Passwort nur bis zum Anlegen des Kontos, danach gelöscht. Kein direkter Zugriff (nur Funktionen).
create table if not exists public.terminal_requests (
  id           uuid primary key default gen_random_uuid(),
  name         text not null check (length(name) between 2 and 40),
  location_id  uuid not null references public.locations (id) on delete cascade,
  requested_by uuid references public.users (id) on delete set null,
  secret_hash  text not null,
  password     text,
  status       text not null default 'pending' check (status in ('pending', 'approved', 'ready', 'rejected')),
  username     text,
  device_id    uuid references public.kiosk_devices (id) on delete set null,
  decided_by   uuid references public.users (id) on delete set null,
  created_at   timestamptz not null default now(),
  decided_at   timestamptz
);
alter table public.terminal_requests enable row level security;
revoke all on public.terminal_requests from anon, authenticated;

-- Handy? (Browser-Kennung; ohne Kennung nicht sperren)
create or replace function private.is_phone() returns boolean
language sql stable set search_path = '' as $$
  select coalesce(lower(nullif(current_setting('request.headers', true), '')::jsonb ->> 'user-agent'), '') ~ '(mobi|iphone|ipod)'
      or coalesce(nullif(current_setting('request.headers', true), '')::jsonb ->> 'user-agent', '') = ''
$$;

create or replace function private.stamp_context(
  p_token text, p_phone_key text,
  out o_device uuid, out o_location uuid, out o_user uuid, out o_registered boolean,
  out o_unverified boolean, out o_key_hash text)
language plpgsql security definer set search_path = '' as $$
declare
  v_net    cidr := private.client_network();
  v_hash   text;
  v_tablet text;
begin
  o_user := private.current_user_id();
  if o_user is null or not exists (select 1 from public.users where id = o_user and is_active) then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  -- nur mit dem eigenen Handy – nicht am Studio-PC oder -Tablet (auch nicht mit deren Kamera)
  if not private.is_phone() then
    raise exception 'Stempeln geht nur mit deinem eigenen Handy – nicht am PC oder Tablet. (Am Handy? Dann im Browser „Desktop-Version“ ausschalten.)';
  end if;

  select q.device_id, q.location_id into o_device, o_location
  from public.kiosk_qr q
  join public.kiosk_devices k on k.id = q.device_id and k.is_active
  where (q.token = p_token and q.issued_at > now() - interval '90 seconds')
     or (q.prev_token = p_token and q.issued_at > now() - interval '30 seconds');
  if o_device is null then
    raise exception 'QR-Code abgelaufen – bitte den aktuellen Code am Tablet scannen.';
  end if;

  if v_net is null or not exists (
       select 1 from public.kiosk_networks n
       where n.device_id = o_device and private.same_network(n.network, v_net)
         and n.last_seen_at > now() - interval '12 hours') then
    select string_agg(host(n.network), ', ' order by n.last_seen_at desc) into v_tablet
    from public.kiosk_networks n where n.device_id = o_device and n.last_seen_at > now() - interval '12 hours';
    raise exception 'Dein Handy ist nicht im WLAN des Studios. Bitte mit dem Studio-WLAN verbinden (mobile Daten aus) und erneut scannen. [Handy %, Tablet %]',
      coalesce(host(v_net), '?'), coalesce(v_tablet, '?');
  end if;

  if coalesce(length(p_phone_key), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  v_hash := encode(extensions.digest(p_phone_key, 'sha256'), 'hex');
  o_key_hash := v_hash;
  o_registered := false;
  o_unverified := false;
  if exists (select 1 from public.stamp_phones where key_hash = v_hash and user_id <> o_user) then
    raise exception 'Dieses Handy ist bereits für eine andere Person registriert. Bitte mit deinem eigenen Handy stempeln.';
  end if;
  if not exists (select 1 from public.stamp_phones where user_id = o_user) then
    -- erstes Handy: automatisch registrieren, Admins bekommen eine Meldung
    insert into public.stamp_phones (user_id, key_hash) values (o_user, v_hash);
    o_registered := true;
    perform private.call_telegram(jsonb_build_object(
      'type', 'phone_registered',
      'name', (select first_name || ' ' || last_name from public.users where id = o_user),
      'location', (select name from public.locations where id = o_location)));
  elsif not exists (select 1 from public.stamp_phones where user_id = o_user and key_hash = v_hash) then
    -- anderes Handy/Browser (z. B. iPhone: Kamera-Scan öffnet Safari statt der App) → Buchung zur Freigabe
    o_unverified := true;
  end if;
end $$;

-- PC fragt an (angemeldete Person, egal welche Rolle); Admins bekommen die Anfrage per Telegram
create or replace function public.request_terminal(p_name text, p_location_id uuid, p_secret text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_me uuid := private.current_user_id();
  v_id uuid;
begin
  if v_me is null or not exists (select 1 from public.users where id = v_me and is_active) then
    raise exception 'Bitte mit deinem Clock-In-Zugang anmelden.';
  end if;
  if coalesce(length(p_secret), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  if not exists (select 1 from public.locations where id = p_location_id and is_active) then
    raise exception 'Studio nicht gefunden.';
  end if;
  if (select count(*) from public.terminal_requests where status = 'pending' and created_at > now() - interval '1 day') >= 10 then
    raise exception 'Zu viele offene Anfragen – bitte erst freigeben oder ablehnen lassen.';
  end if;
  insert into public.terminal_requests (name, location_id, requested_by, secret_hash, password)
  values (trim(p_name), p_location_id, v_me, encode(extensions.digest(p_secret, 'sha256'), 'hex'), p_secret)
  returning id into v_id;
  perform private.call_telegram(jsonb_build_object('type', 'terminal_request', 'id', v_id));
  return v_id;
end $$;
revoke execute on function public.request_terminal(text, uuid, text) from public, anon;
grant execute on function public.request_terminal(text, uuid, text) to authenticated;

-- PC fragt nach (ohne Anmeldung, nur mit seinem Schlüssel)
create or replace function public.terminal_request_status(p_id uuid, p_secret text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('status', r.status, 'username', case when r.status = 'ready' then r.username end,
                            'location', l.name, 'name', r.name)
  from public.terminal_requests r join public.locations l on l.id = r.location_id
  where r.id = p_id and r.secret_hash = encode(extensions.digest(coalesce(p_secret, ''), 'sha256'), 'hex')
$$;
revoke execute on function public.terminal_request_status(uuid, text) from public;
grant execute on function public.terminal_request_status(uuid, text) to anon, authenticated;

-- Offene Anfragen (Admin, Einstellungen)
create or replace function public.open_terminal_requests()
returns table (id uuid, name text, location_id uuid, location_name text, requested_by text, created_at timestamptz, status text)
language sql stable security definer set search_path = '' as $$
  select r.id, r.name, r.location_id, l.name, u.first_name || ' ' || u.last_name, r.created_at, r.status
  from public.terminal_requests r
  join public.locations l on l.id = r.location_id
  left join public.users u on u.id = r.requested_by
  where private.is_admin() and r.status in ('pending', 'approved') and r.created_at > now() - interval '7 days'
  order by r.created_at
$$;
revoke execute on function public.open_terminal_requests() from public, anon;
grant execute on function public.open_terminal_requests() to authenticated;

-- Admin entscheidet in der App: Ja → Konto legt die Telegram-Function an; Nein → Anfrage verworfen
create or replace function public.decide_terminal_request(p_id uuid, p_approve boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_admin() then
    raise exception 'Nur Admins können Terminals freigeben.' using errcode = '42501';
  end if;
  update public.terminal_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         password = case when p_approve then password end,
         decided_by = private.current_user_id(), decided_at = now()
   where id = p_id and status = 'pending';
  if not found then
    raise exception 'Anfrage ist schon entschieden.';
  end if;
  if p_approve then
    perform private.call_telegram(jsonb_build_object('type', 'terminal_create', 'id', p_id));
  end if;
end $$;
revoke execute on function public.decide_terminal_request(uuid, boolean) from public, anon;
grant execute on function public.decide_terminal_request(uuid, boolean) to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261013120000_monthly_report_v2.sql

-- =============================================================================
-- Clock-In · Monatsbericht 2.0 (Daten)
-- =============================================================================
-- Zusätzlich zum Dienstplan der drei Monate liefert monthly_report jetzt die Auswertung des Vormonats:
-- je Mitarbeiter und Tag Ist/Gutschrift/Verspätung (wie im Portal, work_day_summary), Verspätungen der
-- letzten 3 Monate, Krankheitstage im Jahr, Vertragsdaten (Wochenstunden, Ein-/Austritt) und die Regeln.
-- Daraus baut die Telegram-Function Kennzahlen, Studio-Tabellen, Wochenübersicht und Excel-Stundenzettel.
-- (Mehrfach ausführbar.)
-- =============================================================================

create or replace function public.monthly_report(p_month date)
returns jsonb
language sql stable security definer set search_path = '' as $$
  with bounds as (
    select (date_trunc('month', p_month) - interval '1 month')::date as d_from,      -- Vormonat
           (date_trunc('month', p_month))::date - 1                as d_last,       -- letzter Tag Vormonat
           (date_trunc('month', p_month) - interval '3 months')::date as d_trend,   -- Trend: 3 Monate
           (date_trunc('month', p_month) + interval '2 months')::date as d_to,
           (now() at time zone 'Europe/Berlin')::date as today
  ),
  people as (
    select u.id, u.first_name, u.last_name, u.role, l.name as studio,
           e.weekly_target_minutes, e.work_days_per_week, e.employment_start, e.employment_end
    from public.users u
    left join public.locations l on l.id = u.home_location_id
    left join public.employment_details e on e.user_id = u.id
    where u.is_active and u.role <> 'admin'
  ),
  entries as (
    select s.user_id, s.shift_type::text as type, s.starts_at, s.ends_at, s.note, s.is_acquisition,
           coalesce(s.is_herold, false) as is_herold, l.name as studio,
           (s.starts_at at time zone 'Europe/Berlin')::date as day
    from public.shifts s
    join people p on p.id = s.user_id
    left join public.locations l on l.id = s.location_id, bounds b
    where s.starts_at >= private.berlin_day_start(b.d_from) and s.starts_at < private.berlin_day_start(b.d_to)
  ),
  -- Tagesauswertung der letzten 3 Monate (Detail nur Vormonat, davor nur für den Verspätungs-Trend)
  days as (
    select p.id as user_id, d.*
    from people p cross join bounds b
    cross join lateral public.work_day_summary(p.id, b.d_trend, b.d_last) d
  ),
  years as (
    select distinct extract(year from d)::integer as y
    from bounds b, generate_series(b.d_from, b.d_to - 1, interval '1 month') d
  ),
  vacation as (
    select p.id as user_id, y.y as year,
           coalesce(a.days, (select r.default_vacation_days from public.rule_settings r), 20) as allowance,
           count(distinct s.shift_date) filter (where s.shift_date <= b.today) as taken,
           count(distinct s.shift_date) filter (where s.shift_date > b.today) as planned
    from people p cross join years y cross join bounds b
    left join public.vacation_allowances a on a.user_id = p.id and a.year = y.y
    left join public.shifts s on s.user_id = p.id and s.shift_type = 'vacation'
          and s.shift_date >= make_date(y.y, 1, 1) and s.shift_date < make_date(y.y + 1, 1, 1)
    group by p.id, y.y, a.days
  ),
  sick_year as (
    select s.user_id, count(distinct s.shift_date) as days
    from public.shifts s cross join bounds b
    where s.shift_type = 'sick' and s.shift_date >= make_date(extract(year from b.d_last)::integer, 1, 1)
      and s.shift_date <= b.d_last
    group by s.user_id
  )
  select jsonb_build_object(
    'from', (select d_from from bounds),
    'to', (select d_to from bounds),
    'trend_from', (select d_trend from bounds),
    'today', (select today from bounds),
    'settings', (select jsonb_build_object('absence_credit_minutes', r.absence_credit_minutes,
                                           'absence_week_days', r.absence_week_days,
                                           'school_credit_minutes', r.school_credit_minutes,
                                           'late_tolerance_minutes', r.late_tolerance_minutes)
                 from public.rule_settings r),
    'people', coalesce((select jsonb_agg(to_jsonb(p) order by p.studio nulls last, p.first_name, p.last_name) from people p), '[]'),
    'entries', coalesce((select jsonb_agg(to_jsonb(e) order by e.starts_at) from entries e), '[]'),
    'days', coalesce((select jsonb_agg(jsonb_build_object(
               'user_id', d.user_id, 'day', d.day, 'planned', d.planned_minutes, 'worked', d.worked_minutes,
               'break', d.break_minutes, 'credit', d.credit_minutes, 'absence', d.absence, 'late', d.late_minutes,
               'ot_pending', d.overtime_pending_minutes, 'ot_approved', d.overtime_approved_minutes, 'open', d.open_session)
             order by d.user_id, d.day)
             from days d
             where d.planned_minutes > 0 or d.worked_minutes > 0 or d.credit_minutes > 0 or d.late_minutes > 0
                or d.absence is not null or d.open_session), '[]'),
    'vacation', coalesce((select jsonb_agg(to_jsonb(v) order by v.year) from vacation v), '[]'),
    'sick_year', coalesce((select jsonb_object_agg(s.user_id, s.days) from sick_year s), '{}')
  )
$$;
revoke execute on function public.monthly_report(date) from public, anon, authenticated;
grant execute on function public.monthly_report(date) to service_role;


-- >>> 20261018090000_split_shifts.sql

-- =============================================================================
-- Clock-In · Split-Schichten: früher gehen (krank / wenig los), Schule/Prüfung + Schicht, Splitschicht
-- =============================================================================
-- * Gehen mehr als 30 Min. vor Schichtende (rule_settings.early_leave_minutes): das Handy fragt nach dem Grund
--   („wenig los / weniger Trainings“ oder „krank“), Tobias/Dominik entscheiden per Telegram:
--     krank        → ab dem Gehen „Krank statt Schicht“ (wie Krank ab Uhrzeit, Gutschrift für den Rest)
--     wenig los OK → zählt bis Schichtende
--     abgelehnt    → nur die gearbeitete Zeit zählt (Minusstunden)
-- * Schule/Nachprüfung + Schicht: Schul-Eintrag mit Uhrzeit (credit_by_time) zählt mit seiner Dauer statt
--   pauschal 7 Std.; Urlaub/Krank am selben Tag werden zusätzlich angerechnet.
-- * Splitschicht (zwei Zeiten im selben Studio) = zwei normale Schichten, je ein- und auschecken.
-- * Gesetzliche Pausen (§ 4 ArbZG) über den ganzen Tag: mehr als 6 Std. → 30 Min., mehr als 9 Std. → 45 Min.;
--   gestempelte Pausen und Lücken zwischen den Teilen zählen mit, Lücken aber erst ab 15 Min. am Stück.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.rule_settings
  add column if not exists early_leave_minutes integer not null default 30 check (early_leave_minutes between 5 and 240);

alter table public.time_logs
  add column if not exists early_reason text,
  add column if not exists early_status text,
  add column if not exists early_reviewed_by uuid references public.users (id) on delete set null,
  add column if not exists early_reviewed_at timestamptz;
alter table public.time_logs drop constraint if exists time_logs_early;
alter table public.time_logs add constraint time_logs_early
  check ((early_reason is null or early_reason in ('slow', 'sick'))
     and (early_status is null or early_status in ('pending', 'approved', 'sick', 'rejected')));

alter table public.shifts add column if not exists credit_by_time boolean not null default false;
alter table public.shifts drop constraint if exists shifts_credit_by_time;
alter table public.shifts add constraint shifts_credit_by_time check (not credit_by_time or shift_type::text = 'vocational_school');

-- Neuer optionaler Grund beim Gehen (alte App-Versionen rufen weiter mit 3 Werten auf)
drop function if exists public.stamp(text, public.time_event_type, text);
create or replace function public.stamp(p_token text, p_event public.time_event_type, p_phone_key text,
                                        p_early_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
  v_seit  text;
  v_log   public.time_logs;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  select * into v_state from private.stamp_state(v_ctx.o_user);
  v_seit := coalesce(' (seit ' || to_char(v_state.o_since at time zone 'Europe/Berlin', 'HH24:MI') || ')', '');

  if p_event = 'clock_in' and v_state.o_state = 'in' then
    raise exception 'Du bist bereits eingestempelt%.', v_seit;
  elsif p_event = 'clock_in' and v_state.o_state = 'break' then
    raise exception 'Du bist gerade in der Pause%. Bitte „Pause Ende“ wählen.', v_seit;
  elsif p_event = 'break_start' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt. Bitte zuerst „Kommen“ wählen.';
  elsif p_event = 'break_start' and v_state.o_state = 'break' then
    raise exception 'Du bist bereits in der Pause%.', v_seit;
  elsif p_event = 'break_end' and v_state.o_state <> 'break' then
    raise exception 'Du bist gerade nicht in der Pause.';
  elsif p_event = 'clock_out' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt.';
  end if;

  insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, kiosk_device_id,
                                device_unverified, device_key_hash, early_reason)
  values (v_ctx.o_user, v_ctx.o_location, p_event, now(), 'kiosk', v_ctx.o_device,
          v_ctx.o_unverified, case when v_ctx.o_unverified then v_ctx.o_key_hash end,
          case when p_event = 'clock_out' and p_early_reason in ('slow', 'sick') then p_early_reason end)
  returning * into v_log;

  return jsonb_build_object(
    'id', v_log.id, 'event_type', v_log.event_type, 'recorded_at', v_log.recorded_at,
    'pending', v_log.approval_status = 'pending',
    'early', v_log.early_status = 'pending',
    'location', (select name from public.locations where id = v_ctx.o_location));
end $$;

create or replace function private.time_logs_assign_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    public.shifts;
  v_clock_in public.time_logs;
begin
  select * into v_settings from public.rule_settings;

  if new.event_type = 'clock_in' then
    -- passende Arbeitsschicht: Beginn bis 3 Std. später als jetzt, noch nicht vorbei
    select * into v_shift from public.shifts
    where user_id = new.user_id and shift_type = 'work'
      and new.recorded_at >= starts_at - interval '3 hours' and new.recorded_at < ends_at
    order by (location_id is not distinct from new.location_id) desc,
             abs(extract(epoch from starts_at - new.recorded_at))
    limit 1;

    -- keine Schicht → Aushilfsschicht im Dienstplan eintragen (nur für gültige Buchungen)
    if v_shift.id is null and new.approval_status = 'approved' then
      begin
        insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
        values (new.user_id, new.location_id, 'work', new.recorded_at,
                new.recorded_at + make_interval(mins => v_settings.help_shift_minutes),
                'Aushilfsschicht (automatisch eingetragen)')
        returning * into v_shift;
      exception when exclusion_violation then
        v_shift := null;  -- überschneidet sich mit anderer Schicht → ohne Schicht buchen
      end;
    end if;
    new.shift_id := coalesce(new.shift_id, v_shift.id);
    new.early_status := null;
    new.early_reason := null;
    return new;
  end if;

  -- Pause/Gehen gehören zur Schicht des letzten Einstempelns
  if new.shift_id is null then
    select * into v_clock_in from public.time_logs
    where user_id = new.user_id and event_type = 'clock_in' and approval_status <> 'rejected'
      and recorded_at <= new.recorded_at and recorded_at > new.recorded_at - interval '16 hours'
    order by recorded_at desc
    limit 1;
    new.shift_id := v_clock_in.shift_id;
  end if;

  -- Gehen deutlich vor Schichtende (Handy/Tablet) → Freigabe: krank, wenig los oder Minusstunden
  new.early_status := null;
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source in ('kiosk', 'offline_sync') then
    select * into v_shift from public.shifts where id = new.shift_id;
    if v_shift.shift_type = 'work'
       and new.recorded_at < v_shift.ends_at - make_interval(mins => v_settings.early_leave_minutes) then
      new.early_status := 'pending';
    end if;
  end if;
  if new.early_status is null then
    new.early_reason := null;
  end if;

  -- Gehen deutlich nach Schichtende → Überstunden brauchen Freigabe
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source <> 'auto_checkout' then
    select * into v_shift from public.shifts where id = new.shift_id;
    if new.recorded_at > v_shift.ends_at + make_interval(mins => v_settings.overtime_threshold_minutes) then
      new.overtime_status := case when new.source = 'manual' and private.is_admin() then 'approved' else 'pending' end;
    else
      new.overtime_status := null;
    end if;
  end if;
  return new;
end $$;

create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub (Frei: 0)
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Schule pauschal (7 Std., für alle); sonst Azubis Tagesanteil (höchstens ein Tag),
    -- sonst Pauschale bzw. Schichtdauer. „Frei“ zählt nichts.
    select (array_agg(s.shift_type order by s.starts_at))[1],
           round(
             -- Schule: ganzer Tag pauschal 7 Std.; Teil-Tag (Schule/Prüfung + Schicht) mit der Dauer
             case when bool_or(s.shift_type::text = 'vocational_school' and not s.credit_by_time)
                  then v_settings.school_credit_minutes
                  else coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60)
                                  filter (where s.shift_type::text = 'vocational_school' and s.credit_by_time), 0) end
             -- Urlaub/Krank: Azubis Tagesanteil (höchstens ein Tag), sonst Pauschale bzw. Schichtdauer
             + case when v_daily is null
                    then least(count(*) filter (where not s.from_shift and s.shift_type::text in ('vacation', 'sick')), 1)
                           * v_settings.absence_credit_minutes
                         + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                    else least(coalesce(sum(s.credit_share) filter (where s.shift_type::text in ('vacation', 'sick')), 0), 1)
                           * v_daily end)::integer
      into absence, credit_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status, t.early_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        -- früher gegangen, freigegeben („wenig los“) → zählt bis Schichtende
        if v_shift.id is not null and ev.early_status = 'approved' and ev.recorded_at < v_shift.ends_at then
          v_end := v_shift.ends_at;
        end if;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          -- Lücke zwischen zwei Einsätzen (Splitschicht, Herold + Schicht …) zählt als Pause,
          -- aber nur ab 15 Min. am Stück (Ruhepause nach § 4 ArbZG)
          if v_prev_end is not null and v_start > v_prev_end then
            v_minutes := floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
            if v_minutes >= v_settings.min_break_minutes then
              v_gaps := v_gaps + v_minutes;
            end if;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);
    return next;
  end loop;
end $$;

-- Entscheidung (Telegram-Function mit Service-Role oder Admin in der App)
create or replace function public.decide_early_leave(p_log_id uuid, p_decision text, p_reviewer uuid default null)
returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_log   public.time_logs;
  v_shift public.shifts;
  v_by    uuid := coalesce(private.current_user_id(), p_reviewer);
begin
  if auth.uid() is not null and not private.is_admin() then
    raise exception 'Nur Admins entscheiden über früheres Gehen.' using errcode = '42501';
  end if;
  if p_decision not in ('approved', 'sick', 'rejected') then
    raise exception 'Unbekannte Entscheidung.';
  end if;
  select * into v_log from public.time_logs where id = p_log_id for update;
  if not found then
    raise exception 'Buchung nicht gefunden.';
  end if;
  if v_log.early_status is distinct from 'pending' then
    return 'already';
  end if;

  if p_decision = 'sick' then
    select * into v_shift from public.shifts where id = v_log.shift_id for update;
    if v_shift.id is not null and v_shift.shift_type = 'work' and v_log.recorded_at < v_shift.ends_at then
      update public.shifts set ends_at = v_log.recorded_at where id = v_shift.id;
      insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by, credit_share, from_shift)
      values (v_shift.user_id,
              case when v_shift.is_acquisition or coalesce(v_shift.is_herold, false) then null else v_shift.location_id end,
              'sick', v_log.recorded_at, v_shift.ends_at, 'Krank statt Schicht (früher gegangen)', v_by,
              round((extract(epoch from v_shift.ends_at - v_log.recorded_at)
                     / extract(epoch from v_shift.ends_at - v_shift.starts_at))::numeric, 3), true);
    end if;
  end if;

  update public.time_logs
     set early_status = p_decision, early_reviewed_by = v_by, early_reviewed_at = now()
   where id = p_log_id;
  return p_decision;
end $$;
revoke execute on function public.decide_early_leave(uuid, text, uuid) from public, anon;
grant execute on function public.decide_early_leave(uuid, text, uuid) to authenticated, service_role;

revoke execute on function public.stamp(text, public.time_event_type, text, text) from public, anon;
grant execute on function public.stamp(text, public.time_event_type, text, text) to authenticated;
revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261021090000_day_correction_any_phone.sql

-- =============================================================================
-- Clock-In · Tag korrigieren (Admin) · mehrere Handys je Person erlauben
-- =============================================================================
-- * Admins können die Stempelungen eines Tages komplett neu erfassen: alle Buchungen des Tages werden
--   gelöscht und die neuen (Kommen/Pause/Gehen) in einem Schritt eingetragen – geprüfte Reihenfolge,
--   Grund Pflicht, alles im Änderungsprotokoll (audit_log). Pausen, Schicht-Zuordnung, Überstunden
--   rechnet die Datenbank danach wie bei normalen Stempelungen. Keine Telegram-Meldung je Buchung.
-- * Nachtragen durch Admins ohne 7-Tage-Grenze (Studioleitung weiter höchstens 7 Tage, mit Freigabe).
-- * users.any_phone: Person darf mit verschiedenen Handys/Browsern stempeln, ohne Freigabe.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.users add column if not exists any_phone boolean not null default false;

create or replace function private.stamp_context(
  p_token text, p_phone_key text,
  out o_device uuid, out o_location uuid, out o_user uuid, out o_registered boolean,
  out o_unverified boolean, out o_key_hash text)
language plpgsql security definer set search_path = '' as $$
declare
  v_net    cidr := private.client_network();
  v_hash   text;
  v_tablet text;
begin
  o_user := private.current_user_id();
  if o_user is null or not exists (select 1 from public.users where id = o_user and is_active) then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  -- nur mit dem eigenen Handy – nicht am Studio-PC oder -Tablet (auch nicht mit deren Kamera)
  if not private.is_phone() then
    raise exception 'Stempeln geht nur mit deinem eigenen Handy – nicht am PC oder Tablet. (Am Handy? Dann im Browser „Desktop-Version“ ausschalten.)';
  end if;

  select q.device_id, q.location_id into o_device, o_location
  from public.kiosk_qr q
  join public.kiosk_devices k on k.id = q.device_id and k.is_active
  where (q.token = p_token and q.issued_at > now() - interval '90 seconds')
     or (q.prev_token = p_token and q.issued_at > now() - interval '30 seconds');
  if o_device is null then
    raise exception 'QR-Code abgelaufen – bitte den aktuellen Code am Tablet scannen.';
  end if;

  if v_net is null or not exists (
       select 1 from public.kiosk_networks n
       where n.device_id = o_device and private.same_network(n.network, v_net)
         and n.last_seen_at > now() - interval '12 hours') then
    select string_agg(host(n.network), ', ' order by n.last_seen_at desc) into v_tablet
    from public.kiosk_networks n where n.device_id = o_device and n.last_seen_at > now() - interval '12 hours';
    raise exception 'Dein Handy ist nicht im WLAN des Studios. Bitte mit dem Studio-WLAN verbinden (mobile Daten aus) und erneut scannen. [Handy %, Tablet %]',
      coalesce(host(v_net), '?'), coalesce(v_tablet, '?');
  end if;

  if coalesce(length(p_phone_key), 0) < 32 then
    raise exception 'Ungültiger Geräteschlüssel.';
  end if;
  v_hash := encode(extensions.digest(p_phone_key, 'sha256'), 'hex');
  o_key_hash := v_hash;
  o_registered := false;
  o_unverified := false;
  if exists (select 1 from public.stamp_phones where key_hash = v_hash and user_id <> o_user) then
    raise exception 'Dieses Handy ist bereits für eine andere Person registriert. Bitte mit deinem eigenen Handy stempeln.';
  end if;
  if not exists (select 1 from public.stamp_phones where user_id = o_user) then
    -- erstes Handy: automatisch registrieren, Admins bekommen eine Meldung
    insert into public.stamp_phones (user_id, key_hash) values (o_user, v_hash);
    o_registered := true;
    perform private.call_telegram(jsonb_build_object(
      'type', 'phone_registered',
      'name', (select first_name || ' ' || last_name from public.users where id = o_user),
      'location', (select name from public.locations where id = o_location)));
  elsif not exists (select 1 from public.stamp_phones where user_id = o_user and key_hash = v_hash)
        and not coalesce((select u.any_phone from public.users u where u.id = o_user), false) then
    -- anderes Handy/Browser (z. B. iPhone: Kamera-Scan öffnet Safari statt der App) → Buchung zur Freigabe
    -- (außer ein Admin hat für die Person „mehrere Handys erlauben“ eingeschaltet)
    o_unverified := true;
  end if;
end $$;

-- Nachtrag: Admin ohne Zeitgrenze in die Vergangenheit, Studioleitung höchstens 7 Tage
drop policy if exists time_logs_insert_manual on public.time_logs;
create policy time_logs_insert_manual on public.time_logs for insert to authenticated
  with check (
    source = 'manual' and kiosk_device_id is null
    and recorded_at <= now() + interval '5 minutes'
    and ((select private.is_admin())
         or (private.may_backdate(location_id) and recorded_at >= now() - interval '7 days'))
  );

-- Telegram-Meldung je Buchung – beim Neu-Erfassen eines Tages stumm (clockin.silent)
create or replace function private.notify_time_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_secret text;
begin
  if current_setting('clockin.silent', true) = 'on' then
    return null;
  end if;
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'edge_functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret';
  if v_url is null or v_secret is null then
    return null;  -- Telegram noch nicht eingerichtet
  end if;

  perform net.http_post(
    url     := v_url || '/telegram',
    body    := jsonb_build_object('type', 'time_log', 'id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
  return null;
exception when others then
  raise warning 'Telegram-Benachrichtigung fehlgeschlagen: %', sqlerrm;
  return null;  -- Stempeln darf nie an Telegram scheitern
end $$;

-- Tag neu erfassen: p_events = [{"event": "clock_in", "at": "2026-10-19T07:00:00Z"}, …] (leer = Tag löschen)
create or replace function public.replace_day_logs(p_user uuid, p_day date, p_location uuid, p_events jsonb, p_note text)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_from  timestamptz := private.berlin_day_start(p_day);
  v_to    timestamptz := private.berlin_day_start(p_day + 1);
  v_state text := 'out';
  v_last  timestamptz;
  v_ev    jsonb;
  v_type  text;
  v_at    timestamptz;
  v_count integer := 0;
begin
  if not private.is_admin() then
    raise exception 'Nur Admins können Stempelzeiten neu erfassen.' using errcode = '42501';
  end if;
  if coalesce(length(trim(p_note)), 0) < 3 then
    raise exception 'Bitte einen Grund angeben (mind. 3 Zeichen).';
  end if;
  if jsonb_typeof(coalesce(p_events, '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p_events, '[]'::jsonb)) > 20 then
    raise exception 'Ungültige Buchungen.';
  end if;
  if jsonb_array_length(coalesce(p_events, '[]'::jsonb)) > 0
     and not exists (select 1 from public.locations where id = p_location) then
    raise exception 'Bitte ein Studio wählen.';
  end if;

  -- Reihenfolge prüfen: Kommen → (Pause Start → Pause Ende)* → Gehen, Zeiten aufsteigend, alles an diesem Tag
  for v_ev in select * from jsonb_array_elements(coalesce(p_events, '[]'::jsonb)) loop
    v_type := v_ev ->> 'event';
    v_at := (v_ev ->> 'at')::timestamptz;
    if v_at < v_from or v_at >= v_to then
      raise exception 'Alle Zeiten müssen am % liegen.', to_char(p_day, 'DD.MM.YYYY');
    end if;
    if v_at > now() + interval '5 minutes' then
      raise exception 'Zeiten in der Zukunft sind nicht möglich.';
    end if;
    if v_last is not null and v_at <= v_last then
      raise exception 'Die Zeiten müssen aufsteigend sein (%).', to_char(v_at at time zone 'Europe/Berlin', 'HH24:MI');
    end if;
    v_state := case
      when v_state = 'out'   and v_type = 'clock_in'    then 'in'
      when v_state = 'in'    and v_type = 'break_start' then 'break'
      when v_state = 'break' and v_type = 'break_end'   then 'in'
      when v_state = 'in'    and v_type = 'clock_out'   then 'out'
      else null end;
    if v_state is null then
      raise exception 'Reihenfolge stimmt nicht bei % Uhr: Kommen → Pause Start → Pause Ende → Gehen.',
        to_char(v_at at time zone 'Europe/Berlin', 'HH24:MI');
    end if;
    v_last := v_at;
  end loop;
  if v_state = 'break' or (v_state = 'in' and p_day < (now() at time zone 'Europe/Berlin')::date) then
    raise exception 'Am Ende fehlt noch „Gehen“ (bzw. „Pause Ende“).';
  end if;

  perform set_config('clockin.silent', 'on', true);
  delete from public.time_logs where user_id = p_user and recorded_at >= v_from and recorded_at < v_to;
  for v_ev in select * from jsonb_array_elements(coalesce(p_events, '[]'::jsonb)) loop
    insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, note)
    values (p_user, p_location, (v_ev ->> 'event')::public.time_event_type, (v_ev ->> 'at')::timestamptz, 'manual',
            'Korrigiert: ' || trim(p_note));
    v_count := v_count + 1;
  end loop;
  perform set_config('clockin.silent', 'off', true);
  return v_count;
end $$;
revoke execute on function public.replace_day_logs(uuid, date, uuid, jsonb, text) from public, anon;
grant execute on function public.replace_day_logs(uuid, date, uuid, jsonb, text) to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261022090000_presence.sql

-- =============================================================================
-- Clock-In · „Wer ist da?“ – Live-Überblick für Admin und Studioleitung
-- =============================================================================
-- Eine Zeile pro Person mit Bezug zu heute (Stempelung, Arbeitsschicht oder Abwesenheit):
--   in      eingestempelt (arbeitet)            since = letztes Kommen/Pause Ende, clocked_in = Kommen
--           (sonst: clocked_in = erstes Kommen heute, last_out = letztes Gehen heute)
--   break   in Pause                            since = Pause Start
--   missing Schicht hat begonnen (+ Toleranz), noch nicht eingestempelt
--   later   Schicht kommt noch (z. B. Splitschicht, Herold + Schicht)
--   gone    heute schon gegangen                since = letztes Gehen
--   missed  Schicht ist vorbei, nie eingestempelt
--   absent  krank / Urlaub / Schule / frei      tag = Art
-- Nur für Admins.
-- (Mehrfach ausführbar.)
-- =============================================================================

drop function if exists public.presence_today();
create function public.presence_today()
returns table (user_id uuid, first_name text, last_name text, location_id uuid, state text,
               clocked_in timestamptz, since timestamptz, last_out timestamptz,
               shift_start timestamptz, shift_end timestamptz, late_minutes integer, tag text, pending boolean)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := (now() at time zone 'Europe/Berlin')::date;
  v_from  timestamptz := private.berlin_day_start(v_today);
  v_to    timestamptz := private.berlin_day_start(v_today + 1);
  v_tol   integer;
begin
  if not private.is_admin() then
    raise exception 'Dafür fehlt die Berechtigung.' using errcode = '42501';
  end if;
  select r.late_tolerance_minutes into v_tol from public.rule_settings r;

  return query
  with logs as (
    select t.* from public.time_logs t
    where t.approval_status <> 'rejected' and t.recorded_at > least(v_from, now() - interval '16 hours')
  ),
  last_log as (  -- aktueller Status (wie beim Stempeln: letzte Buchung der letzten 16 Std.)
    select distinct on (l.user_id) l.* from logs l
    where l.recorded_at > now() - interval '16 hours'
    order by l.user_id, l.recorded_at desc
  ),
  last_in as (
    select distinct on (l.user_id) l.* from logs l
    where l.event_type = 'clock_in' and l.recorded_at > now() - interval '16 hours'
    order by l.user_id, l.recorded_at desc
  ),
  today as (
    select l.user_id,
           min(l.recorded_at) filter (where l.event_type = 'clock_in')  as first_in,
           max(l.recorded_at) filter (where l.event_type = 'clock_out') as last_out,
           bool_or(l.approval_status = 'pending')                        as pending
    from logs l where l.recorded_at >= v_from
    group by l.user_id
  ),
  work as (
    select s.* from public.shifts s
    where s.shift_type = 'work' and s.starts_at < v_to and s.ends_at > v_from
  ),
  open_shift as (  -- nächste Schicht, die noch läuft oder kommt und noch nicht angetreten ist
    select distinct on (w.user_id) w.* from work w
    where w.ends_at > now()
      and not exists (select 1 from logs l where l.shift_id = w.id and l.event_type = 'clock_in')
    order by w.user_id, w.starts_at
  ),
  missed as (  -- vorbei und nie angetreten
    select distinct on (w.user_id) w.* from work w
    where w.ends_at <= now()
      and not exists (select 1 from logs l where l.shift_id = w.id and l.event_type = 'clock_in')
    order by w.user_id, w.starts_at
  ),
  absent as (
    select distinct on (s.user_id) s.* from public.shifts s
    where s.shift_type::text in ('sick', 'vacation', 'vocational_school', 'day_off')
      and s.starts_at < v_to and s.ends_at > v_from
    order by s.user_id, s.starts_at
  ),
  base as (
    select u.id as uid, u.first_name as fn, u.last_name as ln, u.home_location_id as home,
           ll.event_type as ev, ll.recorded_at as ev_at, li.recorded_at as in_at, li.location_id as in_loc,
           cs.starts_at as cs_start, cs.ends_at as cs_end, cs.is_herold as cs_herold, cs.is_acquisition as cs_acq,
           os.location_id as os_loc, os.starts_at as os_start, os.ends_at as os_end,
           os.is_herold as os_herold, os.is_acquisition as os_acq,
           ms.location_id as ms_loc, ms.starts_at as ms_start, ms.ends_at as ms_end,
           ab.location_id as ab_loc, ab.starts_at as ab_start, ab.ends_at as ab_end, ab.shift_type::text as ab_type,
           td.first_in as t_first, td.last_out as t_out, coalesce(td.pending, false) as t_pending
    from public.users u
    left join last_log ll on ll.user_id = u.id
    left join last_in li on li.user_id = u.id
    left join public.shifts cs on cs.id = li.shift_id
    left join open_shift os on os.user_id = u.id
    left join missed ms on ms.user_id = u.id
    left join absent ab on ab.user_id = u.id
    left join today td on td.user_id = u.id
    where u.is_active
  ),
  classified as (
    select r.*,
           case
             when r.ev in ('clock_in', 'break_end') then 'in'
             when r.ev = 'break_start' then 'break'
             when r.os_start is not null and now() >= r.os_start + make_interval(mins => v_tol) then 'missing'
             when r.os_start is not null then 'later'
             when r.t_first is not null then 'gone'
             when r.ms_start is not null then 'missed'
             when r.ab_start is not null then 'absent'
           end as st
    from base r
  ),
  shaped as (
    select c.uid, c.fn, c.ln, c.st, c.home, c.t_out, c.t_pending,
           case when c.st in ('in', 'break') then c.in_at else c.t_first end as clk,
           case
             when c.st in ('in', 'break', 'gone') then coalesce(c.in_loc, c.home)
             when c.st in ('missing', 'later') then coalesce(c.os_loc, c.home)
             when c.st = 'missed' then coalesce(c.ms_loc, c.home)
             else coalesce(c.ab_loc, c.home)
           end as loc,
           case when c.st in ('in', 'break') then c.ev_at when c.st = 'gone' then c.t_out end as at,
           case when c.st in ('in', 'break', 'gone') then c.cs_start
                when c.st in ('missing', 'later') then c.os_start
                when c.st = 'missed' then c.ms_start else c.ab_start end as s_start,
           case when c.st in ('in', 'break', 'gone') then c.cs_end
                when c.st in ('missing', 'later') then c.os_end
                when c.st = 'missed' then c.ms_end else c.ab_end end as s_end,
           case when c.st in ('in', 'break', 'gone')
                     and c.in_at > c.cs_start + make_interval(mins => v_tol)
                  then (extract(epoch from c.in_at - c.cs_start) / 60)::integer
                when c.st = 'missing' then (extract(epoch from now() - c.os_start) / 60)::integer
           end as late,
           case when c.st = 'absent' then c.ab_type
                when c.st in ('in', 'break', 'gone') and c.cs_herold
                  or c.st in ('missing', 'later') and c.os_herold then 'herold'
                when c.st in ('in', 'break', 'gone') and c.cs_acq
                  or c.st in ('missing', 'later') and c.os_acq then 'acquisition'
           end as tg
    from classified c
    where c.st is not null
  )
  select s.uid, s.fn, s.ln, s.loc, s.st, s.clk, s.at, s.t_out, s.s_start, s.s_end, s.late, s.tg, s.t_pending
  from shaped s
  order by s.fn, s.ln;
end $$;
revoke execute on function public.presence_today() from public, anon;
grant execute on function public.presence_today() to authenticated;


-- >>> 20261027090000_sick_cap_sunday.sql

-- =============================================================================
-- Clock-In · Krank höchstens 6,5 Std. am Tag · Sonntag ohne Planung und ohne Telegram
-- =============================================================================
-- * Krank und „Schicht + krank“: je Tag zählen Arbeitszeit + Krank-Gutschrift zusammen höchstens
--   6,5 Std. (rule_settings.sick_max_minutes). Gearbeitete Zeit wird nie gekürzt.
-- * Sonntag: keine 18-Uhr-Abfrage („Was war los?“), keine Meldungen „nicht eingestempelt“ /
--   „Studio nicht besetzt“, keine einfachen Stempel-Meldungen. Entscheidungen (Freigaben) kommen weiter.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.rule_settings add column if not exists sick_max_minutes integer not null default 390;
alter table public.rule_settings drop constraint if exists rule_settings_sick_max_minutes_check;
alter table public.rule_settings add constraint rule_settings_sick_max_minutes_check check (sick_max_minutes between 0 and 720);

-- Stunden je Tag – Krank-Deckel
create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub (Frei: 0; Krank höchstens 6,5 Std. inkl. Arbeit)
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
  v_school   integer;
  v_absent   integer;
  v_sick     boolean;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Schule pauschal (7 Std., für alle); sonst Azubis Tagesanteil (höchstens ein Tag),
    -- sonst Pauschale bzw. Schichtdauer. „Frei“ zählt nichts.
    select (array_agg(s.shift_type order by s.starts_at))[1],
           -- Schule: ganzer Tag pauschal 7 Std.; Teil-Tag (Schule/Prüfung + Schicht) mit der Dauer
           round(case when bool_or(s.shift_type::text = 'vocational_school' and not s.credit_by_time)
                      then v_settings.school_credit_minutes
                      else coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60)
                                      filter (where s.shift_type::text = 'vocational_school' and s.credit_by_time), 0) end)::integer,
           -- Urlaub/Krank: Azubis Tagesanteil (höchstens ein Tag), sonst Pauschale bzw. Schichtdauer
           round(case when v_daily is null
                      then least(count(*) filter (where not s.from_shift and s.shift_type::text in ('vacation', 'sick')), 1)
                             * v_settings.absence_credit_minutes
                           + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                      else least(coalesce(sum(s.credit_share) filter (where s.shift_type::text in ('vacation', 'sick')), 0), 1)
                             * v_daily end)::integer,
           coalesce(bool_or(s.shift_type::text = 'sick'), false)
      into absence, v_school, v_absent, v_sick
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status, t.early_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        -- früher gegangen, freigegeben („wenig los“) → zählt bis Schichtende
        if v_shift.id is not null and ev.early_status = 'approved' and ev.recorded_at < v_shift.ends_at then
          v_end := v_shift.ends_at;
        end if;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          -- Lücke zwischen zwei Einsätzen (Splitschicht, Herold + Schicht …) zählt als Pause,
          -- aber nur ab 15 Min. am Stück (Ruhepause nach § 4 ArbZG)
          if v_prev_end is not null and v_start > v_prev_end then
            v_minutes := floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
            if v_minutes >= v_settings.min_break_minutes then
              v_gaps := v_gaps + v_minutes;
            end if;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);

    -- Krank (auch „Schicht + krank“): Arbeitszeit + Krank-Gutschrift höchstens 6,5 Std. am Tag;
    -- tatsächlich Gearbeitetes wird nie gekürzt
    if v_sick then
      v_absent := least(v_absent, greatest(0, v_settings.sick_max_minutes - worked_minutes));
    end if;
    credit_minutes := v_school + v_absent;
    return next;
  end loop;
end $$;

-- 18-Uhr-Abfrage: Sonntag nie
create or replace function public.absence_candidates(p_day date)
returns table (user_id uuid, first_name text, last_name text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  where u.is_active and u.role <> 'admin'
    and extract(isodow from p_day) <> 7  -- Sonntag: niemand eingeplant, keine Nachfrage
    and (e.employment_start is null or e.employment_start <= p_day)
    and (e.employment_end is null or e.employment_end >= p_day)
    and not exists (
      select 1 from public.shifts s
      where s.user_id = u.id and s.starts_at >= private.berlin_day_start(p_day) and s.starts_at < private.berlin_day_start(p_day + 1))
    and not exists (
      select 1 from public.time_logs t
      where t.user_id = u.id and t.approval_status <> 'rejected'
        and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1))
    and (
      select count(distinct s.shift_date) from public.shifts s
      where s.user_id = u.id
        and s.shift_date between date_trunc('week', p_day)::date and date_trunc('week', p_day)::date + 6
    ) < coalesce(e.work_days_per_week, 5)
    -- Samstag arbeitet meist nur eine Person: alle anderen automatisch frei (keine Frage) –
    -- außer im eigenen Studio hat an dem Tag niemand eingestempelt
    and not (
      extract(isodow from p_day) = 6
      and exists (
        select 1 from public.time_logs t
        where t.location_id = u.home_location_id and t.event_type = 'clock_in' and t.approval_status <> 'rejected'
          and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1)))
  order by u.last_name, u.first_name
$$;

revoke execute on function public.absence_candidates(date) from public, anon, authenticated;
grant execute on function public.absence_candidates(date) to service_role;

-- Stündliche Aufgaben: 18-Uhr-Abfrage nicht am Sonntag
create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_hour     integer := extract(hour from v_local);
begin
  select * into v_settings from public.rule_settings;
  if v_hour = v_settings.auto_checkout_hour then
    perform private.auto_checkout();
  end if;
  if v_hour = v_settings.absence_check_hour and extract(isodow from v_local) <> 7 then  -- Sonntag nie
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_local::date));
  end if;
  if extract(isodow from v_local) = v_settings.weekly_report_dow and v_hour = v_settings.weekly_report_hour then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_local)::date, 'to', v_local::date));
  end if;
  if extract(day from v_local) = 1 and v_hour = v_settings.monthly_report_hour
     and coalesce(v_settings.monthly_report_email, '') <> '' then
    perform private.call_telegram(jsonb_build_object('type', 'monthly_report', 'month', date_trunc('month', v_local)::date));
  end if;
end $$;

-- Minuten-Prüfungen (Studio besetzt? / nicht eingestempelt): am Sonntag keine Meldungen
create or replace function private.minute_checks() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if extract(isodow from now() at time zone 'Europe/Berlin') = 7 then
    return;
  end if;
  perform private.staffing_check();
  perform private.no_show_check();
end $$;

-- Stempel-Meldungen
create or replace function private.notify_time_log() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_secret text;
begin
  if current_setting('clockin.silent', true) = 'on' then
    return null;
  end if;
  -- Sonntag: nur Entscheidungen (Freigabe, Überstunden, früher gegangen), keine einfachen Meldungen
  if extract(isodow from new.recorded_at at time zone 'Europe/Berlin') = 7
     and new.approval_status <> 'pending'
     and new.overtime_status is distinct from 'pending'
     and new.early_status is distinct from 'pending' then
    return null;
  end if;
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'edge_functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret';
  if v_url is null or v_secret is null then
    return null;  -- Telegram noch nicht eingerichtet
  end if;

  perform net.http_post(
    url     := v_url || '/telegram',
    body    := jsonb_build_object('type', 'time_log', 'id', new.id),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
  return null;
exception when others then
  raise warning 'Telegram-Benachrichtigung fehlgeschlagen: %', sqlerrm;
  return null;  -- Stempeln darf nie an Telegram scheitern
end $$;

-- =============================================================================
-- 20261029090000_notes.sql
-- Aufgaben und Notizen: Seiten, Datenbanken, Favoriten, Datei-Bucket "notes".
-- Private Seiten sieht nur der Besitzer, Team-Seiten alle aktiven Mitarbeiter.
-- =============================================================================

do $$ begin
  create type public.note_space as enum ('private', 'team');
exception when duplicate_object then null;
end $$;

create table if not exists public.note_pages (
  id          uuid primary key default gen_random_uuid(),
  parent_id   uuid references public.note_pages (id) on delete cascade,
  space       public.note_space not null default 'private',
  owner_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  kind        text not null default 'page' check (kind in ('page', 'database')),
  title       text not null default '',
  icon        text,
  cover       text,
  content     jsonb not null default '[]'::jsonb,   -- BlockNote-Blöcke
  plain       text not null default '',             -- Klartext für die Suche
  props       jsonb not null default '{}'::jsonb,   -- Werte, wenn die Seite eine Datenbank-Zeile ist
  schema      jsonb,                                -- Eigenschaften + Ansichten, wenn kind = 'database'
  options     jsonb not null default '{}'::jsonb,   -- volle Breite, kleine Schrift, Schriftart, gesperrt
  position    double precision not null default 0,
  archived_at timestamptz,
  created_at  timestamptz not null default now(),
  created_by  uuid default auth.uid(),
  updated_at  timestamptz not null default now(),
  updated_by  uuid default auth.uid()
);

create index if not exists note_pages_parent_idx on public.note_pages (parent_id);
create index if not exists note_pages_owner_idx on public.note_pages (owner_id);

create table if not exists public.note_favorites (
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  page_id    uuid not null references public.note_pages (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, page_id)
);

-- Unterseiten erben Bereich und Besitzer von der Elternseite; Zeitstempel/Bearbeiter setzt der Server
create or replace function private.note_pages_inherit() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_parent public.note_pages;
begin
  if new.parent_id is not null then
    select * into v_parent from public.note_pages where id = new.parent_id;
    if found then
      new.space := v_parent.space;
      if v_parent.space = 'private' then new.owner_id := v_parent.owner_id; end if;
    end if;
  end if;
  if tg_op = 'UPDATE' then
    new.created_at := old.created_at;
    new.created_by := old.created_by;
    new.updated_at := now();
    new.updated_by := coalesce(auth.uid(), new.updated_by);
  end if;
  return new;
end $$;

drop trigger if exists inherit on public.note_pages;
create trigger inherit before insert or update on public.note_pages
  for each row execute function private.note_pages_inherit();

-- Bereichswechsel (Privat ↔ Team) gilt für den ganzen Teilbaum
create or replace function private.note_pages_cascade_space() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.space is distinct from old.space or new.owner_id is distinct from old.owner_id then
    update public.note_pages
       set space = new.space, owner_id = new.owner_id
     where parent_id = new.id
       and (space is distinct from new.space or owner_id is distinct from new.owner_id);
  end if;
  return null;
end $$;

drop trigger if exists cascade_space on public.note_pages;
create trigger cascade_space after update of space, owner_id on public.note_pages
  for each row execute function private.note_pages_cascade_space();

-- Zugriff: eigene Seiten oder Team-Seiten – immer nur für aktive Mitarbeiter (keine Tablets)
create or replace function private.can_access_note(p_space public.note_space, p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_staff() and (p_owner = (select auth.uid()) or p_space = 'team')
$$;

alter table public.note_pages enable row level security;
alter table public.note_favorites enable row level security;

drop policy if exists note_pages_select on public.note_pages;
drop policy if exists note_pages_insert on public.note_pages;
drop policy if exists note_pages_update on public.note_pages;
drop policy if exists note_pages_delete on public.note_pages;
create policy note_pages_select on public.note_pages for select to authenticated
  using ((select private.can_access_note(space, owner_id)));
create policy note_pages_insert on public.note_pages for insert to authenticated
  with check ((select private.can_access_note(space, owner_id)));
create policy note_pages_update on public.note_pages for update to authenticated
  using ((select private.can_access_note(space, owner_id)))
  with check ((select private.can_access_note(space, owner_id)));
create policy note_pages_delete on public.note_pages for delete to authenticated
  using ((select private.can_access_note(space, owner_id)));

drop policy if exists note_favorites_all on public.note_favorites;
create policy note_favorites_all on public.note_favorites for all to authenticated
  using (user_id = (select auth.uid()) and (select private.is_staff()))
  with check (user_id = (select auth.uid()) and (select private.is_staff()));

grant select, insert, update, delete on public.note_pages, public.note_favorites to authenticated;
revoke all on public.note_pages, public.note_favorites from anon;
revoke execute on function private.note_pages_inherit(), private.note_pages_cascade_space(),
  private.can_access_note(public.note_space, uuid) from public;
grant execute on function private.note_pages_inherit(), private.note_pages_cascade_space(),
  private.can_access_note(public.note_space, uuid) to authenticated, service_role;

-- Live-Aktualisierung (andere Nutzer sehen Änderungen sofort)
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables
                     where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'note_pages') then
    alter publication supabase_realtime add table public.note_pages;
  end if;
end $$;

-- Dateien (Bilder, Anhänge): privater Bucket, Ablage unter <auth.uid()>/…
insert into storage.buckets (id, name, public, file_size_limit)
values ('notes', 'notes', false, 20971520)
on conflict (id) do nothing;

drop policy if exists notes_files_read on storage.objects;
drop policy if exists notes_files_insert on storage.objects;
drop policy if exists notes_files_delete on storage.objects;
create policy notes_files_read on storage.objects for select to authenticated
  using (bucket_id = 'notes' and (select private.is_staff()));
create policy notes_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'notes' and (select private.is_staff())
              and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy notes_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'notes' and (storage.foldername(name))[1] = (select auth.uid())::text);

-- =============================================================================
-- 20261030090000_notes_collab.sql
-- Aufgaben: gemeinsames Bearbeiten (Yjs-Stand), Kommentare, Versionsverlauf, Live-Kanal mit Zugriffsprüfung.
-- =============================================================================

alter table public.note_pages add column if not exists ydoc text;

create table if not exists public.note_versions (
  id         uuid primary key default gen_random_uuid(),
  page_id    uuid not null references public.note_pages (id) on delete cascade,
  title      text not null default '',
  content    jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create index if not exists note_versions_page_idx on public.note_versions (page_id, created_at desc);

-- Zugriff auf eine Seite per ID (für Versionen und den Live-Kanal)
create or replace function private.can_access_note_id(p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.note_pages p
    where p.id = p_id and private.can_access_note(p.space, p.owner_id)
  )
$$;

revoke execute on function private.can_access_note_id(uuid) from public;
grant execute on function private.can_access_note_id(uuid) to authenticated, service_role;

alter table public.note_versions enable row level security;

drop policy if exists note_versions_select on public.note_versions;
drop policy if exists note_versions_insert on public.note_versions;
drop policy if exists note_versions_delete on public.note_versions;
create policy note_versions_select on public.note_versions for select to authenticated
  using ((select private.can_access_note_id(page_id)));
create policy note_versions_insert on public.note_versions for insert to authenticated
  with check (created_by = (select auth.uid()) and (select private.can_access_note_id(page_id)));
create policy note_versions_delete on public.note_versions for delete to authenticated
  using ((select private.can_access_note_id(page_id)));

grant select, insert, delete on public.note_versions to authenticated;
revoke all on public.note_versions from anon;

-- Live-Kanal: Lesen und Senden nur mit Zugriff auf die Seite (Supabase Realtime Authorization)
do $$ begin
  if to_regclass('realtime.messages') is not null then
    execute 'drop policy if exists notes_collab_read on realtime.messages';
    execute 'drop policy if exists notes_collab_write on realtime.messages';
    execute $p$
      create policy notes_collab_read on realtime.messages for select to authenticated
        using (case when realtime.topic() ~ '^note:[0-9a-f-]{36}$'
                    then private.can_access_note_id(substr(realtime.topic(), 6)::uuid) else false end)
    $p$;
    execute $p$
      create policy notes_collab_write on realtime.messages for insert to authenticated
        with check (case when realtime.topic() ~ '^note:[0-9a-f-]{36}$'
                         then private.can_access_note_id(substr(realtime.topic(), 6)::uuid) else false end)
    $p$;
  end if;
end $$;

-- =============================================================================
-- 20261031090000_notes_hardening.sql
-- Aufgaben: Inhalt in note_docs/note_doc_updates (weniger Datenverkehr), Dateien pro Seite abgesichert.
-- =============================================================================

create table if not exists public.note_docs (
  page_id    uuid primary key references public.note_pages (id) on delete cascade,
  content    jsonb not null default '[]'::jsonb,   -- BlockNote-Blöcke (Suche, Export, Versionen)
  plain      text not null default '',             -- Klartext für die Suche
  ydoc       text,                                 -- zusammengefasster Yjs-Stand (Base64)
  rev        integer not null default 0,
  updated_at timestamptz not null default now()
);

create table if not exists public.note_doc_updates (
  id         bigint generated always as identity primary key,
  page_id    uuid not null references public.note_pages (id) on delete cascade,
  data       text not null,                        -- Yjs-Änderung (Base64)
  created_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);

create index if not exists note_doc_updates_page_idx on public.note_doc_updates (page_id, id);

-- Bestehende Inhalte übernehmen und aus note_pages entfernen
do $$
declare
  v_has_ydoc boolean;
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'note_pages' and column_name = 'content') then
    select exists (select 1 from information_schema.columns
                   where table_schema = 'public' and table_name = 'note_pages' and column_name = 'ydoc')
      into v_has_ydoc;
    execute format(
      'insert into public.note_docs (page_id, content, plain, ydoc)
       select id, content, plain, %s from public.note_pages
       on conflict (page_id) do nothing',
      case when v_has_ydoc then 'ydoc' else 'null' end);
    alter table public.note_pages drop column content;
    alter table public.note_pages drop column if exists plain;
  end if;
end $$;

-- Live-Stand liegt jetzt in note_docs (auch falls die vorige Migration erneut ausgeführt wurde)
alter table public.note_pages drop column if exists ydoc;

-- Jede Seite bekommt sofort ihren Inhalts-Datensatz
create or replace function private.note_docs_create() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.note_docs (page_id) values (new.id) on conflict (page_id) do nothing;
  return null;
end $$;

drop trigger if exists create_doc on public.note_pages;
create trigger create_doc after insert on public.note_pages
  for each row execute function private.note_docs_create();

create or replace function private.note_docs_touch() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;

drop trigger if exists touch on public.note_docs;
create trigger touch before update on public.note_docs
  for each row execute function private.note_docs_touch();

alter table public.note_docs enable row level security;
alter table public.note_doc_updates enable row level security;

drop policy if exists note_docs_select on public.note_docs;
drop policy if exists note_docs_insert on public.note_docs;
drop policy if exists note_docs_update on public.note_docs;
create policy note_docs_select on public.note_docs for select to authenticated
  using ((select private.can_access_note_id(page_id)));
create policy note_docs_insert on public.note_docs for insert to authenticated
  with check ((select private.can_access_note_id(page_id)));
create policy note_docs_update on public.note_docs for update to authenticated
  using ((select private.can_access_note_id(page_id)))
  with check ((select private.can_access_note_id(page_id)));

drop policy if exists note_doc_updates_select on public.note_doc_updates;
drop policy if exists note_doc_updates_insert on public.note_doc_updates;
drop policy if exists note_doc_updates_delete on public.note_doc_updates;
create policy note_doc_updates_select on public.note_doc_updates for select to authenticated
  using ((select private.can_access_note_id(page_id)));
create policy note_doc_updates_insert on public.note_doc_updates for insert to authenticated
  with check (created_by = (select auth.uid()) and (select private.can_access_note_id(page_id)));
create policy note_doc_updates_delete on public.note_doc_updates for delete to authenticated
  using ((select private.can_access_note_id(page_id)));

grant select, insert, update on public.note_docs to authenticated;
grant select, insert, delete on public.note_doc_updates to authenticated;
revoke all on public.note_docs, public.note_doc_updates from anon;
do $$ begin
  execute format('grant usage, select on sequence %s to authenticated',
                 pg_get_serial_sequence('public.note_doc_updates', 'id'));
end $$;

-- ---------------- Dateien: Zugriff über die Seite ----------------
-- Ordner = Seiten-ID (neu) oder Nutzer-ID (ältere Uploads, nur für den Hochladenden)
create or replace function private.note_file_readable(p_name text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when (storage.foldername(p_name))[1] ~ '^[0-9a-f-]{36}$'
    then (storage.foldername(p_name))[1] = (select auth.uid())::text
         or private.can_access_note_id(((storage.foldername(p_name))[1])::uuid)
    else false end
$$;

create or replace function private.note_file_writable(p_name text) returns boolean
language sql stable security definer set search_path = '' as $$
  select case when (storage.foldername(p_name))[1] ~ '^[0-9a-f-]{36}$'
    then private.can_access_note_id(((storage.foldername(p_name))[1])::uuid)
    else false end
$$;

revoke execute on function private.note_docs_create(), private.note_docs_touch(),
  private.note_file_readable(text), private.note_file_writable(text) from public;
grant execute on function private.note_docs_create(), private.note_docs_touch(),
  private.note_file_readable(text), private.note_file_writable(text) to authenticated, service_role;

drop policy if exists notes_files_read on storage.objects;
drop policy if exists notes_files_insert on storage.objects;
drop policy if exists notes_files_delete on storage.objects;
create policy notes_files_read on storage.objects for select to authenticated
  using (bucket_id = 'notes' and (select private.is_staff()) and private.note_file_readable(name));
create policy notes_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'notes' and (select private.is_staff()) and private.note_file_writable(name));
create policy notes_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'notes' and (select private.is_staff()) and private.note_file_readable(name));

-- =============================================================================
-- 20261101090000_notes_roles_gamification.sql
-- Aufgaben: Leitung sieht alles (auch Gelöschtes), Studio-PC, Erfolge (Serie, Rangliste).
-- =============================================================================

alter table public.note_pages add column if not exists deleted_at timestamptz;
alter table public.note_pages add column if not exists deleted_by uuid;

-- Studio-PC (nicht das Tablet)
create or replace function private.is_studio_pc() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.kiosk_devices k
    where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
  )
$$;

create or replace function private.is_manager() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.users u
    where u.auth_user_id = (select auth.uid()) and u.is_active and u.role = 'manager'
  )
$$;

-- Leitung: Admins alles; Studioleitung alle Team-Seiten und die Seiten der Mitarbeiter ihres Studios
create or replace function private.can_oversee_note(p_space public.note_space, p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin()
      or (p_space = 'team' and private.is_manager())
      or exists (select 1 from public.users u where u.auth_user_id = p_owner and private.manages_user(u.id))
$$;

-- Zugriff (ohne Rücksicht auf "gelöscht"): eigene + Team-Seiten, Leitung zusätzlich alles Beaufsichtigte,
-- Studio-PC nur Team-Seiten
create or replace function private.can_access_note(p_space public.note_space, p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (private.is_staff() and (p_owner = (select auth.uid()) or p_space = 'team' or private.can_oversee_note(p_space, p_owner)))
      or (p_space = 'team' and private.is_studio_pc())
$$;

-- Sichtbar: wie oben, gelöschte Seiten nur für die Leitung
create or replace function private.can_see_note(p_space public.note_space, p_owner uuid, p_deleted timestamptz) returns boolean
language sql stable security definer set search_path = '' as $$
  select private.can_access_note(p_space, p_owner)
     and (p_deleted is null or private.can_oversee_note(p_space, p_owner))
$$;

create or replace function private.can_access_note_id(p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.note_pages p
    where p.id = p_id and private.can_see_note(p.space, p.owner_id, p.deleted_at)
  )
$$;

create or replace function private.is_note_user() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_staff() or private.is_studio_pc()
$$;

drop policy if exists note_pages_select on public.note_pages;
drop policy if exists note_pages_insert on public.note_pages;
drop policy if exists note_pages_update on public.note_pages;
drop policy if exists note_pages_delete on public.note_pages;
create policy note_pages_select on public.note_pages for select to authenticated
  using ((select private.can_see_note(space, owner_id, deleted_at)));
create policy note_pages_insert on public.note_pages for insert to authenticated
  with check ((select private.can_access_note(space, owner_id)) and deleted_at is null);
-- Ausblenden läuft über public.note_soft_delete (die Seite wird dabei für Mitarbeiter unsichtbar)
create policy note_pages_update on public.note_pages for update to authenticated
  using ((select private.can_see_note(space, owner_id, deleted_at)))
  with check ((select private.can_access_note(space, owner_id)));
-- Wirklich löschen nur die Leitung
create policy note_pages_delete on public.note_pages for delete to authenticated
  using ((select private.can_oversee_note(space, owner_id)));

drop policy if exists note_favorites_all on public.note_favorites;
create policy note_favorites_all on public.note_favorites for all to authenticated
  using (user_id = (select auth.uid()) and (select private.is_note_user()))
  with check (user_id = (select auth.uid()) and (select private.is_note_user()));

-- Dateien: auch für den Studio-PC (Zugriff weiterhin über die Seite)
drop policy if exists notes_files_read on storage.objects;
drop policy if exists notes_files_insert on storage.objects;
drop policy if exists notes_files_delete on storage.objects;
create policy notes_files_read on storage.objects for select to authenticated
  using (bucket_id = 'notes' and (select private.is_note_user()) and private.note_file_readable(name));
create policy notes_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'notes' and (select private.is_note_user()) and private.note_file_writable(name));
create policy notes_files_delete on storage.objects for delete to authenticated
  using (bucket_id = 'notes' and (select private.is_note_user()) and private.note_file_readable(name));

-- ---------------- Erfolge ----------------
-- Gutgeschrieben wird nur aktiven Mitarbeitern (nicht Geräten)
create or replace function private.is_active_member(p_auth uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.users u where u.auth_user_id = p_auth and u.is_active)
$$;

create table if not exists public.note_task_events (
  id         bigint generated always as identity primary key,
  page_id    uuid not null references public.note_pages (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,   -- wem die Aufgabe gutgeschrieben wird
  points     integer not null default 10 check (points between 0 and 100),
  done_at    timestamptz not null default now(),
  created_by uuid default auth.uid(),
  unique (page_id, user_id)
);

create index if not exists note_task_events_done_idx on public.note_task_events (done_at);

alter table public.note_task_events enable row level security;
drop policy if exists note_task_events_select on public.note_task_events;
drop policy if exists note_task_events_insert on public.note_task_events;
drop policy if exists note_task_events_delete on public.note_task_events;
-- Rangliste: alle sehen alle Gutschriften (nur Zahlen, keine Inhalte)
create policy note_task_events_select on public.note_task_events for select to authenticated
  using ((select private.is_note_user()));
create policy note_task_events_insert on public.note_task_events for insert to authenticated
  with check (
    created_by = (select auth.uid())
    and (select private.can_access_note_id(page_id))
    and (select private.is_active_member(user_id))
  );
create policy note_task_events_delete on public.note_task_events for delete to authenticated
  using ((select private.can_access_note_id(page_id)));

grant select, insert, delete on public.note_task_events to authenticated;
revoke all on public.note_task_events from anon;
do $$ begin
  execute format('grant usage, select on sequence %s to authenticated',
                 pg_get_serial_sequence('public.note_task_events', 'id'));
end $$;

-- ---------------- Für die App ----------------
-- Eigene Rechte (Leitung, Studio-PC) – die App blendet danach Übersicht bzw. Studio-Modus ein
create or replace function public.note_access() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'oversee', private.is_admin() or private.is_manager(),
    'admin', private.is_admin(),
    'studio', private.is_studio_pc(),
    'studio_name', (select k.name from public.kiosk_devices k
                    where k.auth_user_id = (select auth.uid()) and k.is_active limit 1),
    'studio_location', (select k.location_id from public.kiosk_devices k
                        where k.auth_user_id = (select auth.uid()) and k.is_active limit 1)
  )
$$;

-- Löschen für alle mit Zugriff = ausblenden (danach sieht die Seite nur noch die Leitung)
create or replace function public.note_soft_delete(p_ids uuid[]) returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  update public.note_pages p
     set deleted_at = now(), deleted_by = (select auth.uid())
   where p.id = any (p_ids)
     and p.deleted_at is null
     and private.can_see_note(p.space, p.owner_id, p.deleted_at);
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- Tage mit "Kommen"-Stempel (freie Tage unterbrechen die Serie nicht)
create or replace function public.note_work_days(p_since date) returns setof date
language sql stable security definer set search_path = '' as $$
  select distinct (t.recorded_at at time zone 'Europe/Berlin')::date
  from public.time_logs t
  where t.user_id = private.current_user_id()
    and t.event_type = 'clock_in'
    and t.recorded_at >= p_since
$$;

revoke execute on function private.is_active_member(uuid), private.is_studio_pc(), private.is_manager(), private.can_oversee_note(public.note_space, uuid),
  private.can_see_note(public.note_space, uuid, timestamptz), private.is_note_user() from public;
grant execute on function private.is_active_member(uuid), private.is_studio_pc(), private.is_manager(), private.can_oversee_note(public.note_space, uuid),
  private.can_see_note(public.note_space, uuid, timestamptz), private.is_note_user() to authenticated, service_role;
revoke execute on function public.note_access(), public.note_work_days(date), public.note_soft_delete(uuid[]) from public, anon;
grant execute on function public.note_access(), public.note_work_days(date), public.note_soft_delete(uuid[]) to authenticated;

-- =============================================================================
-- 20261102090000_notes_streak_days.sql
-- Aufgaben: Serie zählt nur echte Arbeitstage (nicht eingeplant, Schule, Urlaub, Krank, frei unterbrechen nie).
-- =============================================================================
create or replace function private.note_counting_days(p_user uuid, p_since date) returns setof date
language sql stable security definer set search_path = '' as $$
  select (t.recorded_at at time zone 'Europe/Berlin')::date
  from public.time_logs t
  where t.user_id = p_user
    and t.event_type = 'clock_in'
    and t.recorded_at >= p_since
  except
  select s.shift_date
  from public.shifts s
  where s.user_id = p_user
    and s.shift_type::text in ('vocational_school', 'vacation', 'sick', 'day_off')
    and s.shift_date >= p_since
$$;

-- Eigene Tage (ältere App-Versionen)
create or replace function public.note_work_days(p_since date) returns setof date
language sql stable security definer set search_path = '' as $$
  select d from private.note_counting_days(private.current_user_id(), p_since) as d
$$;

-- Tage aller Personen, die man betreut (für Studio-PC, Team-Übersicht und Feier)
create or replace function public.note_team_work_days(p_since date) returns table (user_id uuid, day date)
language sql stable security definer set search_path = '' as $$
  with pc as (
    select k.location_id from public.kiosk_devices k
    where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
    limit 1
  ),
  visible as (
    select u.id, u.auth_user_id from public.users u
    where u.is_active
      and u.auth_user_id is not null
      and (
        u.auth_user_id = (select auth.uid())
        or private.manages_user(u.id)
        or u.home_location_id = (select pc.location_id from pc)
      )
  )
  select v.auth_user_id, d
  from visible v
  cross join lateral private.note_counting_days(v.id, p_since) as d
$$;

revoke execute on function private.note_counting_days(uuid, date) from public, anon, authenticated;
revoke execute on function public.note_work_days(date), public.note_team_work_days(date) from public, anon;
grant execute on function public.note_work_days(date), public.note_team_work_days(date) to authenticated;

-- =============================================================================
-- 20261103090000_notes_daily_telegram.sql
-- Aufgaben: Tagesaufgaben mit Freigabe, Dienstplan des Tages, Telegram-Benachrichtigungen.
-- =============================================================================
-- ---------------- Dienstplan des Tages ----------------
create or replace function public.note_day_plan(p_day date) returns table (user_id uuid, planned boolean, absent boolean)
language sql stable security definer set search_path = '' as $$
  with pc as (
    select k.location_id from public.kiosk_devices k
    where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
    limit 1
  ),
  visible as (
    select u.id, u.auth_user_id from public.users u
    where u.is_active
      and u.auth_user_id is not null
      and (
        (select auth.uid()) is null                      -- Server (service_role) bzw. SQL Editor
        or u.auth_user_id = (select auth.uid())
        or private.manages_user(u.id)
        or u.home_location_id = (select pc.location_id from pc)
      )
  ),
  day_shifts as (
    select s.user_id, s.shift_type::text as kind
    from public.shifts s
    where (s.starts_at at time zone 'Europe/Berlin')::date = p_day
  )
  select v.auth_user_id,
         exists (select 1 from day_shifts d where d.user_id = v.id and d.kind = 'work'),
         exists (select 1 from day_shifts d where d.user_id = v.id and d.kind in ('sick', 'vocational_school', 'vacation'))
  from visible v
  where exists (select 1 from day_shifts d where d.user_id = v.id and d.kind in ('work', 'sick', 'vocational_school', 'vacation'))
$$;

-- ---------------- Hintergrund-Aufruf der Edge Function ----------------
create or replace function private.call_aufgaben(p_body jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_url    text;
  v_secret text;
begin
  select decrypted_secret into v_url    from vault.decrypted_secrets where name = 'edge_functions_url';
  select decrypted_secret into v_secret from vault.decrypted_secrets where name = 'notify_secret';
  if v_url is null or v_secret is null then
    return;
  end if;
  perform net.http_post(
    url     := v_url || '/aufgaben',
    body    := p_body,
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-notify-secret', v_secret)
  );
exception when others then
  raise warning 'Aufgaben-Benachrichtigung fehlgeschlagen: %', sqlerrm;
end $$;

-- Leitung: Geschäftsführung (Admin mit 2FA) oder Studioleitung; ohne Anmeldung = Server/SQL Editor
create or replace function private.is_note_lead() returns boolean
language sql stable security definer set search_path = '' as $$
  select (select auth.uid()) is null or private.is_admin() or private.is_manager()
$$;

-- ---------------- Tagesaufgaben: Freigabe erzwingen ----------------
create or replace function private.note_pages_focus_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_new  jsonb := coalesce(new.props -> '__focus', '{}'::jsonb);
  v_old  jsonb := case when tg_op = 'UPDATE' then coalesce(old.props -> '__focus', '{}'::jsonb) else '{}'::jsonb end;
  v_lead boolean;
  v_out  jsonb := '{}'::jsonb;
  r      record;
  v_day  text;
  v_rank text;
  v_pend boolean;
  v_prev text;
begin
  if jsonb_typeof(v_new) <> 'object' or v_new = v_old then
    return new;
  end if;
  v_lead := private.is_note_lead();
  for r in select key, value from jsonb_each_text(v_new) loop
    v_day  := split_part(r.value, ':', 1);
    v_rank := split_part(r.value, ':', 2);
    v_pend := split_part(r.value, ':', 3) = '?';
    v_prev := v_old ->> r.key;
    if not v_lead then
      if v_prev is not null and split_part(v_prev, ':', 1) = v_day then
        v_pend := split_part(v_prev, ':', 3) = '?';   -- nur umsortiert: Freigabe-Stand bleibt
      else
        v_pend := true;                                -- neu von Mitarbeitern: wartet auf Freigabe
      end if;
    end if;
    v_out := v_out || jsonb_build_object(r.key, v_day || ':' || v_rank || case when v_pend then ':?' else '' end);
  end loop;
  new.props := jsonb_set(coalesce(new.props, '{}'::jsonb), '{__focus}', v_out);
  return new;
end $$;

drop trigger if exists note_pages_focus_guard on public.note_pages;
create trigger note_pages_focus_guard before insert or update of props on public.note_pages
  for each row execute function private.note_pages_focus_guard();

-- ---------------- Neue Tagesaufgabe melden (nur Neuanlagen) ----------------
create or replace function private.note_pages_focus_notify() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_new jsonb := coalesce(new.props -> '__focus', '{}'::jsonb);
  v_old jsonb := case when tg_op = 'UPDATE' then coalesce(old.props -> '__focus', '{}'::jsonb) else '{}'::jsonb end;
  r     record;
  v_prev text;
begin
  if jsonb_typeof(v_new) <> 'object' or v_new = v_old or new.deleted_at is not null then
    return null;
  end if;
  for r in select key, value from jsonb_each_text(v_new) loop
    v_prev := v_old ->> r.key;
    -- neu = vorher nicht angepinnt oder an einem anderen Tag; Umsortieren, Freigeben, Entfernen melden nichts
    if v_prev is null or split_part(v_prev, ':', 1) <> split_part(r.value, ':', 1) then
      perform private.call_aufgaben(jsonb_build_object(
        'action', 'focus_new',
        'page_id', new.id,
        'user_id', r.key,
        'day', split_part(r.value, ':', 1),
        'rank', split_part(r.value, ':', 2)::int,
        'pending', split_part(r.value, ':', 3) = '?',
        'actor', (select auth.uid())
      ));
    end if;
  end loop;
  return null;
end $$;

drop trigger if exists note_pages_focus_notify on public.note_pages;
create trigger note_pages_focus_notify after insert or update of props on public.note_pages
  for each row execute function private.note_pages_focus_notify();

-- ---------------- Freigeben / Ablehnen ----------------
-- App (Leitung) und Telegram-Knöpfe (über den Server) benutzen dieselbe Funktion.
create or replace function public.note_focus_decide(p_page uuid, p_user uuid, p_ok boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_val text;
begin
  if not private.is_note_lead() then
    raise exception 'Nur die Leitung kann Tagesaufgaben freigeben' using errcode = '42501';
  end if;
  select props -> '__focus' ->> p_user::text into v_val from public.note_pages where id = p_page and deleted_at is null for update;
  if v_val is null then
    return 'gone';
  end if;
  if split_part(v_val, ':', 3) <> '?' then
    return 'already';
  end if;
  if p_ok then
    update public.note_pages
       set props = jsonb_set(props, array['__focus', p_user::text], to_jsonb(split_part(v_val, ':', 1) || ':' || split_part(v_val, ':', 2)))
     where id = p_page;
    return 'approved';
  end if;
  update public.note_pages set props = props #- array['__focus', p_user::text] where id = p_page;
  return 'rejected';
end $$;

-- ---------------- Reminder nur einmal je Tag und Art ----------------
create table if not exists public.note_notify_log (
  kind    text not null,
  day     date not null,
  sent_at timestamptz not null default now(),
  primary key (kind, day)
);
alter table public.note_notify_log enable row level security;   -- nur der Server (service_role) schreibt
revoke all on public.note_notify_log from anon, authenticated;

revoke execute on function private.call_aufgaben(jsonb), private.is_note_lead(), private.note_pages_focus_guard(), private.note_pages_focus_notify()
  from public, anon, authenticated;
revoke execute on function public.note_day_plan(date), public.note_focus_decide(uuid, uuid, boolean) from public, anon;
grant execute on function public.note_day_plan(date), public.note_focus_decide(uuid, uuid, boolean) to authenticated, service_role;

-- Stündlicher Auslöser (pg_cron, UTC) – die Funktion entscheidet nach Berliner Zeit
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('aufgaben-hourly', '0 * * * *', $cmd$select private.call_aufgaben('{"action":"tick"}'::jsonb)$cmd$)$job$;
  end if;
end $$;

-- =============================================================================
-- 20261104100000_time_tracking.sql
-- Personen ohne Zeiterfassung (z. B. Praktikanten).
-- =============================================================================
alter table public.users add column if not exists time_tracking boolean not null default true;

-- Stempeln für Personen ohne Zeiterfassung verhindern (alle Wege: Handy, Tablet, Nachtrag)
create or replace function private.time_logs_require_tracking() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.users u where u.id = new.user_id and not u.time_tracking) then
    raise exception 'Für diese Person ist keine Zeiterfassung vorgesehen.' using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists time_logs_require_tracking on public.time_logs;
create trigger time_logs_require_tracking before insert on public.time_logs
  for each row execute function private.time_logs_require_tracking();

-- „Nicht eingestempelt“-Meldung: nur Personen mit Zeiterfassung
create or replace function private.no_show_check() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    record;
  v_count    integer := 0;
begin
  select * into v_settings from public.rule_settings;
  for v_shift in
    select s.id, s.user_id, s.starts_at, s.is_acquisition, u.first_name, u.last_name, l.name as location
    from public.shifts s
    join public.users u on u.id = s.user_id and u.is_active and u.time_tracking
    join public.locations l on l.id = s.location_id
    where s.shift_type = 'work'
      and s.starts_at <= now() - make_interval(mins => v_settings.late_tolerance_minutes)
      and s.starts_at > now() - interval '2 hours'
      and s.ends_at > now()
      and s.created_at < s.starts_at                                    -- nachträglich geplant → keine Meldung
      and (s.note is null or s.note not like 'Aushilfsschicht%')        -- entsteht erst beim Einstempeln
      -- eingestempelt (ab 1 Std. vor Beginn) …
      and not exists (
        select 1 from public.time_logs t
        where t.user_id = s.user_id and t.event_type = 'clock_in' and t.approval_status <> 'rejected'
          and t.recorded_at >= s.starts_at - interval '1 hour')
      -- … oder noch von vorher anwesend
      and coalesce((
        select t.event_type <> 'clock_out' from public.time_logs t
        where t.user_id = s.user_id and t.approval_status <> 'rejected' and t.recorded_at > now() - interval '14 hours'
        order by t.recorded_at desc limit 1), false) = false
  loop
    insert into public.no_show_alerts (shift_id) values (v_shift.id) on conflict do nothing;
    continue when not found;
    perform private.call_telegram(jsonb_build_object(
      'type', 'not_checked_in',
      'name', v_shift.first_name || ' ' || v_shift.last_name,
      'location', v_shift.location,
      'start', to_char(v_shift.starts_at at time zone 'Europe/Berlin', 'HH24:MI'),
      'acquisition', v_shift.is_acquisition));
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- 18-Uhr-Abfrage (Krank/Schule/Urlaub?): nur Personen mit Zeiterfassung
create or replace function public.absence_candidates(p_day date)
returns table (user_id uuid, first_name text, last_name text)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  where u.is_active and u.role <> 'admin' and u.time_tracking
    and extract(isodow from p_day) <> 7  -- Sonntag: niemand eingeplant, keine Nachfrage
    and (e.employment_start is null or e.employment_start <= p_day)
    and (e.employment_end is null or e.employment_end >= p_day)
    and not exists (
      select 1 from public.shifts s
      where s.user_id = u.id and s.starts_at >= private.berlin_day_start(p_day) and s.starts_at < private.berlin_day_start(p_day + 1))
    and not exists (
      select 1 from public.time_logs t
      where t.user_id = u.id and t.approval_status <> 'rejected'
        and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1))
    and (
      select count(distinct s.shift_date) from public.shifts s
      where s.user_id = u.id
        and s.shift_date between date_trunc('week', p_day)::date and date_trunc('week', p_day)::date + 6
    ) < coalesce(e.work_days_per_week, 5)
    -- Samstag arbeitet meist nur eine Person: alle anderen automatisch frei (keine Frage) –
    -- außer im eigenen Studio hat an dem Tag niemand eingestempelt
    and not (
      extract(isodow from p_day) = 6
      and exists (
        select 1 from public.time_logs t
        where t.location_id = u.home_location_id and t.event_type = 'clock_in' and t.approval_status <> 'rejected'
          and t.recorded_at >= private.berlin_day_start(p_day) and t.recorded_at < private.berlin_day_start(p_day + 1)))
  order by u.last_name, u.first_name
$$;
revoke execute on function public.absence_candidates(date) from public, anon, authenticated;
grant execute on function public.absence_candidates(date) to service_role;

-- Wochenbericht: nur Personen mit Zeiterfassung
create or replace function public.weekly_report(p_from date, p_to date)
returns table (
  user_id                   uuid,
  first_name                text,
  last_name                 text,
  role                      public.user_role,
  target_minutes            integer,
  worked_minutes            integer,
  credit_minutes            integer,
  late_count                integer,
  late_minutes              integer,
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_days                 integer,
  forgotten_count           integer
)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, u.role,
         coalesce(e.weekly_target_minutes, 0),
         coalesce(sum(s.worked_minutes), 0)::integer,
         coalesce(sum(s.credit_minutes), 0)::integer,
         (count(*) filter (where s.late_minutes > 0))::integer,
         coalesce(sum(s.late_minutes), 0)::integer,
         coalesce(sum(s.overtime_pending_minutes), 0)::integer,
         coalesce(sum(s.overtime_approved_minutes), 0)::integer,
         (count(*) filter (where s.open_session))::integer,
         (select count(*) from public.time_logs t
          where t.user_id = u.id and t.source = 'auto_checkout'
            and t.recorded_at >= private.berlin_day_start(p_from)
            and t.recorded_at < private.berlin_day_start(p_to + 1))::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  cross join lateral public.work_day_summary(u.id, p_from, p_to) s
  where u.is_active and u.role <> 'admin' and u.time_tracking
  group by u.id, u.first_name, u.last_name, u.role, e.weekly_target_minutes
  order by u.last_name, u.first_name
$$;
revoke execute on function public.weekly_report(date, date) from public, anon, authenticated;
grant execute on function public.weekly_report(date, date) to service_role;

revoke execute on function private.time_logs_require_tracking() from public, anon, authenticated;

-- =============================================================================
-- 20261104110000_notes_checkin_gate.sql
-- Aufgaben: Mitarbeiter nur eingecheckt.
-- =============================================================================
-- Zeiterfassung pro Person (auch in ClockIns Migration 20261104100000_time_tracking.sql)
alter table public.users add column if not exists time_tracking boolean not null default true;

-- Gerade eingecheckt? Letzte gültige Buchung der letzten 16 Stunden ist nicht „Gehen“
create or replace function private.is_checked_in(p_user uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((
    select t.event_type <> 'clock_out'
    from public.time_logs t
    where t.user_id = p_user
      and t.approval_status <> 'rejected'
      and t.recorded_at > now() - interval '16 hours'
    order by t.recorded_at desc
    limit 1), false)
$$;

-- Darf die angemeldete Person gerade an ihre Aufgaben?
create or replace function private.note_gate_ok() returns boolean
language sql stable security definer set search_path = '' as $$
  select private.is_admin() or private.is_manager() or exists (
    select 1 from public.users u
    where u.auth_user_id = (select auth.uid())
      and u.is_active
      and (not u.time_tracking or private.is_checked_in(u.id))
  )
$$;

-- Zugriff: Leitung wie bisher (betreute Seiten), Mitarbeiter nur eingecheckt, Studio-PC Team-Seiten
create or replace function private.can_access_note(p_space public.note_space, p_owner uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select (private.is_staff() and (
            private.can_oversee_note(p_space, p_owner)
            or (private.note_gate_ok() and (p_owner = (select auth.uid()) or p_space = 'team'))))
      or (p_space = 'team' and private.is_studio_pc())
$$;

-- Eigene Rechte für die App – zusätzlich: gesperrt (nicht eingecheckt)
create or replace function public.note_access() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'oversee', private.is_admin() or private.is_manager(),
    'admin', private.is_admin(),
    'studio', private.is_studio_pc(),
    'studio_name', (select k.name from public.kiosk_devices k
                    where k.auth_user_id = (select auth.uid()) and k.is_active limit 1),
    'studio_location', (select k.location_id from public.kiosk_devices k
                        where k.auth_user_id = (select auth.uid()) and k.is_active limit 1),
    'locked', private.is_staff() and not private.note_gate_ok() and not private.is_studio_pc()
  )
$$;

-- Wer darf gerade an seine Aufgaben (für die Reiter am Studio-PC und in der Team-Übersicht)?
-- Sichtbar wie note_day_plan: selbst, betreute Personen, Studio-PC sein Studio, Server alle.
create or replace function public.note_unlocked() returns table (user_id uuid, unlocked boolean)
language sql stable security definer set search_path = '' as $$
  with pc as (
    select k.location_id from public.kiosk_devices k
    where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
    limit 1
  )
  select u.auth_user_id, (not u.time_tracking or private.is_checked_in(u.id))
  from public.users u
  where u.is_active
    and u.auth_user_id is not null
    and (
      (select auth.uid()) is null
      or u.auth_user_id = (select auth.uid())
      or private.manages_user(u.id)
      or u.home_location_id = (select pc.location_id from pc)
    )
$$;

revoke execute on function private.is_checked_in(uuid), private.note_gate_ok() from public, anon, authenticated;
revoke execute on function public.note_unlocked() from public, anon;
grant execute on function public.note_unlocked() to authenticated, service_role;

-- =============================================================================
-- 20261105090000_notes_task_rules.sql
-- Aufgaben: Fotonachweis und Verschieben.
-- =============================================================================
create or replace function private.note_pages_task_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_old_moves integer := case when (old.props ->> '__moves') ~ '^\d+$' then (old.props ->> '__moves')::integer else 0 end;
  v_new_moves integer := case when (new.props ->> '__moves') ~ '^\d+$' then (new.props ->> '__moves')::integer else 0 end;
begin
  if private.is_note_lead() then
    return new;
  end if;
  if coalesce(old.props ->> '__photo', '') = 'true' and coalesce(new.props ->> '__photo', '') <> 'true' then
    new.props := jsonb_set(coalesce(new.props, '{}'::jsonb), '{__photo}', 'true'::jsonb);
  end if;
  if v_old_moves > v_new_moves then
    new.props := jsonb_set(coalesce(new.props, '{}'::jsonb), '{__moves}', to_jsonb(v_old_moves));
  end if;
  return new;
end $$;

drop trigger if exists note_pages_task_guard on public.note_pages;
create trigger note_pages_task_guard before update of props on public.note_pages
  for each row execute function private.note_pages_task_guard();

revoke execute on function private.note_pages_task_guard() from public, anon, authenticated;

-- =============================================================================
-- 20261106090000_notes_assigned_visible.sql
-- Aufgaben: Zugewiesenes ist immer sichtbar.
-- =============================================================================
-- Alle Personen, die eine Aufgabe nennt: Personen-Eigenschaften (Listen von IDs) und Tagesfokus (__focus)
create or replace function private.note_people_of(p_props jsonb) returns setof text
language sql immutable set search_path = '' as $$
  select v
  from jsonb_each(coalesce(p_props, '{}'::jsonb)) e
  cross join lateral jsonb_array_elements_text(case when jsonb_typeof(e.value) = 'array' then e.value else '[]'::jsonb end) v
  union
  select k
  from jsonb_object_keys(case when jsonb_typeof(p_props -> '__focus') = 'object' then p_props -> '__focus' else '{}'::jsonb end) k
$$;

-- Darf ich diese (nicht gelöschte) Aufgabe sehen, weil sie mir bzw. meinem Studio (Studio-PC) zugewiesen ist?
create or replace function private.note_assigned_ok(p_props jsonb, p_deleted timestamptz) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_deleted is null and p_props is not null and (
    (private.is_staff() and private.note_gate_ok()
      and ((select auth.uid())::text in (select private.note_people_of(p_props))))
    or (private.is_studio_pc() and exists (
      select 1
      from private.note_people_of(p_props) x
      join public.users u on u.auth_user_id::text = x and u.is_active
      join public.kiosk_devices k on k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
      where u.home_location_id = k.location_id))
  )
$$;

-- Liste (Datenbank), in der mir etwas zugewiesen ist – nur lesen
create or replace function private.note_parent_of_assigned(p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.note_pages c
    where c.parent_id = p_id and private.note_assigned_ok(c.props, c.deleted_at)
  )
$$;

drop policy if exists note_pages_select on public.note_pages;
create policy note_pages_select on public.note_pages for select to authenticated
  using (
    (select private.can_see_note(space, owner_id, deleted_at))
    or private.note_assigned_ok(props, deleted_at)
    or (kind = 'database' and deleted_at is null and private.note_parent_of_assigned(id))
  );

-- Abhaken/Bearbeiten der zugewiesenen Aufgabe (nicht der Liste)
drop policy if exists note_pages_update on public.note_pages;
create policy note_pages_update on public.note_pages for update to authenticated
  using ((select private.can_see_note(space, owner_id, deleted_at)) or private.note_assigned_ok(props, deleted_at))
  with check ((select private.can_access_note(space, owner_id)) or private.note_assigned_ok(props, deleted_at));

-- Inhalt, Kommentare, Dateien (z. B. Fotonachweis) und Gutschriften hängen an can_access_note_id
create or replace function private.can_access_note_id(p_id uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.note_pages p
    where p.id = p_id
      and (private.can_see_note(p.space, p.owner_id, p.deleted_at) or private.note_assigned_ok(p.props, p.deleted_at))
  )
$$;

revoke execute on function private.note_people_of(jsonb), private.note_assigned_ok(jsonb, timestamptz), private.note_parent_of_assigned(uuid)
  from public, anon;
grant execute on function private.note_people_of(jsonb), private.note_assigned_ok(jsonb, timestamptz), private.note_parent_of_assigned(uuid)
  to authenticated, service_role;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261029090000_school_reminder.sql

-- =============================================================================
-- Clock-In · Erinnerung „Tobi: Bitte Schule aktualisieren“
-- =============================================================================
-- Am ersten Montag jedes Monats um 9 Uhr per Telegram an Tobias (Admin, Vorname „Tobi…“) –
-- gibt es ihn nicht, an alle Admins. (Mehrfach ausführbar.)
-- =============================================================================

create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_hour     integer := extract(hour from v_local);
begin
  select * into v_settings from public.rule_settings;
  if v_hour = v_settings.auto_checkout_hour then
    perform private.auto_checkout();
  end if;
  if v_hour = v_settings.absence_check_hour and extract(isodow from v_local) <> 7 then  -- Sonntag nie
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_local::date));
  end if;
  if extract(isodow from v_local) = v_settings.weekly_report_dow and v_hour = v_settings.weekly_report_hour then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_local)::date, 'to', v_local::date));
  end if;
  -- Erste Woche im Monat (erster Montag, 9 Uhr): Erinnerung an Tobias, die Schultermine (IST) zu aktualisieren
  if extract(isodow from v_local) = 1 and extract(day from v_local) <= 7 and v_hour = 9 then
    perform private.call_telegram(jsonb_build_object(
      'type', 'school_reminder',
      'user_id', (select u.id from public.users u
                  where u.role = 'admin' and u.is_active and u.first_name ilike 'Tobi%'
                  order by u.first_name limit 1)));
  end if;
  if extract(day from v_local) = 1 and v_hour = v_settings.monthly_report_hour
     and coalesce(v_settings.monthly_report_email, '') <> '' then
    perform private.call_telegram(jsonb_build_object('type', 'monthly_report', 'month', date_trunc('month', v_local)::date));
  end if;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;


-- >>> 20261104090000_less_logs.sql

-- =============================================================================
-- Clock-In · Weniger Logs und Datenverkehr (Supabase Free Plan)
-- =============================================================================
-- * Cron „clockin-staffing“: alle 5 Min. statt jede Minute und nur 6–22 Uhr Berliner Zeit
--   (UTC-Fenster 4–21 Uhr deckt Sommer- und Winterzeit ab; die Funktion prüft die Berliner Stunde).
--   Meldungen „Studio nicht besetzt“ / „nicht eingestempelt“ kommen dadurch höchstens ~5 Min. später;
--   doppelt kommt nichts (staffing_alerts / no_show_alerts merken sich, was schon gemeldet wurde).
-- * cron.job_run_details: täglicher Job löscht Einträge älter als 3 Tage.
-- * Tablet: kiosk_ping liefert den letzten Scan (scanned_at) – nach einem Scan fragt das Tablet kurz
--   schneller nach. Buchungen der letzten 3 Min. statt 1 Min. (Tablet pingt nachts nur jede Minute).
-- * Admin-Zähler: eine Abfrage (admin_open_counts) statt vier einzelner Zählungen.
-- (Mehrfach ausführbar.)
-- =============================================================================

alter table public.kiosk_qr add column if not exists scanned_at timestamptz;

-- Tablet-Ping
create or replace function public.kiosk_ping(p_location_id uuid default null, p_since timestamptz default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_device public.kiosk_devices;
  v_net    cidr := private.client_network();
  v_loc    uuid;
  v_qr     public.kiosk_qr;
  v_recent jsonb;
  v_grace  integer;
begin
  select * into v_device from public.kiosk_devices where auth_user_id = auth.uid() and is_active;
  if not found then
    raise exception 'Dieses Konto ist kein aktives Tablet.';
  end if;
  v_loc := coalesce(v_device.location_id, p_location_id);
  if not exists (select 1 from public.locations where id = v_loc and is_active) then
    raise exception 'Bitte am Tablet ein Studio wählen.';
  end if;

  if v_net is not null then
    insert into public.kiosk_networks (device_id, network) values (v_device.id, v_net)
    on conflict (device_id, network) do update set last_seen_at = now()
      where public.kiosk_networks.last_seen_at < now() - interval '1 minute';
  end if;

  select * into v_qr from public.kiosk_qr where device_id = v_device.id;
  if not found or v_qr.issued_at < now() - interval '30 seconds' or v_qr.location_id <> v_loc then
    insert into public.kiosk_qr (device_id, token, prev_token, issued_at, location_id, last_seen_at)
    values (v_device.id, encode(extensions.gen_random_bytes(12), 'hex'), null, now(), v_loc, now())
    on conflict (device_id) do update
      set prev_token = public.kiosk_qr.token, token = excluded.token, issued_at = now(),
          location_id = excluded.location_id, last_seen_at = now()
    returning * into v_qr;
  elsif v_qr.last_seen_at < now() - interval '1 minute' then
    update public.kiosk_qr set last_seen_at = now() where device_id = v_device.id;
  end if;

  -- on_time: Gehen spätestens zum Schichtende (+ Überstunden-Schwelle) → Tablet zeigt „Good Boy“
  select overtime_threshold_minutes into v_grace from public.rule_settings;
  select coalesce(jsonb_agg(jsonb_build_object(
           'first_name', u.first_name, 'event_type', t.event_type, 'recorded_at', t.recorded_at,
           'on_time', t.event_type = 'clock_out' and s.id is not null
                      and t.recorded_at <= s.ends_at + make_interval(mins => coalesce(v_grace, 5)))
           order by t.received_at), '[]'::jsonb)
    into v_recent
  from public.time_logs t
  join public.users u on u.id = t.user_id
  left join public.shifts s on s.id = t.shift_id
  where t.kiosk_device_id = v_device.id
    and t.received_at > greatest(coalesce(p_since, now()), now() - interval '3 minutes');

  return jsonb_build_object('token', v_qr.token, 'location_id', v_loc, 'now', now(), 'recent', v_recent,
                            'scanned_at', v_qr.scanned_at);
end $$;

-- Scan am Handy
create or replace function public.stamp_check(p_token text, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  -- Scan merken: das Tablet fragt dann kurz schneller nach, damit die Begrüßung sofort erscheint
  update public.kiosk_qr set scanned_at = now() where device_id = v_ctx.o_device;
  select * into v_state from private.stamp_state(v_ctx.o_user);
  return jsonb_build_object(
    'location', (select name from public.locations where id = v_ctx.o_location),
    'state', v_state.o_state, 'since', v_state.o_since, 'registered', v_ctx.o_registered,
    'unverified', v_ctx.o_unverified);
end $$;

-- Minuten-Prüfungen: nur 6–22 Uhr Berliner Zeit und nicht am Sonntag
create or replace function private.minute_checks() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_local timestamp := now() at time zone 'Europe/Berlin';
begin
  if extract(isodow from v_local) = 7 or extract(hour from v_local) not between 6 and 22 then
    return;
  end if;
  perform private.staffing_check();
  perform private.no_show_check();
end $$;

-- Offene Freigaben für die Navigation (Nachträge, Überstunden, früher gegangen, Schichttausch) in einer
-- Abfrage. security invoker: es zählt genau, was die angemeldete Person auch bisher sehen durfte (RLS).
create or replace function public.admin_open_counts() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'approvals', (select count(*) from public.time_logs where approval_status = 'pending'),
    'overtime',  (select count(*) from public.time_logs where overtime_status = 'pending'),
    'early',     (select count(*) from public.time_logs where early_status = 'pending'),
    'swaps',     (select count(*) from public.swap_requests where status = 'pending'))
$$;
revoke execute on function public.admin_open_counts() from public, anon;
grant execute on function public.admin_open_counts() to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- Zeitpläne (pg_cron läuft in UTC)
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    execute $job$select cron.schedule('clockin-staffing', '*/5 4-21 * * *', 'select private.minute_checks()')$job$;
    execute $job$select cron.schedule('clockin-cron-cleanup', '17 3 * * *',
      $cmd$delete from cron.job_run_details where end_time < now() - interval '3 days'$cmd$)$job$;
  end if;
end $$;

-- >>> 20261108090000_shift_wishes_pc_plan_stats.sql

-- =============================================================================
-- Clock-In · Schichtwünsche · Dienstplan am Studio-PC (QR der Studioleitung) · Ausstempel-Statistik
-- =============================================================================
-- 1) Schichtwünsche: Mitarbeitende wünschen sich pro Tag eine Lage („früh“, „mittel“, „spät“) in einem
--    Studio – nur heute bis heute + 56 Tage (Europe/Berlin). Die Studioleitung gibt frei (→ normale Schicht
--    mit den Zeiten der Lage) oder lehnt ab. Keine Benachrichtigung an Admins, nichts in deren Freigaben.
--    Zeiten der Lagen: shift_slots (Standard für alle Studios, je Studio überschreibbar).
-- 2) Studio-PC: sieht den ganzen Dienstplan (nur lesen). Planen erst, wenn die Studioleitung den QR-Code am
--    PC mit ihrem registrierten Stempel-Handy scannt (pc_plan_tokens). Die Edge Function „pc-plan“ holt danach
--    eine Sitzung dieser Studioleitung für den PC; die App sperrt nach 5 Min. ohne Bedienung wieder.
-- 3) Ausstempel-Statistik: 10 Kennzahlen je „Gehen“, fest der Person zugeordnet (shift_reports).
-- (Mehrfach ausführbar.)
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1) Schichtwünsche
-- ---------------------------------------------------------------------------
create table if not exists public.shift_slots (
  id          uuid primary key default gen_random_uuid(),
  location_id uuid references public.locations (id) on delete cascade,  -- leer = Standard für alle Studios
  slot        text not null check (slot in ('early', 'mid', 'late')),
  starts      time not null,
  ends        time not null check (ends > starts)
);
create unique index if not exists shift_slots_unique on public.shift_slots (coalesce(location_id, '00000000-0000-0000-0000-000000000000'::uuid), slot);
comment on table public.shift_slots is 'Zeiten der Wunsch-Lagen früh/mittel/spät (location_id leer = Standard für alle Studios)';

-- Studiostandard (aus den üblichen Schichten): früh 08:00–14:30, mittel 11:00–17:30, spät 14:30–21:00
insert into public.shift_slots (location_id, slot, starts, ends) values
  (null, 'early', '08:00', '14:30'),
  (null, 'mid',   '11:00', '17:30'),
  (null, 'late',  '14:30', '21:00')
on conflict do nothing;

alter table public.shift_slots enable row level security;
drop policy if exists shift_slots_select on public.shift_slots;
create policy shift_slots_select on public.shift_slots for select to authenticated
  using ((select private.is_staff()) or (select private.current_kiosk_id()) is not null);
drop policy if exists shift_slots_write on public.shift_slots;
create policy shift_slots_write on public.shift_slots for all to authenticated
  using ((select private.is_admin())) with check ((select private.is_admin()));
grant select on public.shift_slots to authenticated;
grant insert, update, delete on public.shift_slots to authenticated;

create table if not exists public.shift_wishes (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.users (id) on delete cascade,
  location_id uuid not null references public.locations (id) on delete cascade,
  day         date not null,
  slot        text not null check (slot in ('early', 'mid', 'late')),
  status      text not null default 'open' check (status in ('open', 'approved', 'rejected')),
  shift_id    uuid references public.shifts (id) on delete set null,
  decided_by  uuid references public.users (id) on delete set null,
  decided_at  timestamptz,
  created_at  timestamptz not null default now()
);
create unique index if not exists shift_wishes_unique on public.shift_wishes (user_id, day, location_id, slot) where status <> 'rejected';
create index if not exists shift_wishes_day on public.shift_wishes (day, location_id);
comment on table public.shift_wishes is 'Dienstplanwünsche (früh/mittel/spät) – noch keine fixe Schichteinteilung';

alter table public.shift_wishes enable row level security;
-- Sehen: eigene Wünsche; Studioleitung (und Admin) die Wünsche ihrer Studios; Studio-PC (nur lesen)
drop policy if exists shift_wishes_select on public.shift_wishes;
create policy shift_wishes_select on public.shift_wishes for select to authenticated
  using (
    user_id = (select private.current_user_id())
    or private.manages_location(location_id)
    or (select private.current_kiosk_id()) is not null
  );
-- Schreiben nur über die Funktionen unten
revoke insert, update, delete on public.shift_wishes from authenticated, anon;
grant select on public.shift_wishes to authenticated;

-- Zeiten einer Lage in einem Studio (Studio vor Standard)
create or replace function private.slot_times(p_location uuid, p_slot text, out o_starts time, out o_ends time)
language sql stable security definer set search_path = '' as $$
  select s.starts, s.ends from public.shift_slots s
  where s.slot = p_slot and (s.location_id = p_location or s.location_id is null)
  order by s.location_id is null
  limit 1
$$;

-- Wunsch eintragen (eigener Account)
create or replace function public.shift_wish_create(p_location uuid, p_day date, p_slot text) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user  uuid := private.current_user_id();
  v_today date := (now() at time zone 'Europe/Berlin')::date;
  v_id    uuid;
begin
  if v_user is null then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  if p_slot not in ('early', 'mid', 'late') then
    raise exception 'Bitte „früh“, „mittel“ oder „spät“ wählen.';
  end if;
  if p_day < v_today or p_day > v_today + 56 then
    raise exception 'Wünsche gehen nur für heute bis in 8 Wochen.';
  end if;
  if not exists (select 1 from public.locations where id = p_location and is_active) then
    raise exception 'Studio nicht gefunden.';
  end if;
  insert into public.shift_wishes (user_id, location_id, day, slot)
  values (v_user, p_location, p_day, p_slot)
  on conflict do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Diesen Wunsch hast du schon eingetragen.';
  end if;
  return v_id;
end $$;

-- Eigenen offenen Wunsch zurückziehen
create or replace function public.shift_wish_withdraw(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  delete from public.shift_wishes
  where id = p_id and user_id = private.current_user_id() and status = 'open';
  if not found then
    raise exception 'Nur eigene, noch offene Wünsche können zurückgezogen werden.';
  end if;
end $$;

-- Studioleitung: freigeben (→ feste Schicht) oder ablehnen
create or replace function public.shift_wish_decide(p_id uuid, p_ok boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_wish  public.shift_wishes;
  v_slot  record;
  v_shift uuid;
begin
  select * into v_wish from public.shift_wishes where id = p_id for update;
  if not found or v_wish.status <> 'open' then
    raise exception 'Der Wunsch ist nicht mehr offen.';
  end if;
  if not private.manages_location(v_wish.location_id) then
    raise exception 'Nur die Studioleitung dieses Studios kann Wünsche freigeben.' using errcode = '42501';
  end if;
  if p_ok then
    select * into v_slot from private.slot_times(v_wish.location_id, v_wish.slot);
    insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note, created_by)
    values (v_wish.user_id, v_wish.location_id, 'work',
            (v_wish.day + v_slot.o_starts) at time zone 'Europe/Berlin',
            (v_wish.day + v_slot.o_ends) at time zone 'Europe/Berlin',
            null, private.current_user_id())
    returning id into v_shift;
  end if;
  update public.shift_wishes
     set status = case when p_ok then 'approved' else 'rejected' end,
         shift_id = v_shift, decided_by = private.current_user_id(), decided_at = now()
   where id = p_id;
  return v_shift;
exception when exclusion_violation then
  raise exception 'Die Person hat zu dieser Zeit schon einen Eintrag im Dienstplan.';
end $$;

revoke execute on function public.shift_wish_create(uuid, date, text), public.shift_wish_withdraw(uuid),
  public.shift_wish_decide(uuid, boolean) from public, anon;
grant execute on function public.shift_wish_create(uuid, date, text), public.shift_wish_withdraw(uuid),
  public.shift_wish_decide(uuid, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 2) Dienstplan am Studio-PC
-- ---------------------------------------------------------------------------
-- Studio-PC sieht den ganzen Plan (bisher nur ±1 Tag für die Tablets)
drop policy if exists shifts_select on public.shifts;
create policy shifts_select on public.shifts for select to authenticated
  using (
    (select private.is_staff())
    or (select private.is_studio_pc())
    or ((select private.current_kiosk_id()) is not null
        and starts_at between now() - interval '1 day' and now() + interval '1 day')
  );

create table if not exists public.pc_plan_tokens (
  token        text primary key,
  device_id    uuid not null references public.kiosk_devices (id) on delete cascade,
  created_at   timestamptz not null default now(),
  unlocked_by  uuid references public.users (id) on delete cascade,
  unlocked_at  timestamptz,
  claimed_at   timestamptz
);
alter table public.pc_plan_tokens enable row level security;
revoke all on public.pc_plan_tokens from authenticated, anon;  -- nur über die Funktionen

-- PC: neuen QR-Code für die Planungs-Freigabe holen
create or replace function public.pc_plan_challenge() returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_device uuid;
  v_token  text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  select k.id into v_device from public.kiosk_devices k
  where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc';
  if v_device is null then
    raise exception 'Nur am Studio-PC.';
  end if;
  delete from public.pc_plan_tokens where device_id = v_device or created_at < now() - interval '1 hour';
  insert into public.pc_plan_tokens (token, device_id) values (v_token, v_device);
  return v_token;
end $$;

-- PC: wurde der Code von einer Studioleitung bestätigt?
create or replace function public.pc_plan_status(p_token text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('unlocked', t.unlocked_by is not null and t.claimed_at is null,
                            'name', u.first_name || ' ' || u.last_name)
  from public.pc_plan_tokens t
  join public.kiosk_devices k on k.id = t.device_id and k.auth_user_id = (select auth.uid())
  left join public.users u on u.id = t.unlocked_by
  where t.token = p_token
$$;

-- Handy der Studioleitung: Code bestätigen. Geprüft: aktive Studioleitung, eigenes registriertes Stempel-Handy,
-- Code frisch (2 Min.), PC im Heimatstudio der Studioleitung oder in einem anderen Studio (dort nur lesen).
create or replace function public.pc_plan_unlock(p_token text, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user public.users;
  v_tok  public.pc_plan_tokens;
  v_loc  text;
begin
  select * into v_user from public.users where id = private.current_user_id() and is_active;
  if not found or v_user.role <> 'manager' then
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
end $$;

-- Edge Function „pc-plan“ (Aufruf mit der Sitzung des PCs): Freigabe einlösen → Login-Name der Studioleitung
create or replace function public.pc_plan_claim(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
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
  from public.users u where u.id = v_tok.unlocked_by and u.is_active and u.role = 'manager';
  if v_auth is null then
    raise exception 'Studioleitung nicht mehr aktiv.' using errcode = '42501';
  end if;
  return jsonb_build_object('auth_user_id', v_auth, 'user_id', v_tok.unlocked_by, 'home_location_id', v_home);
end $$;

revoke execute on function public.pc_plan_challenge(), public.pc_plan_status(text), public.pc_plan_unlock(text, text),
  public.pc_plan_claim(text) from public, anon;
grant execute on function public.pc_plan_challenge(), public.pc_plan_status(text), public.pc_plan_unlock(text, text),
  public.pc_plan_claim(text) to authenticated;

-- ---------------------------------------------------------------------------
-- 3) Ausstempel-Statistik
-- ---------------------------------------------------------------------------
create table if not exists public.shift_reports (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.users (id) on delete cascade,
  location_id      uuid references public.locations (id) on delete set null,
  time_log_id      uuid unique references public.time_logs (id) on delete set null,
  created_at       timestamptz not null default now(),
  trainings        integer not null default 0 check (trainings >= 0),
  kvs              integer not null default 0 check (kvs >= 0),
  pts_given        integer not null default 0 check (pts_given >= 0),
  direct_contacts  integer not null default 0 check (direct_contacts >= 0),
  vip_contacts     integer not null default 0 check (vip_contacts >= 0),
  flyers           integer not null default 0 check (flyers >= 0),
  called_former    integer not null default 0 check (called_former >= 0),
  called_wellpass  integer not null default 0 check (called_wellpass >= 0),
  called_leads     integer not null default 0 check (called_leads >= 0),
  pts_booked       integer not null default 0 check (pts_booked >= 0),
  constraint shift_reports_not_all_zero check (
    trainings + kvs + pts_given + direct_contacts + vip_contacts + flyers
    + called_former + called_wellpass + called_leads + pts_booked > 0)
);
create index if not exists shift_reports_user on public.shift_reports (user_id, created_at);
create index if not exists shift_reports_created on public.shift_reports (created_at);
comment on table public.shift_reports is 'Statistik-Feedback beim Ausstempeln (eine Zeile je „Gehen“, fest der Person zugeordnet)';
comment on column public.shift_reports.trainings is 'Gegebene Trainings (einzelne Personen)';
comment on column public.shift_reports.kvs is 'Gemachte KVs';
comment on column public.shift_reports.pts_given is 'Gegebene PTs (einzelne Personen)';
comment on column public.shift_reports.direct_contacts is 'Direktansprachen';
comment on column public.shift_reports.vip_contacts is 'VIP Ansprachen';
comment on column public.shift_reports.flyers is 'Verteilte Flyer';
comment on column public.shift_reports.called_former is 'Angerufene Ehemalige';
comment on column public.shift_reports.called_wellpass is 'Angerufene Wellpassler';
comment on column public.shift_reports.called_leads is 'Angerufene Interessenten/Leads';
comment on column public.shift_reports.pts_booked is 'Ausgemachte PTs';

alter table public.shift_reports enable row level security;
-- Sehen: eigene Zahlen; Studioleitung die Leute ihres Heimatstudios; Admins alles
drop policy if exists shift_reports_select on public.shift_reports;
create policy shift_reports_select on public.shift_reports for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
revoke insert, update, delete on public.shift_reports from authenticated, anon;  -- nur beim Gehen (Funktion)
grant select on public.shift_reports to authenticated;

-- Beim Gehen: Kennzahlen der Schicht speichern (nur die ausstempelnde Person, direkt nach ihrem „Gehen“)
create or replace function public.shift_report_submit(p_values jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := private.current_user_id();
  v_log  public.time_logs;
  v_id   uuid;
  n      integer[];
begin
  if v_user is null then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  select * into v_log from public.time_logs
  where user_id = v_user and approval_status <> 'rejected' and recorded_at > now() - interval '16 hours'
  order by recorded_at desc limit 1;
  if not found or v_log.event_type <> 'clock_out' or v_log.received_at < now() - interval '30 minutes' then
    raise exception 'Die Statistik wird direkt nach dem Ausstempeln eingetragen.';
  end if;
  n := array[
    coalesce((p_values ->> 'trainings')::integer, 0), coalesce((p_values ->> 'kvs')::integer, 0),
    coalesce((p_values ->> 'pts_given')::integer, 0), coalesce((p_values ->> 'direct_contacts')::integer, 0),
    coalesce((p_values ->> 'vip_contacts')::integer, 0), coalesce((p_values ->> 'flyers')::integer, 0),
    coalesce((p_values ->> 'called_former')::integer, 0), coalesce((p_values ->> 'called_wellpass')::integer, 0),
    coalesce((p_values ->> 'called_leads')::integer, 0), coalesce((p_values ->> 'pts_booked')::integer, 0)];
  if exists (select 1 from unnest(n) x where x < 0 or x > 10000) then
    raise exception 'Bitte nur ganze Zahlen ab 0 eintragen.';
  end if;
  if (select sum(x) from unnest(n) x) = 0 then
    raise exception 'Bitte trag mindestens eine Kennzahl ein – überall 0 geht nicht.';
  end if;
  insert into public.shift_reports (user_id, location_id, time_log_id, trainings, kvs, pts_given, direct_contacts,
                                    vip_contacts, flyers, called_former, called_wellpass, called_leads, pts_booked)
  values (v_user, v_log.location_id, v_log.id, n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9], n[10])
  on conflict (time_log_id) do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Für dieses Ausstempeln ist die Statistik schon gespeichert.';
  end if;
  return v_id;
end $$;
revoke execute on function public.shift_report_submit(jsonb) from public, anon;
grant execute on function public.shift_report_submit(jsonb) to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- >>> 20261108100000_notes_studio_teams_prestige.sql

-- =============================================================================
-- Aufgaben · Studio-Trennung, Aushilfe im Gaststudio, Blitzi-Prestige (Items, Spitzname), Feierabend-Punkt
-- =============================================================================
-- * Studio-Trennung: Wochen-/Monatsaufgaben eines Studios (Zeilen mit Eigenschaft studio + rhythm) sehen nur
--   Admins, die Studioleitung dieses Studios, Leute mit diesem Heimatstudio, wer heute dort eingecheckt ist
--   (Aushilfe) und der Studio-PC dieses Studios. Zugewiesene Aufgaben bleiben für die zugewiesene Person sichtbar.
-- * Aushilfe: Am Studio-PC des Gaststudios erscheint, wer heute dort eingecheckt hat – mit den eigenen,
--   zugewiesenen Aufgaben und den Team-Aufgaben des Gaststudios.
-- * Blitzi-Prestige: Ab Stufe 30 wählt man 1 von 100 Items (bleibt für immer), Blitzi fängt bei Stufe 1 neu an.
--   Beim ersten Mal Pflicht-Spitzname (2–20 Zeichen). Gespeichert in blitzi_profiles.
-- * Feierabend: Wer beim Ausstempeln die Statistik abgibt (shift_reports, Clock-In), bekommt +1 Punkt.
-- (Mehrfach ausführbar.) Voraussetzung: 20261106090000_notes_assigned_visible.sql
-- =============================================================================

-- Heute (Berliner Tag) in diesem Studio eingestempelt?
create or replace function private.checked_in_today_at(p_user uuid, p_location uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.time_logs t
    where t.user_id = p_user and t.location_id = p_location and t.event_type = 'clock_in'
      and t.approval_status <> 'rejected'
      and t.recorded_at >= ((now() at time zone 'Europe/Berlin')::date)::timestamp at time zone 'Europe/Berlin')
$$;

-- Wo ist wer heute eingecheckt (letztes Kommen heute)? Für Studio-Dashboard und Aushilfe
create or replace function public.note_here_today() returns table (user_id uuid, location_id uuid)
language sql stable security definer set search_path = '' as $$
  select distinct on (u.id) u.auth_user_id, t.location_id
  from public.time_logs t
  join public.users u on u.id = t.user_id and u.is_active and u.auth_user_id is not null
  where private.is_note_user()
    and t.event_type = 'clock_in' and t.approval_status <> 'rejected' and t.location_id is not null
    and t.recorded_at >= ((now() at time zone 'Europe/Berlin')::date)::timestamp at time zone 'Europe/Berlin'
  order by u.id, t.recorded_at desc
$$;

-- Darf ich die Wochen-/Monatsaufgabe dieses Studios sehen? (Alle anderen Seiten: ja – wie bisher)
create or replace function private.note_studio_ok(p_props jsonb) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  v_studio uuid;
  v_me     public.users;
begin
  if p_props is null or not (p_props ? 'rhythm') or jsonb_typeof(p_props -> 'studio') <> 'string' then
    return true;
  end if;
  begin
    v_studio := (p_props ->> 'studio')::uuid;
  exception when others then
    return true;
  end;
  if private.is_admin() or private.manages_location(v_studio) then
    return true;
  end if;
  if exists (select 1 from public.kiosk_devices k
             where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc' and k.location_id = v_studio) then
    return true;
  end if;
  select * into v_me from public.users where auth_user_id = (select auth.uid()) and is_active;
  if not found then
    return false;
  end if;
  return v_me.home_location_id = v_studio or private.checked_in_today_at(v_me.id, v_studio);
end $$;

-- Zugewiesen: zusätzlich am Studio-PC des Gaststudios (Aushilfe heute dort eingecheckt)
create or replace function private.note_assigned_ok(p_props jsonb, p_deleted timestamptz) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_deleted is null and p_props is not null and (
    (private.is_staff() and private.note_gate_ok()
      and ((select auth.uid())::text in (select private.note_people_of(p_props))))
    or (private.is_studio_pc() and exists (
      select 1
      from private.note_people_of(p_props) x
      join public.users u on u.auth_user_id::text = x and u.is_active
      join public.kiosk_devices k on k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
      where u.home_location_id = k.location_id or private.checked_in_today_at(u.id, k.location_id)))
  )
$$;

drop policy if exists note_pages_select on public.note_pages;
create policy note_pages_select on public.note_pages for select to authenticated
  using (
    ((select private.can_see_note(space, owner_id, deleted_at)) and private.note_studio_ok(props))
    or private.note_assigned_ok(props, deleted_at)
    or (kind = 'database' and deleted_at is null and private.note_parent_of_assigned(id))
  );

drop policy if exists note_pages_update on public.note_pages;
create policy note_pages_update on public.note_pages for update to authenticated
  using (((select private.can_see_note(space, owner_id, deleted_at)) and private.note_studio_ok(props))
         or private.note_assigned_ok(props, deleted_at))
  with check (((select private.can_access_note(space, owner_id)) and private.note_studio_ok(props))
              or private.note_assigned_ok(props, deleted_at));

-- Reiter am Studio-PC: auch Aushilfen, die heute hier eingecheckt sind
create or replace function public.note_unlocked() returns table (user_id uuid, unlocked boolean)
language sql stable security definer set search_path = '' as $$
  with pc as (
    select k.location_id from public.kiosk_devices k
    where k.auth_user_id = (select auth.uid()) and k.is_active and k.kind = 'pc'
    limit 1
  )
  select u.auth_user_id, (not u.time_tracking or private.is_checked_in(u.id))
  from public.users u
  where u.is_active
    and u.auth_user_id is not null
    and (
      (select auth.uid()) is null
      or u.auth_user_id = (select auth.uid())
      or private.manages_user(u.id)
      or u.home_location_id = (select pc.location_id from pc)
      or private.checked_in_today_at(u.id, (select pc.location_id from pc))
    )
$$;

-- ---------------------------------------------------------------------------
-- Blitzi-Prestige
-- ---------------------------------------------------------------------------
create table if not exists public.blitzi_profiles (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  nickname   text check (nickname is null or char_length(nickname) between 2 and 20),
  prestige   integer not null default 0 check (prestige between 0 and 100),
  items      text[] not null default '{}',
  reset_day  date,                 -- Tag des letzten Prestiges: Blitzi zählt danach wieder ab Stufe 1
  updated_at timestamptz not null default now()
);
comment on table public.blitzi_profiles is 'Blitzi: Prestige (wie oft Stufe 30 + Item), Items (für immer), Spitzname';
alter table public.blitzi_profiles enable row level security;
drop policy if exists blitzi_profiles_select on public.blitzi_profiles;
create policy blitzi_profiles_select on public.blitzi_profiles for select to authenticated
  using ((select private.is_note_user()));
revoke insert, update, delete on public.blitzi_profiles from authenticated, anon;
grant select on public.blitzi_profiles to authenticated;

-- Stufe 30 erreicht → Item wählen (und beim ersten Mal den Spitznamen). Selbst oder am Studio-PC für die
-- Person, die dort gerade eingecheckt ist. Grobe Prüfung: seit dem letzten Prestige an mind. 29 Tagen Aufgaben.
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
  if v_prof.prestige >= 100 then
    raise exception 'Alle 100 Items sind schon gesammelt.';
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

-- ---------------------------------------------------------------------------
-- Feierabend-Punkt: je abgegebener Ausstempel-Statistik +1 (nur Tag und Person, keine Zahlen)
-- ---------------------------------------------------------------------------
create or replace function public.note_bonus_points(p_since timestamptz) returns table (user_id uuid, done_at timestamptz, ref text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.is_note_user() or to_regclass('public.shift_reports') is null then
    return;
  end if;
  return query execute
    'select u.auth_user_id, r.created_at, r.id::text
       from public.shift_reports r join public.users u on u.id = r.user_id and u.auth_user_id is not null
      where r.created_at >= $1'
    using p_since;
end $$;

revoke execute on function private.checked_in_today_at(uuid, uuid), private.note_studio_ok(jsonb) from public, anon;
grant execute on function private.checked_in_today_at(uuid, uuid), private.note_studio_ok(jsonb) to authenticated, service_role;
revoke execute on function public.note_here_today(), public.blitzi_prestige(uuid, text, text), public.note_bonus_points(timestamptz)
  from public, anon;
grant execute on function public.note_here_today(), public.blitzi_prestige(uuid, text, text), public.note_bonus_points(timestamptz)
  to authenticated, service_role;

-- >>> 20261109090000_shift_wish_no_times.sql

-- =============================================================================
-- Clock-In · Schichtwunsch annehmen ohne automatische Zeiten
-- =============================================================================
-- Die Studioleitung trägt die Schicht beim Annehmen selbst ein (eigene Zeiten); der Wunsch (früh/mittel/spät)
-- steht dabei nur als Hinweis. Diese Funktion legt deshalb keine Schicht mehr an, sondern markiert den Wunsch
-- nur noch als angenommen bzw. abgelehnt. (Mehrfach ausführbar.)
-- =============================================================================

create or replace function public.shift_wish_decide(p_id uuid, p_ok boolean) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_wish  public.shift_wishes;
  v_shift uuid;
begin
  select * into v_wish from public.shift_wishes where id = p_id for update;
  if not found or v_wish.status <> 'open' then
    raise exception 'Der Wunsch ist nicht mehr offen.';
  end if;
  if not private.manages_location(v_wish.location_id) then
    raise exception 'Nur die Studioleitung dieses Studios kann Wünsche freigeben.' using errcode = '42501';
  end if;
  if p_ok then
    -- die gerade von der Leitung eingetragene Schicht der Person an diesem Tag verknüpfen (falls vorhanden)
    select s.id into v_shift from public.shifts s
    where s.user_id = v_wish.user_id and s.shift_type = 'work' and s.shift_date = v_wish.day
    order by s.created_at desc limit 1;
  end if;
  update public.shift_wishes
     set status = case when p_ok then 'approved' else 'rejected' end,
         shift_id = v_shift, decided_by = private.current_user_id(), decided_at = now()
   where id = p_id;
  return v_shift;
end $$;

revoke execute on function public.shift_wish_decide(uuid, boolean) from public, anon;
grant execute on function public.shift_wish_decide(uuid, boolean) to authenticated;

-- >>> 20261110090000_qr_login.sql

-- =============================================================================
-- Clock-In · Anmeldung per QR-Code (Studioleitung an externen Geräten, z. B. privater PC)
-- =============================================================================
-- Regel: Studioleitungen melden sich in der Verwaltung (#/admin) nur per QR-Code an – mit ihrem registrierten
-- Stempel-Handy. (Studio-PC: eigene Freigabe pc_plan_*; Admins: Passwort + 2FA wie bisher.)
--   1. Browser (noch nicht angemeldet) holt Code + Geheimnis: qr_login_challenge()
--   2. Studioleitung scannt am Handy → qr_login_unlock(code, Handy-Schlüssel)
--   3. Browser fragt qr_login_status(code, geheimnis) und löst über die Edge Function „qr-login“ ein
--      (qr_login_claim nur mit Service-Role; nur mit dem Geheimnis des Browsers, einmalig, höchstens 2 Min.)
-- (Mehrfach ausführbar.)
-- =============================================================================

create table if not exists public.qr_logins (
  token        text primary key,
  secret_hash  text not null,
  created_at   timestamptz not null default now(),
  unlocked_by  uuid references public.users (id) on delete cascade,
  unlocked_at  timestamptz,
  claimed_at   timestamptz
);
alter table public.qr_logins enable row level security;
revoke all on public.qr_logins from anon, authenticated;  -- nur über die Funktionen

-- Browser: neuen Code holen (auch ohne Anmeldung)
create or replace function public.qr_login_challenge() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_token  text := encode(extensions.gen_random_bytes(16), 'hex');
  v_secret text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  delete from public.qr_logins where created_at < now() - interval '15 minutes';
  if (select count(*) from public.qr_logins) > 500 then
    raise exception 'Gerade zu viele Anmeldeversuche – bitte kurz warten.';
  end if;
  insert into public.qr_logins (token, secret_hash) values (v_token, encode(extensions.digest(v_secret, 'sha256'), 'hex'));
  return jsonb_build_object('token', v_token, 'secret', v_secret);
end $$;

-- Browser: wurde der Code am Handy bestätigt? (nur mit dem Geheimnis dieses Browsers)
create or replace function public.qr_login_status(p_token text, p_secret text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('unlocked', q.unlocked_by is not null and q.claimed_at is null,
                            'name', u.first_name || ' ' || u.last_name)
  from public.qr_logins q
  left join public.users u on u.id = q.unlocked_by
  where q.token = p_token and q.secret_hash = encode(extensions.digest(coalesce(p_secret, ''), 'sha256'), 'hex')
$$;

-- Handy der Studioleitung: Code bestätigen (aktive Studioleitung, eigenes registriertes Stempel-Handy, Code ≤ 2 Min.)
create or replace function public.qr_login_unlock(p_token text, p_phone_key text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_user public.users;
  v_tok  public.qr_logins;
begin
  select * into v_user from public.users where id = private.current_user_id() and is_active;
  if not found or v_user.role <> 'manager' then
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
end $$;

-- Edge Function „qr-login“ (Service-Role): Freigabe einlösen → Auth-Konto der Studioleitung
create or replace function public.qr_login_claim(p_token text, p_secret text) returns uuid
language plpgsql security definer set search_path = '' as $$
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
  where u.id = v_tok.unlocked_by and u.is_active and u.role = 'manager';
  if v_auth is null then
    raise exception 'Studioleitung nicht mehr aktiv.' using errcode = '42501';
  end if;
  return v_auth;
end $$;

revoke execute on function public.qr_login_challenge(), public.qr_login_status(text, text),
  public.qr_login_unlock(text, text), public.qr_login_claim(text, text) from public, anon, authenticated;
grant execute on function public.qr_login_challenge(), public.qr_login_status(text, text) to anon, authenticated;
grant execute on function public.qr_login_unlock(text, text) to authenticated;
grant execute on function public.qr_login_claim(text, text) to service_role;

-- >>> 20261111090000_wissen.sql

-- =============================================================================
-- Clock-In · Reiter „Wissen“: Lernfortschritt (Inhalte liegen statisch im Repo, app/src/content/wissen)
-- =============================================================================
-- user_id = Supabase-Auth-Konto (auth.uid()); jede Person schreibt nur ihre eigenen Zeilen.
-- Lesen dürfen zusätzlich Admins und die Studioleitung des Heimatstudios (für die spätere Auswertung:
-- Fortschritt je Lektion, häufigste Fehler). (Mehrfach ausführbar.)
-- =============================================================================

create table if not exists public.wissen_profile (
  user_id          uuid primary key references auth.users (id) on delete cascade,
  xp_total         integer not null default 0,
  daily_goal_xp    integer not null default 30,
  streak_days      integer not null default 0,
  longest_streak   integer not null default 0,
  last_active_date date,
  updated_at       timestamptz not null default now()
);

create table if not exists public.wissen_item_progress (
  user_id        uuid not null references auth.users (id) on delete cascade,
  item_id        text not null,                       -- Question.id oder Flashcard.id
  item_type      text not null check (item_type in ('question', 'card')),
  box            smallint not null default 1 check (box between 1 and 6),
  due_at         timestamptz not null default now(),
  times_correct  integer not null default 0,
  times_wrong    integer not null default 0,
  last_seen_at   timestamptz,
  primary key (user_id, item_id)
);
create index if not exists wissen_item_progress_due_idx on public.wissen_item_progress (user_id, due_at);

create table if not exists public.wissen_attempts (
  id          bigint generated always as identity primary key,
  user_id     uuid not null references auth.users (id) on delete cascade,
  item_id     text not null,
  item_type   text not null check (item_type in ('question', 'card')),
  correct     boolean not null,
  answer      text[],                                  -- gewählte Options-IDs (bei Karten null)
  mode        text not null check (mode in ('lesson', 'review', 'blitzi', 'blitzrunde')),
  xp_earned   integer not null default 0 check (xp_earned between 0 and 50),
  created_at  timestamptz not null default now()
);
create index if not exists wissen_attempts_user_idx on public.wissen_attempts (user_id, created_at desc);
create index if not exists wissen_attempts_item_idx on public.wissen_attempts (item_id, correct);

-- XP pro Tag (Tagesziel, Wochen-XP, Serie)
create or replace view public.wissen_daily_xp
with (security_invoker = true) as
select user_id, (created_at at time zone 'Europe/Berlin')::date as day, sum(xp_earned)::int as xp, count(*)::int as answers
from public.wissen_attempts group by 1, 2;

alter table public.wissen_profile       enable row level security;
alter table public.wissen_item_progress enable row level security;
alter table public.wissen_attempts      enable row level security;

-- Leitung: Admin oder Studioleitung des Heimatstudios der Person
create or replace function private.wissen_can_read(p_auth uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select p_auth = (select auth.uid())
      or exists (select 1 from public.users u where u.auth_user_id = p_auth and private.manages_user(u.id))
$$;
revoke execute on function private.wissen_can_read(uuid) from public;
grant execute on function private.wissen_can_read(uuid) to authenticated;

drop policy if exists "own profile" on public.wissen_profile;
drop policy if exists wissen_profile_select on public.wissen_profile;
drop policy if exists wissen_profile_write on public.wissen_profile;
create policy wissen_profile_select on public.wissen_profile for select to authenticated using ((select private.wissen_can_read(user_id)));
create policy wissen_profile_write on public.wissen_profile for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "own progress" on public.wissen_item_progress;
drop policy if exists wissen_progress_select on public.wissen_item_progress;
drop policy if exists wissen_progress_write on public.wissen_item_progress;
create policy wissen_progress_select on public.wissen_item_progress for select to authenticated using ((select private.wissen_can_read(user_id)));
create policy wissen_progress_write on public.wissen_item_progress for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

drop policy if exists "own attempts read" on public.wissen_attempts;
drop policy if exists "own attempts insert" on public.wissen_attempts;
drop policy if exists wissen_attempts_select on public.wissen_attempts;
drop policy if exists wissen_attempts_insert on public.wissen_attempts;
create policy wissen_attempts_select on public.wissen_attempts for select to authenticated using ((select private.wissen_can_read(user_id)));
create policy wissen_attempts_insert on public.wissen_attempts for insert to authenticated with check (user_id = (select auth.uid()));

grant select, insert, update, delete on public.wissen_profile, public.wissen_item_progress to authenticated;
grant select, insert on public.wissen_attempts to authenticated;
grant select on public.wissen_daily_xp to authenticated;

-- >>> 20261111100000_notes_guest_scheduled.sql

-- =============================================================================
-- Aufgaben · Aushilfe zählt auch, wenn sie im Dienstplan für das Gaststudio eingetragen ist
-- =============================================================================
-- Bisher galt nur das Einstempeln im Gaststudio als „heute hier“. Wer laut Dienstplan heute als Aushilfe in einem
-- anderen Studio arbeitet (Schicht mit diesem Studio), erscheint jetzt schon vorher am Studio-PC des Gaststudios
-- (Reiter „Aushilfe“, bis zum Einstempeln mit „–“) und sieht nach dem Einstempeln dessen Team-Aufgaben – egal an
-- welchem Tablet gestempelt wurde. Eingestempelt hat weiterhin Vorrang vor dem Dienstplan. (Mehrfach ausführbar.)
-- Voraussetzung: 20261108100000_notes_studio_teams_prestige.sql
-- =============================================================================

-- Heute in diesem Studio: eingestempelt ODER laut Dienstplan heute dort (Arbeitsschicht)
create or replace function private.checked_in_today_at(p_user uuid, p_location uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.time_logs t
    where t.user_id = p_user and t.location_id = p_location and t.event_type = 'clock_in'
      and t.approval_status <> 'rejected'
      and t.recorded_at >= ((now() at time zone 'Europe/Berlin')::date)::timestamp at time zone 'Europe/Berlin')
  or exists (
    select 1 from public.shifts s
    where s.user_id = p_user and s.location_id = p_location and s.shift_type = 'work'
      and s.shift_date = (now() at time zone 'Europe/Berlin')::date)
$$;

-- Wo ist wer heute? Letztes Einstempeln von heute; wer noch nicht gestempelt hat, aber laut Dienstplan heute in
-- einem anderen als dem Heimatstudio arbeitet (Aushilfe), mit dem Studio dieser Schicht.
create or replace function public.note_here_today() returns table (user_id uuid, location_id uuid)
language sql stable security definer set search_path = '' as $$
  with stamped as (
    select distinct on (u.id) u.id, u.auth_user_id, t.location_id
    from public.time_logs t
    join public.users u on u.id = t.user_id and u.is_active and u.auth_user_id is not null
    where t.event_type = 'clock_in' and t.approval_status <> 'rejected' and t.location_id is not null
      and t.recorded_at >= ((now() at time zone 'Europe/Berlin')::date)::timestamp at time zone 'Europe/Berlin'
    order by u.id, t.recorded_at desc
  ),
  planned as (
    select distinct on (u.id) u.id, u.auth_user_id, s.location_id
    from public.shifts s
    join public.users u on u.id = s.user_id and u.is_active and u.auth_user_id is not null
    where s.shift_type = 'work' and s.location_id is not null
      and s.location_id is distinct from u.home_location_id
      and s.shift_date = (now() at time zone 'Europe/Berlin')::date
      and not exists (select 1 from stamped x where x.id = u.id)
    order by u.id, s.starts_at
  )
  select auth_user_id, location_id from stamped where private.is_note_user()
  union all
  select auth_user_id, location_id from planned where private.is_note_user()
$$;

revoke execute on function private.checked_in_today_at(uuid, uuid) from public, anon;
grant execute on function private.checked_in_today_at(uuid, uuid) to authenticated, service_role;
revoke execute on function public.note_here_today() from public, anon;
grant execute on function public.note_here_today() to authenticated;

-- >>> 20261115090000_swap_overlap_check.sql

-- =============================================================================
-- Clock-In · Schichttausch: Überschneidung früh und verständlich melden
-- =============================================================================
-- Bisher scheiterte die Freigabe erst beim Umschreiben der Schichten mit dem Datenbank-Text
-- „conflicting key value violates exclusion constraint shifts_no_overlap“ (die Person hatte zur selben Zeit
-- schon einen Eintrag: Schicht, Schule, Urlaub, Krank, Frei …). Jetzt wird das schon beim Antrag und noch einmal
-- bei der Freigabe geprüft – mit Name, Tag und dem Eintrag, der im Weg ist. (Mehrfach ausführbar.)
-- =============================================================================

create or replace function private.swap_conflict(p_user uuid, p_from timestamptz, p_to timestamptz, p_ignore uuid[])
returns text
language sql stable security definer set search_path = '' as $$
  select
    u.first_name || ' ' || u.last_name || ' hat am '
    || to_char(s.starts_at at time zone 'Europe/Berlin', 'DD.MM.') || ' schon einen Eintrag ('
    || case s.shift_type::text
         when 'work' then 'Schicht ' || to_char(s.starts_at at time zone 'Europe/Berlin', 'HH24:MI') || '–'
                          || to_char(s.ends_at at time zone 'Europe/Berlin', 'HH24:MI')
                          || coalesce(' · ' || l.name, '')
         when 'vocational_school' then 'Schule'
         when 'vacation' then 'Urlaub'
         when 'sick' then 'Krank'
         when 'day_off' then 'Frei'
         else s.shift_type::text
       end
    || ')'
  from public.shifts s
  join public.users u on u.id = s.user_id
  left join public.locations l on l.id = s.location_id
  where s.user_id = p_user
    and not coalesce(s.id = any (array_remove(p_ignore, null)), false)
    and tstzrange(s.starts_at, s.ends_at) && tstzrange(p_from, p_to)
  order by s.starts_at
  limit 1
$$;

create or replace function private.swap_requests_overlap_check() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_req  public.shifts;
  v_tgt  public.shifts;
  v_hit  text;
  v_what text;
begin
  -- nur beim Anlegen und beim Freigeben prüfen
  if not (tg_op = 'INSERT' or (new.status = 'approved' and old.status = 'pending')) then
    return new;
  end if;
  select * into v_req from public.shifts where id = new.requester_shift_id;
  if not found then
    return new;  -- die eigentliche Prüfung meldet das
  end if;
  if new.target_shift_id is not null then
    select * into v_tgt from public.shifts where id = new.target_shift_id;
  end if;
  v_what := case when new.target_shift_id is null then 'Übernahme' else 'Tausch' end;

  -- Wer übernimmt, bekommt die Zeit der abgegebenen Schicht (die eigene Gegenschicht wird ja abgegeben)
  v_hit := private.swap_conflict(new.target_user_id, v_req.starts_at, v_req.ends_at,
                                 array[new.requester_shift_id, new.target_shift_id]);
  if v_hit is not null then
    raise exception 'Schichttausch: % – % nicht möglich. Bitte den Eintrag zuerst ändern oder jemand anderen fragen.', v_hit, v_what
      using errcode = 'P0001';
  end if;
  -- Beim Tausch bekommt die anfragende Person die Gegenschicht
  if v_tgt.id is not null then
    v_hit := private.swap_conflict(new.requester_id, v_tgt.starts_at, v_tgt.ends_at,
                                   array[new.requester_shift_id, new.target_shift_id]);
    if v_hit is not null then
      raise exception 'Schichttausch: % – % nicht möglich. Bitte den Eintrag zuerst ändern.', v_hit, v_what
        using errcode = 'P0001';
    end if;
  end if;
  return new;
end $$;

-- läuft vor „validate“ (Trigger feuern alphabetisch)
drop trigger if exists overlap_check on public.swap_requests;
create trigger overlap_check before insert or update on public.swap_requests
  for each row execute function private.swap_requests_overlap_check();

revoke execute on function private.swap_conflict(uuid, timestamptz, timestamptz, uuid[]), private.swap_requests_overlap_check() from public;
grant execute on function private.swap_conflict(uuid, timestamptz, timestamptz, uuid[]), private.swap_requests_overlap_check() to authenticated, service_role;

-- =============================================================================
-- Aufgaben · faire Punkte: Gutschrift behält ihr erstes Datum, Team-Wertung nur mit Anwesenden
-- =============================================================================
-- 1) Wer eine erledigte Aufgabe wieder öffnet und neu abhakt, bekam die Gutschrift mit neuem Datum – so hielt eine
--    einzige Aufgabe die Serie am Leben und alte Punkte wanderten in die neue Woche. Jetzt merkt sich die Datenbank
--    das erste Erledigt-Datum je Aufgabe und Person; erneutes Abhaken bekommt wieder dieses Datum.
--    Das Datum setzt immer die Datenbank (nicht das Gerät).
-- 2) Team-Wertung: geteilt wird nur durch Personen, die in der Woche gearbeitet haben (nicht Urlaub/Krank/Schule).
--    note_week_active liefert diese Personen. (Mehrfach ausführbar.)
-- Voraussetzung: 20261102090000_notes_streak_days.sql
-- =============================================================================

create table if not exists public.note_task_first (
  page_id       uuid not null references public.note_pages (id) on delete cascade,
  user_id       uuid not null references auth.users (id) on delete cascade,
  first_done_at timestamptz not null,
  primary key (page_id, user_id)
);
alter table public.note_task_first enable row level security;  -- nur über den Trigger
revoke all on public.note_task_first from anon, authenticated;

insert into public.note_task_first (page_id, user_id, first_done_at)
select e.page_id, e.user_id, min(e.done_at) from public.note_task_events e group by 1, 2
on conflict do nothing;

create or replace function private.note_task_events_first() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_first timestamptz;
begin
  select f.first_done_at into v_first from public.note_task_first f
  where f.page_id = new.page_id and f.user_id = new.user_id;
  if found then
    new.done_at := v_first;
  else
    if (select auth.uid()) is not null then
      new.done_at := now();
    end if;
    insert into public.note_task_first (page_id, user_id, first_done_at)
    values (new.page_id, new.user_id, new.done_at)
    on conflict do nothing;
  end if;
  return new;
end $$;

drop trigger if exists first_done on public.note_task_events;
create trigger first_done before insert on public.note_task_events
  for each row execute function private.note_task_events_first();

-- Wer hat im Zeitraum gearbeitet? (eingestempelt, ohne Schule/Urlaub/Krank/Frei) – für den Teiler der Team-Wertung
create or replace function public.note_week_active(p_from date, p_to date) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select u.auth_user_id
  from public.users u
  where u.is_active and u.auth_user_id is not null
    and ((select auth.uid()) is null or private.is_note_user())
    and exists (select 1 from private.note_counting_days(u.id, p_from) as d where d < p_to)
$$;

revoke execute on function private.note_task_events_first() from public, anon, authenticated;
revoke execute on function public.note_week_active(date, date) from public, anon;
grant execute on function public.note_week_active(date, date) to authenticated, service_role;

-- =============================================================================
-- Clock-In · Wer gibt frei? Name einstellbar statt fest im Text
-- =============================================================================
-- Die App zeigte überall fest „Tobias oder Dominik“. Der Text steht jetzt in rule_settings.approver_names
-- (Supabase → Table Editor → rule_settings) und kann dort geändert werden. (Mehrfach ausführbar.)
-- =============================================================================
alter table public.rule_settings add column if not exists approver_names text not null default 'Tobias oder Dominik';

-- =============================================================================
-- Clock-In · Tausch mit Zustimmung, „wenig los“ = Minusstunden, sichereres Stempeln
-- =============================================================================
-- 1) Schichttausch: Die angefragte Person muss selbst zustimmen (swap_respond), erst dann geht der Antrag an die
--    Leitung (Telegram) und kann freigegeben werden. Offene alte Anträge gelten als zugestimmt.
-- 2) Früher gehen „wenig los“: keine Freigabe mehr – zählt immer als Minusstunden, die Admins bekommen nur eine Info.
--    „Krank“ bleibt mit Freigabe.
-- 3) Stempeln: zwei gleichzeitige Anfragen derselben Person laufen nacheinander (keine Doppelbuchung).
-- 4) Einstempeln ohne Schicht (anderes Handy, noch nicht freigegeben): Beim Freigeben wird die Aushilfsschicht
--    nachgetragen; „Ausstempeln vergessen“ greift auch ohne Schicht.
-- 5) Stündliche Aufgaben (Auto-Ausstempeln, 18-Uhr-Abfrage, Berichte): fällt ein Lauf aus, wird er bis 6 Std.
--    später nachgeholt – jede Aufgabe höchstens einmal pro Tag. (Mehrfach ausführbar.)
-- =============================================================================

-- ---------------- 1) Schichttausch ----------------
-- Spalte anlegen; beim ersten Mal gelten schon offene Anträge als zugestimmt (sonst könnten sie nie freigegeben werden)
do $$ begin
  if not exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'swap_requests' and column_name = 'target_accepted_at') then
    alter table public.swap_requests add column target_accepted_at timestamptz;
    update public.swap_requests set target_accepted_at = created_at where status = 'pending';
  end if;
end $$;

create or replace function private.swap_requests_validate() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_me     uuid := private.current_user_id();
  v_system boolean := auth.uid() is null;  -- Service-Role (Telegram-Button eines Admins)
  v_full   boolean;                         -- Admin/System: gibt für beide Studios frei
  v_own    boolean;
  v_other  boolean;
  v_req    public.shifts;
  v_tgt    public.shifts;
begin
  -- interne Folge-Updates (Auto-Storno aus swap_requests_apply) nicht erneut prüfen
  if pg_trigger_depth() > 1 then
    return new;
  end if;

  select * into v_req from public.shifts where id = new.requester_shift_id;
  if new.target_shift_id is not null then
    select * into v_tgt from public.shifts where id = new.target_shift_id;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'pending';
    new.decided_by := null; new.decided_at := null; new.decision_note := null;
    new.approved_own_by := null; new.approved_other_by := null;
    new.target_accepted_at := null;  -- die Zielperson stimmt erst selbst zu (swap_respond)
    -- anderes Studio = Studio der Gegenschicht bzw. Heimatstudio der übernehmenden Person
    new.other_location_id := coalesce(
      v_tgt.location_id,
      (select home_location_id from public.users where id = new.target_user_id));
    new.is_cross_studio := new.other_location_id is not null
                           and new.other_location_id is distinct from v_req.location_id;
    if not new.is_cross_studio then
      new.other_location_id := null;
    end if;

    if v_req.user_id is distinct from new.requester_id then
      raise exception 'Schichttausch: Die angegebene Schicht gehört nicht dem Antragsteller.';
    end if;
    if v_req.shift_type <> 'work' or v_req.starts_at <= now() then
      raise exception 'Schichttausch: Nur zukünftige Arbeitsschichten können getauscht werden.';
    end if;
    if not exists (select 1 from public.users where id = new.target_user_id and is_active) then
      raise exception 'Schichttausch: Ziel-Mitarbeiter ist nicht aktiv.';
    end if;
    if new.target_shift_id is not null and (
         v_tgt.user_id is distinct from new.target_user_id
         or v_tgt.shift_type <> 'work' or v_tgt.starts_at <= now()) then
      raise exception 'Schichttausch: Ungültige Gegenschicht.';
    end if;
    return new;
  end if;

  -- UPDATE
  if (new.requester_id, new.requester_shift_id, new.target_user_id, new.target_shift_id, new.created_at,
      new.is_cross_studio, new.other_location_id)
     is distinct from
     (old.requester_id, old.requester_shift_id, old.target_user_id, old.target_shift_id, old.created_at,
      old.is_cross_studio, old.other_location_id) then
    raise exception 'Schichttausch: Antragsdaten sind unveränderlich.';
  end if;
  -- Zustimmung der Zielperson nur über swap_respond (nicht durch Antragsteller oder Leitung setzbar)
  if new.target_accepted_at is distinct from old.target_accepted_at
     and coalesce(current_setting('clockin.swap_respond', true), '') <> 'on' then
    raise exception 'Schichttausch: Zustimmen kann nur die angefragte Person selbst.';
  end if;
  if old.status <> 'pending' then
    raise exception 'Schichttausch: Antrag ist bereits abgeschlossen (%).', old.status;
  end if;

  case new.status
    when 'pending' then
      new.decided_by := null; new.decided_at := null;
      new.approved_own_by := old.approved_own_by; new.approved_other_by := old.approved_other_by;

    when 'cancelled' then
      if not v_system and v_me is distinct from old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Nur der Antragsteller kann stornieren.';
      end if;

    else  -- approved / rejected
      -- Ablehnung durch die Zielperson selbst (swap_respond)
      if new.status = 'rejected' and current_setting('clockin.swap_respond', true) = 'on' then
        new.decided_by := v_me; new.decided_at := now();
        return new;
      end if;
      if new.status = 'approved' and old.target_accepted_at is null then
        raise exception 'Schichttausch: % hat noch nicht zugestimmt.',
          coalesce((select first_name from public.users where id = old.target_user_id), 'Die angefragte Person');
      end if;
      v_full := v_system or private.is_admin();
      v_own := v_full or private.manages_location(v_req.location_id);
      v_other := v_full or (old.is_cross_studio and private.manages_location(old.other_location_id));
      if not (v_own or v_other) then
        raise exception 'Schichttausch: Freigabe nur durch die beteiligte Studioleitung oder Admin.';
      end if;
      if not v_system and v_me = old.requester_id and not private.is_admin() then
        raise exception 'Schichttausch: Eigene Anträge können nicht selbst freigegeben werden.';
      end if;

      -- Freigabe pro Studio vermerken; studioübergreifend erst komplett, wenn beide zugestimmt haben
      if new.status = 'approved' then
        new.approved_own_by   := coalesce(old.approved_own_by, case when v_own then coalesce(v_me, new.decided_by) end);
        new.approved_other_by := coalesce(old.approved_other_by, case when v_other then coalesce(v_me, new.decided_by) end);
        if old.is_cross_studio and (new.approved_own_by is null or new.approved_other_by is null) then
          new.status := 'pending';
          new.decided_by := null;
          new.decided_at := null;
          return new;
        end if;
      end if;

      if new.status = 'approved' and (
           v_req.user_id <> old.requester_id or v_req.starts_at <= now()
           or (new.target_shift_id is not null
               and (v_tgt.user_id <> old.target_user_id or v_tgt.starts_at <= now()))) then
        raise exception 'Schichttausch: Schichten haben sich zwischenzeitlich geändert.';
      end if;
      new.decided_by := coalesce(v_me, new.decided_by);
      new.decided_at := now();
  end case;

  return new;
end $$;

-- Zielperson: zustimmen oder ablehnen
create or replace function public.swap_respond(p_id uuid, p_accept boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_me  uuid := private.current_user_id();
  v_req public.swap_requests;
begin
  select * into v_req from public.swap_requests where id = p_id for update;
  if v_req.id is null or v_req.target_user_id is distinct from v_me then
    raise exception 'Schichttausch: Dieser Antrag ist nicht an dich gerichtet.';
  end if;
  if v_req.status <> 'pending' then
    raise exception 'Schichttausch: Antrag ist bereits abgeschlossen.';
  end if;
  if v_req.target_accepted_at is not null then
    return 'accepted';
  end if;
  perform set_config('clockin.swap_respond', 'on', true);
  if p_accept then
    update public.swap_requests set target_accepted_at = now() where id = p_id;
  else
    update public.swap_requests set status = 'rejected', decision_note = 'Von der angefragten Person abgelehnt' where id = p_id;
  end if;
  perform set_config('clockin.swap_respond', 'off', true);
  return case when p_accept then 'accepted' else 'rejected' end;
end $$;

revoke execute on function public.swap_respond(uuid, boolean) from public, anon;
grant execute on function public.swap_respond(uuid, boolean) to authenticated;

-- Telegram an die Leitung erst nach der Zustimmung
create or replace function private.notify_swap_request() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'pending' and new.target_accepted_at is not null
     and (tg_op = 'INSERT' or old.target_accepted_at is null) then
    perform private.call_telegram(jsonb_build_object('type', 'swap_request', 'id', new.id));
  end if;
  return null;
end $$;

drop trigger if exists notify_telegram on public.swap_requests;
create trigger notify_telegram after insert or update of target_accepted_at on public.swap_requests
  for each row execute function private.notify_swap_request();

-- Zähler in der Verwaltung: nur Tauschanträge, denen die angefragte Person zugestimmt hat
create or replace function public.admin_open_counts() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'approvals', (select count(*) from public.time_logs where approval_status = 'pending'),
    'overtime',  (select count(*) from public.time_logs where overtime_status = 'pending'),
    'early',     (select count(*) from public.time_logs where early_status = 'pending'),
    'swaps',     (select count(*) from public.swap_requests where status = 'pending' and target_accepted_at is not null))
$$;
revoke execute on function public.admin_open_counts() from public, anon;
grant execute on function public.admin_open_counts() to authenticated;

-- ---------------- 2) Früher gehen ----------------
create or replace function private.time_logs_assign_shift() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_shift    public.shifts;
  v_clock_in public.time_logs;
begin
  select * into v_settings from public.rule_settings;

  if new.event_type = 'clock_in' then
    -- passende Arbeitsschicht: Beginn bis 3 Std. später als jetzt, noch nicht vorbei
    select * into v_shift from public.shifts
    where user_id = new.user_id and shift_type = 'work'
      and new.recorded_at >= starts_at - interval '3 hours' and new.recorded_at < ends_at
    order by (location_id is not distinct from new.location_id) desc,
             abs(extract(epoch from starts_at - new.recorded_at))
    limit 1;

    -- keine Schicht → Aushilfsschicht im Dienstplan eintragen (nur für gültige Buchungen)
    if v_shift.id is null and new.approval_status = 'approved' then
      begin
        insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
        values (new.user_id, new.location_id, 'work', new.recorded_at,
                new.recorded_at + make_interval(mins => v_settings.help_shift_minutes),
                'Aushilfsschicht (automatisch eingetragen)')
        returning * into v_shift;
      exception when exclusion_violation then
        v_shift := null;  -- überschneidet sich mit anderer Schicht → ohne Schicht buchen
      end;
    end if;
    new.shift_id := coalesce(new.shift_id, v_shift.id);
    new.early_status := null;
    new.early_reason := null;
    return new;
  end if;

  -- Pause/Gehen gehören zur Schicht des letzten Einstempelns
  if new.shift_id is null then
    select * into v_clock_in from public.time_logs
    where user_id = new.user_id and event_type = 'clock_in' and approval_status <> 'rejected'
      and recorded_at <= new.recorded_at and recorded_at > new.recorded_at - interval '16 hours'
    order by recorded_at desc
    limit 1;
    new.shift_id := v_clock_in.shift_id;
  end if;

  -- Gehen deutlich vor Schichtende (Handy/Tablet) → Freigabe: krank, wenig los oder Minusstunden
  new.early_status := null;
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source in ('kiosk', 'offline_sync') then
    select * into v_shift from public.shifts where id = new.shift_id;
    if v_shift.shift_type = 'work'
       and new.recorded_at < v_shift.ends_at - make_interval(mins => v_settings.early_leave_minutes) then
      -- „wenig los“: keine Freigabe, zählt immer als Minusstunden (nur Info an die Admins)
      new.early_status := case when new.early_reason = 'slow' then 'rejected' else 'pending' end;
    end if;
  end if;
  if new.early_status is null then
    new.early_reason := null;
  end if;

  -- Gehen deutlich nach Schichtende → Überstunden brauchen Freigabe
  if new.event_type = 'clock_out' and new.shift_id is not null and new.source <> 'auto_checkout' then
    select * into v_shift from public.shifts where id = new.shift_id;
    if new.recorded_at > v_shift.ends_at + make_interval(mins => v_settings.overtime_threshold_minutes) then
      new.overtime_status := case when new.source = 'manual' and private.is_admin() then 'approved' else 'pending' end;
    else
      new.overtime_status := null;
    end if;
  end if;
  return new;
end $$;

-- offene „wenig los“-Entscheidungen: gelten als Minusstunden
update public.time_logs set early_status = 'rejected' where early_status = 'pending' and early_reason = 'slow';

-- ---------------- 3) Stempeln ----------------
create or replace function public.stamp(p_token text, p_event public.time_event_type, p_phone_key text,
                                        p_early_reason text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_ctx   record;
  v_state record;
  v_seit  text;
  v_log   public.time_logs;
begin
  select * into v_ctx from private.stamp_context(p_token, p_phone_key);
  perform pg_advisory_xact_lock(hashtextextended(v_ctx.o_user::text, 42));  -- je Person nacheinander
  select * into v_state from private.stamp_state(v_ctx.o_user);
  v_seit := coalesce(' (seit ' || to_char(v_state.o_since at time zone 'Europe/Berlin', 'HH24:MI') || ')', '');

  if p_event = 'clock_in' and v_state.o_state = 'in' then
    raise exception 'Du bist bereits eingestempelt%.', v_seit;
  elsif p_event = 'clock_in' and v_state.o_state = 'break' then
    raise exception 'Du bist gerade in der Pause%. Bitte „Pause Ende“ wählen.', v_seit;
  elsif p_event = 'break_start' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt. Bitte zuerst „Kommen“ wählen.';
  elsif p_event = 'break_start' and v_state.o_state = 'break' then
    raise exception 'Du bist bereits in der Pause%.', v_seit;
  elsif p_event = 'break_end' and v_state.o_state <> 'break' then
    raise exception 'Du bist gerade nicht in der Pause.';
  elsif p_event = 'clock_out' and v_state.o_state = 'out' then
    raise exception 'Du bist nicht eingestempelt.';
  end if;

  insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, kiosk_device_id,
                                device_unverified, device_key_hash, early_reason)
  values (v_ctx.o_user, v_ctx.o_location, p_event, now(), 'kiosk', v_ctx.o_device,
          v_ctx.o_unverified, case when v_ctx.o_unverified then v_ctx.o_key_hash end,
          case when p_event = 'clock_out' and p_early_reason in ('slow', 'sick') then p_early_reason end)
  returning * into v_log;

  return jsonb_build_object(
    'id', v_log.id, 'event_type', v_log.event_type, 'recorded_at', v_log.recorded_at,
    'pending', v_log.approval_status = 'pending',
    'early', v_log.early_status = 'pending',
    'location', (select name from public.locations where id = v_ctx.o_location));
end $$;

-- ---------------- 4) Ohne Schicht eingestempelt ----------------
-- Freigabe eines „Kommen“ ohne Schicht: passende Schicht suchen, sonst Aushilfsschicht nachtragen
create or replace function private.time_logs_shift_on_approval() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_shift public.shifts;
begin
  if not (new.event_type = 'clock_in' and new.shift_id is null
          and old.approval_status = 'pending' and new.approval_status = 'approved') then
    return new;
  end if;
  select * into v_shift from public.shifts
  where user_id = new.user_id and shift_type = 'work'
    and new.recorded_at >= starts_at - interval '3 hours' and new.recorded_at < ends_at
  order by (location_id is not distinct from new.location_id) desc, abs(extract(epoch from starts_at - new.recorded_at))
  limit 1;
  if v_shift.id is null then
    begin
      insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
      values (new.user_id, new.location_id, 'work', new.recorded_at,
              new.recorded_at + make_interval(mins => (select help_shift_minutes from public.rule_settings)),
              'Aushilfsschicht (automatisch eingetragen)')
      returning * into v_shift;
    exception when exclusion_violation then
      return new;  -- überschneidet sich mit einem anderen Eintrag → ohne Schicht lassen
    end;
  end if;
  new.shift_id := v_shift.id;
  -- Pause/Gehen derselben Anwesenheit hängen an derselben Schicht
  update public.time_logs t set shift_id = v_shift.id
  where t.user_id = new.user_id and t.shift_id is null and t.event_type <> 'clock_in'
    and t.recorded_at > new.recorded_at and t.recorded_at < new.recorded_at + interval '16 hours'
    and not exists (select 1 from public.time_logs c
                    where c.user_id = new.user_id and c.event_type = 'clock_in' and c.id <> new.id
                      and c.recorded_at > new.recorded_at and c.recorded_at <= t.recorded_at);
  return new;
end $$;

drop trigger if exists shift_on_approval on public.time_logs;
create trigger shift_on_approval before update of approval_status on public.time_logs
  for each row execute function private.time_logs_shift_on_approval();

create or replace function private.auto_checkout() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_open  record;
  v_count integer := 0;
  v_help  integer := (select help_shift_minutes from public.rule_settings);
  v_end   timestamptz;
begin
  -- letzte nicht abgelehnte Buchung je Person (offene Freigaben zählen mit → keine Doppel-Einträge)
  for v_open in
    select distinct on (t.user_id) t.user_id, t.event_type, t.recorded_at, t.location_id, t.shift_id, s.ends_at
    from public.time_logs t
    left join public.shifts s on s.id = t.shift_id
    where t.approval_status <> 'rejected' and t.recorded_at > now() - interval '20 hours'
    order by t.user_id, t.recorded_at desc
  loop
    continue when v_open.event_type = 'clock_out';
    -- ohne Schicht (z. B. anderes Handy, keine geplante Schicht): Ende = Kommen + Länge einer Aushilfsschicht
    v_end := coalesce(v_open.ends_at, (
      select max(c.recorded_at) from public.time_logs c
      where c.user_id = v_open.user_id and c.event_type = 'clock_in' and c.approval_status <> 'rejected'
        and c.recorded_at <= v_open.recorded_at and c.recorded_at > now() - interval '20 hours'
    ) + make_interval(mins => v_help));
    continue when v_end is null or v_end > now();
    insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, shift_id, note, approval_status)
    values (v_open.user_id, v_open.location_id, 'clock_out', greatest(v_end, v_open.recorded_at),
            'auto_checkout', v_open.shift_id, 'Ausstempeln vergessen – automatisch zur geplanten Endzeit eingetragen',
            'pending');
    v_count := v_count + 1;
  end loop;
  return v_count;
end $$;

-- ---------------- 5) Stündliche Aufgaben nachholen ----------------
create table if not exists public.job_runs (
  job text not null,
  day date not null,
  ran_at timestamptz not null default now(),
  primary key (job, day)
);
alter table public.job_runs enable row level security;  -- nur intern
revoke all on public.job_runs from anon, authenticated;

-- Fällig? Gibt den Tag zurück, für den die Aufgabe jetzt (einmalig) laufen soll – sonst null.
-- Fenster: ab der eingestellten Stunde bis 6 Std. danach (auch über Mitternacht).
create or replace function private.job_due(p_job text, p_hour integer, p_local timestamp) returns date
language plpgsql security definer set search_path = '' as $$
declare
  v_day date := (p_local - make_interval(hours => p_hour))::date;
begin
  if p_local - (v_day::timestamp + make_interval(hours => p_hour)) >= interval '6 hours' then
    return null;
  end if;
  insert into public.job_runs (job, day) values (p_job, v_day) on conflict do nothing;
  if not found then
    return null;
  end if;
  return v_day;
end $$;

create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_day      date;
begin
  select * into v_settings from public.rule_settings;
  delete from public.job_runs where day < v_local::date - 60;

  if private.job_due('auto_checkout', v_settings.auto_checkout_hour, v_local) is not null then
    perform private.auto_checkout();
  end if;
  v_day := private.job_due('absence_check', v_settings.absence_check_hour, v_local);
  if v_day is not null and extract(isodow from v_day) <> 7 then  -- Sonntag nie
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_day));
  end if;
  v_day := private.job_due('weekly_report', v_settings.weekly_report_hour, v_local);
  if v_day is not null and extract(isodow from v_day) = v_settings.weekly_report_dow then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_day)::date, 'to', v_day));
  end if;
  -- Erste Woche im Monat (erster Montag, 9 Uhr): Erinnerung an Tobias, die Schultermine (IST) zu aktualisieren
  v_day := private.job_due('school_reminder', 9, v_local);
  if v_day is not null and extract(isodow from v_day) = 1 and extract(day from v_day) <= 7 then
    perform private.call_telegram(jsonb_build_object(
      'type', 'school_reminder',
      'user_id', (select u.id from public.users u
                  where u.role = 'admin' and u.is_active and u.first_name ilike 'Tobi%'
                  order by u.first_name limit 1)));
  end if;
  v_day := private.job_due('monthly_report', v_settings.monthly_report_hour, v_local);
  if v_day is not null and extract(day from v_day) = 1 and coalesce(v_settings.monthly_report_email, '') <> '' then
    perform private.call_telegram(jsonb_build_object('type', 'monthly_report', 'month', date_trunc('month', v_day)::date));
  end if;
end $$;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- =============================================================================
-- Clock-In · Mitteilungen im Portal (Glocke)
-- =============================================================================
-- Mitarbeiter sehen im Portal, was sie betrifft: Tauschanfrage / Zustimmung / Entscheidung, Änderungen an eigenen
-- kommenden Schichten (je Tag höchstens eine ungelesene Mitteilung), Entscheidung zu Nachträgen und Überstunden.
-- Bewusst NICHT: „Früher gehen entschieden“. Wer selbst handelt, bekommt keine Mitteilung. (Mehrfach ausführbar.)
-- =============================================================================

create table if not exists public.notifications (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.users (id) on delete cascade,
  kind       text not null,
  ref        text,                       -- Bündelung (z. B. Tag bei Dienstplan-Änderungen)
  title      text not null,
  body       text,
  created_at timestamptz not null default now(),
  read_at    timestamptz
);
create index if not exists notifications_user_idx on public.notifications (user_id, created_at desc);

alter table public.notifications enable row level security;
drop policy if exists notifications_select on public.notifications;
drop policy if exists notifications_update on public.notifications;
create policy notifications_select on public.notifications for select to authenticated
  using (user_id = (select private.current_user_id()));
create policy notifications_update on public.notifications for update to authenticated
  using (user_id = (select private.current_user_id())) with check (user_id = (select private.current_user_id()));
revoke all on public.notifications from anon, authenticated;
grant select on public.notifications to authenticated;
grant update (read_at) on public.notifications to authenticated;

-- „Mo., 16.11. 09:00–15:00“
create or replace function private.fmt_shift(p_from timestamptz, p_to timestamptz) returns text
language sql stable set search_path = '' as $$
  select (array['Mo.', 'Di.', 'Mi.', 'Do.', 'Fr.', 'Sa.', 'So.'])[extract(isodow from p_from at time zone 'Europe/Berlin')::int]
         || ', ' || to_char(p_from at time zone 'Europe/Berlin', 'DD.MM. HH24:MI')
         || '–' || to_char(p_to at time zone 'Europe/Berlin', 'HH24:MI')
$$;

-- Mitteilung anlegen (nicht an sich selbst; mit p_ref höchstens eine ungelesene je Art und Bezug)
create or replace function private.notify_user(p_user uuid, p_kind text, p_title text, p_body text default null, p_ref text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_user is null or p_user is not distinct from private.current_user_id() then
    return;
  end if;
  if p_ref is not null and exists (
       select 1 from public.notifications n
       where n.user_id = p_user and n.kind = p_kind and n.ref = p_ref and n.read_at is null) then
    return;
  end if;
  insert into public.notifications (user_id, kind, ref, title, body) values (p_user, p_kind, p_ref, p_title, p_body);
  delete from public.notifications where user_id = p_user and created_at < now() - interval '90 days';
exception when others then
  raise warning 'Mitteilung fehlgeschlagen: %', sqlerrm;  -- darf nie eine Buchung verhindern
end $$;

-- ---------------- Schichttausch ----------------
create or replace function private.swap_requests_inform() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_req  text := (select first_name from public.users where id = new.requester_id);
  v_tgt  text := (select first_name from public.users where id = new.target_user_id);
  v_what text := (select private.fmt_shift(s.starts_at, s.ends_at) from public.shifts s where s.id = new.requester_shift_id);
begin
  if tg_op = 'INSERT' then
    perform private.notify_user(new.target_user_id, 'swap', 'Tauschanfrage von ' || v_req,
      'Schicht ' || coalesce(v_what, '?') || ' – bitte unter Dienstplan → Schichttausch zustimmen oder ablehnen.');
  elsif old.target_accepted_at is null and new.target_accepted_at is not null and new.status = 'pending' then
    perform private.notify_user(new.requester_id, 'swap', v_tgt || ' hat dem Tausch zugestimmt',
      'Schicht ' || coalesce(v_what, '?') || ' – jetzt entscheidet die Studioleitung.');
  elsif old.status = 'pending' and new.status = 'approved' then
    perform private.notify_user(new.requester_id, 'swap', 'Tausch freigegeben', 'Schicht ' || coalesce(v_what, '?') || ' übernimmt ' || v_tgt || '.');
    perform private.notify_user(new.target_user_id, 'swap', 'Tausch freigegeben', 'Du übernimmst die Schicht ' || coalesce(v_what, '?') || ' von ' || v_req || '.');
  elsif old.status = 'pending' and new.status = 'rejected' then
    perform private.notify_user(new.requester_id, 'swap', 'Tausch abgelehnt',
      'Schicht ' || coalesce(v_what, '?') || coalesce(' – ' || nullif(new.decision_note, 'per Telegram'), ''));
    if old.target_accepted_at is not null then
      perform private.notify_user(new.target_user_id, 'swap', 'Tausch abgelehnt', 'Schicht ' || coalesce(v_what, '?') || ' von ' || v_req || '.');
    end if;
  end if;
  return null;
end $$;

drop trigger if exists inform on public.swap_requests;
create trigger inform after insert or update on public.swap_requests
  for each row execute function private.swap_requests_inform();

-- ---------------- Dienstplan: eigene kommende Schichten ----------------
create or replace function private.shifts_inform() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  r    public.shifts;
  v_op text;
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
      perform private.notify_user(old.user_id, 'plan', 'Dienstplan geändert',
        private.fmt_shift(old.starts_at, old.ends_at) || ' – nicht mehr bei dir eingetragen.', old.shift_date::text);
    end if;
  end if;
  if r.import_source is not null or r.starts_at <= now() or r.starts_at > now() + interval '60 days' then
    return null;
  end if;
  perform private.notify_user(r.user_id, 'plan', 'Dienstplan geändert',
    case r.shift_type::text when 'work' then 'Schicht' when 'vocational_school' then 'Schule' when 'vacation' then 'Urlaub'
                            when 'sick' then 'Krank' else 'Frei' end
    || ' ' || private.fmt_shift(r.starts_at, r.ends_at) || ' – ' || v_op || '. Bitte Dienstplan ansehen.',
    r.shift_date::text);
  return null;
end $$;

drop trigger if exists inform on public.shifts;
create trigger inform after insert or update or delete on public.shifts
  for each row execute function private.shifts_inform();

-- ---------------- Nachträge und Überstunden ----------------
create or replace function private.time_logs_inform() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_when text := to_char(new.recorded_at at time zone 'Europe/Berlin', 'DD.MM. HH24:MI');
begin
  if old.approval_status = 'pending' and new.approval_status in ('approved', 'rejected')
     and new.review_note is distinct from 'Handy freigegeben' then
    perform private.notify_user(new.user_id, 'booking',
      case when new.approval_status = 'approved' then 'Buchung freigegeben' else 'Buchung abgelehnt' end,
      'Buchung vom ' || v_when || coalesce(' – ' || new.review_note, ''));
  end if;
  if old.overtime_status = 'pending' and new.overtime_status in ('approved', 'rejected') then
    perform private.notify_user(new.user_id, 'overtime',
      case when new.overtime_status = 'approved' then 'Überstunden freigegeben' else 'Überstunden abgelehnt' end,
      'Gehen am ' || v_when || coalesce(' – ' || new.review_note, ''));
  end if;
  return null;
end $$;

drop trigger if exists inform on public.time_logs;
create trigger inform after update on public.time_logs
  for each row execute function private.time_logs_inform();

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- =============================================================================
-- Clock-In · Urlaubsantrag in der App
-- =============================================================================
-- Ablauf: Mitarbeiter beantragt → Studioleitung des Heimatstudios stimmt zu → Freigeber (Dominik) gibt frei,
-- die anderen Admins werden nur informiert → Urlaub steht im Dienstplan, der Resturlaub sinkt.
-- Anträge von Studioleitungen (oder ohne Studioleitung) gehen direkt an den Freigeber.
-- Freigeber: rule_settings.vacation_approver_user_id; leer = aktiver Admin, dessen Vorname mit „Domi“ beginnt,
-- gibt es den nicht: jeder Admin. Geändert wird nur über die Funktionen unten. (Mehrfach ausführbar.)
-- Voraussetzung: 20261119090000_notifications.sql
-- =============================================================================

alter table public.rule_settings add column if not exists vacation_approver_user_id uuid references public.users (id) on delete set null;

create table if not exists public.vacation_requests (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid not null references public.users (id) on delete cascade,
  from_day      date not null,
  to_day        date not null,
  days          integer not null check (days > 0),
  note          text,
  status        text not null default 'pending_lead'
                check (status in ('pending_lead', 'pending_final', 'approved', 'rejected', 'cancelled')),
  lead_by       uuid references public.users (id) on delete set null,
  lead_at       timestamptz,
  final_by      uuid references public.users (id) on delete set null,
  final_at      timestamptz,
  decision_note text,
  created_at    timestamptz not null default now(),
  check (to_day >= from_day)
);
create index if not exists vacation_requests_user_idx on public.vacation_requests (user_id, from_day);

alter table public.vacation_requests enable row level security;
drop policy if exists vacation_requests_select on public.vacation_requests;
create policy vacation_requests_select on public.vacation_requests for select to authenticated
  using (user_id = (select private.current_user_id()) or private.manages_user(user_id));
revoke all on public.vacation_requests from anon, authenticated;
grant select on public.vacation_requests to authenticated;

-- Wer gibt Urlaub endgültig frei? (null = jeder Admin)
create or replace function private.vacation_approver() returns uuid
language sql stable security definer set search_path = '' as $$
  select coalesce(
    (select r.vacation_approver_user_id from public.rule_settings r
     where exists (select 1 from public.users u where u.id = r.vacation_approver_user_id and u.is_active and u.role = 'admin')),
    (select u.id from public.users u where u.role = 'admin' and u.is_active and u.first_name ilike 'Domi%' order by u.first_name limit 1))
$$;

-- Urlaubstage eines Zeitraums: Mo–Fr; ein einzelner Tag zählt immer
create or replace function private.vacation_days(p_from date, p_to date) returns setof date
language sql immutable set search_path = '' as $$
  select d::date from generate_series(p_from, p_to, interval '1 day') d
  where p_from = p_to or extract(isodow from d) < 6
$$;

-- Resturlaub eines Jahres: Anspruch − genommen − eingetragen − offene Anträge
create or replace function private.vacation_left(p_user uuid, p_year integer, p_ignore uuid default null) returns numeric
language sql stable security definer set search_path = '' as $$
  select coalesce((select a.days from public.vacation_allowances a where a.user_id = p_user and a.year = p_year),
                  (select r.default_vacation_days from public.rule_settings r), 20)
       - (select count(distinct s.shift_date) from public.shifts s
          where s.user_id = p_user and s.shift_type = 'vacation'
            and s.shift_date >= make_date(p_year, 1, 1) and s.shift_date < make_date(p_year + 1, 1, 1))
       - coalesce((select sum(q.days) from public.vacation_requests q
                   where q.user_id = p_user and q.status in ('pending_lead', 'pending_final')
                     and extract(year from q.from_day) = p_year and q.id is distinct from p_ignore), 0)
$$;

-- Antrag stellen
create or replace function public.vacation_request_create(p_from date, p_to date, p_note text default null) returns uuid
language plpgsql security definer set search_path = '' as $$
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
  v_lead := v_me.role not in ('manager', 'admin') and exists (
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
end $$;

-- Antrag zurückziehen (solange er offen ist)
create or replace function public.vacation_request_cancel(p_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  update public.vacation_requests set status = 'cancelled'
  where id = p_id and user_id = private.current_user_id() and status in ('pending_lead', 'pending_final');
  if not found then
    raise exception 'Urlaub: Dieser Antrag kann nicht mehr zurückgezogen werden.';
  end if;
end $$;

-- Entscheiden: Studioleitung (1. Schritt) bzw. Freigeber (endgültig). p_by nur für den Telegram-Bot (Service-Role).
create or replace function public.vacation_request_decide(p_id uuid, p_ok boolean, p_note text default null, p_by uuid default null)
returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_me       uuid := case when (select auth.uid()) is null then p_by else private.current_user_id() end;
  v_req      public.vacation_requests;
  v_user     public.users;
  v_approver uuid := private.vacation_approver();
  v_final    boolean;
  v_is_lead  boolean;
  v_note     text := nullif(trim(coalesce(p_note, '')), '');
  v_range    text;
  v_busy     text;
  v_count    integer;
  v_left     numeric;
begin
  select * into v_req from public.vacation_requests where id = p_id for update;
  if v_req.id is null then
    raise exception 'Urlaub: Antrag nicht gefunden.';
  end if;
  if v_req.status not in ('pending_lead', 'pending_final') then
    raise exception 'Urlaub: Antrag ist bereits abgeschlossen.';
  end if;
  if v_me is null or v_me = v_req.user_id then
    raise exception 'Urlaub: Eigene Anträge kann man nicht selbst freigeben.';
  end if;
  select * into v_user from public.users where id = v_req.user_id;
  v_range := to_char(v_req.from_day, 'DD.MM.') || '–' || to_char(v_req.to_day, 'DD.MM.YYYY');

  -- darf endgültig entscheiden: der Freigeber; ohne festgelegten Freigeber jeder Admin
  v_final := exists (select 1 from public.users a where a.id = v_me and a.is_active and a.role = 'admin'
                                                    and (v_approver is null or a.id = v_approver));
  v_is_lead := exists (select 1 from public.location_managers lm join public.users u on u.id = lm.user_id and u.is_active
                       where lm.user_id = v_me and lm.location_id = v_user.home_location_id);
  if not (v_final or (v_req.status = 'pending_lead' and v_is_lead)) then
    raise exception 'Urlaub: %', case when v_req.status = 'pending_lead'
      then 'Zuerst entscheidet die Studioleitung.'
      else 'Endgültig gibt ' || coalesce((select first_name from public.users where id = v_approver), 'ein Admin') || ' frei.' end;
  end if;

  if not p_ok then
    update public.vacation_requests
       set status = 'rejected', decision_note = v_note,
           lead_by = case when v_final then lead_by else v_me end, lead_at = case when v_final then lead_at else now() end,
           final_by = case when v_final then v_me end, final_at = case when v_final then now() end
     where id = p_id;
    perform private.notify_user(v_req.user_id, 'vacation', 'Urlaub abgelehnt', v_range || coalesce(' – ' || v_note, ''));
    perform private.call_telegram(jsonb_build_object('type', 'vacation_decided', 'id', p_id));
    return 'rejected';
  end if;

  if not v_final then  -- Studioleitung stimmt zu → weiter zum Freigeber
    update public.vacation_requests set status = 'pending_final', lead_by = v_me, lead_at = now() where id = p_id;
    perform private.notify_user(v_req.user_id, 'vacation', 'Urlaub: Studioleitung hat zugestimmt',
      v_range || ' – jetzt entscheidet ' || coalesce((select first_name from public.users where id = v_approver), 'die Geschäftsführung') || '.');
    perform private.call_telegram(jsonb_build_object('type', 'vacation_request', 'id', p_id));
    return 'pending_final';
  end if;

  -- Endgültige Freigabe: geplante Arbeitsschichten im Zeitraum müssen erst weg (nichts wird automatisch gelöscht)
  select string_agg(to_char(s.shift_date, 'DD.MM.'), ', ' order by s.shift_date) into v_busy
  from public.shifts s
  where s.user_id = v_req.user_id and s.shift_type = 'work' and s.shift_date in (select private.vacation_days(v_req.from_day, v_req.to_day));
  if v_busy is not null then
    raise exception 'Urlaub: % hat am % noch eine Schicht im Dienstplan. Bitte zuerst dort ändern.', v_user.first_name, v_busy;
  end if;
  select count(*) into v_count from private.vacation_days(v_req.from_day, v_req.to_day) d
  where not exists (select 1 from public.shifts s where s.user_id = v_req.user_id and s.shift_date = d);
  v_left := private.vacation_left(v_req.user_id, extract(year from v_req.from_day)::integer, p_id);
  if v_count > v_left then
    raise exception 'Urlaub: % Tage, aber nur noch % übrig.', v_count, trim(to_char(greatest(v_left, 0), 'FM990.0'), '.0');
  end if;

  perform set_config('clockin.silent', 'on', true);  -- eine Mitteilung statt einer je Tag
  insert into public.shifts (user_id, location_id, shift_type, starts_at, ends_at, note)
  select v_req.user_id, null, 'vacation',
         (d::timestamp + time '08:00') at time zone 'Europe/Berlin', (d::timestamp + time '14:30') at time zone 'Europe/Berlin',
         'Urlaubsantrag'
  from private.vacation_days(v_req.from_day, v_req.to_day) d
  where not exists (select 1 from public.shifts s where s.user_id = v_req.user_id and s.shift_date = d);
  perform set_config('clockin.silent', 'off', true);

  update public.vacation_requests
     set status = 'approved', days = greatest(v_count, 1), final_by = v_me, final_at = now(), decision_note = v_note
   where id = p_id;
  perform private.notify_user(v_req.user_id, 'vacation', 'Urlaub genehmigt 🎉',
    v_range || ' (' || v_count || case when v_count = 1 then ' Tag' else ' Tage' end || ') steht im Dienstplan.');
  perform private.call_telegram(jsonb_build_object('type', 'vacation_decided', 'id', p_id));
  return 'approved';
end $$;

-- Offene Anträge, die ich sehen darf – mit „darf ich jetzt entscheiden?“
create or replace function public.vacation_requests_open()
returns table (id uuid, user_id uuid, first_name text, last_name text, from_day date, to_day date, days integer,
               note text, status text, created_at timestamptz, left_after numeric, can_decide boolean, approver text)
language sql stable security definer set search_path = '' as $$
  select q.id, q.user_id, u.first_name, u.last_name, q.from_day, q.to_day, q.days, q.note, q.status, q.created_at,
         private.vacation_left(q.user_id, extract(year from q.from_day)::integer),
         q.user_id <> private.current_user_id() and (
           (private.is_admin() and (private.vacation_approver() is null or private.vacation_approver() = private.current_user_id()))
           or (q.status = 'pending_lead' and exists (
                 select 1 from public.location_managers lm
                 where lm.user_id = private.current_user_id() and lm.location_id = u.home_location_id))),
         (select a.first_name from public.users a where a.id = private.vacation_approver())
  from public.vacation_requests q
  join public.users u on u.id = q.user_id
  where q.status in ('pending_lead', 'pending_final')
    and (q.user_id = private.current_user_id() or private.manages_user(q.user_id))
  order by q.created_at
$$;

-- Zähler in der Verwaltung: + Urlaubsanträge, die ich jetzt entscheiden kann
create or replace function public.admin_open_counts() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'approvals', (select count(*) from public.time_logs where approval_status = 'pending'),
    'overtime',  (select count(*) from public.time_logs where overtime_status = 'pending'),
    'early',     (select count(*) from public.time_logs where early_status = 'pending'),
    'swaps',     (select count(*) from public.swap_requests where status = 'pending' and target_accepted_at is not null),
    'vacation',  (select count(*) from public.vacation_requests_open() v where v.can_decide))
$$;

revoke execute on function public.vacation_request_create(date, date, text), public.vacation_request_cancel(uuid),
  public.vacation_request_decide(uuid, boolean, text, uuid), public.vacation_requests_open(), public.admin_open_counts() from public, anon;
grant execute on function public.vacation_request_create(date, date, text), public.vacation_request_cancel(uuid),
  public.vacation_requests_open(), public.admin_open_counts() to authenticated;
grant execute on function public.vacation_request_decide(uuid, boolean, text, uuid) to authenticated, service_role;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- =============================================================================
-- Wissen · faire Punkte und Level
-- =============================================================================
-- Punkte (XP) vergibt jetzt die Datenbank über wissen_answer – nicht mehr die App:
--   · falsch = 0 XP
--   · richtig = XP nur, wenn die Frage/Karte neu oder wieder fällig ist UND damit eine NEUE beste Stufe erreicht
--     (best_box). Wer dieselbe Frage
--     wiederholt (auch nach absichtlich falscher Antwort), bekommt keine weiteren Punkte. Üben bleibt erlaubt.
--   · Bonus „fehlerfrei“ nur, wenn in der letzten halben Stunde mindestens 5 Antworten Punkte gebracht haben.
-- Gesamt-XP stehen in wissen_profile.xp_total (Grundlage für das Level). Ältere App-Versionen, die noch direkt
-- schreiben, funktionieren weiter, bekommen aber 0 XP. Bestehende XP bleiben erhalten. (Mehrfach ausführbar.)
-- Voraussetzung: 20261111090000_wissen.sql
-- =============================================================================

alter table public.wissen_item_progress add column if not exists best_box smallint not null default 0;
-- Start: bisher erreichte Stufe gilt als beste (einmalig, nur wo noch 0)
update public.wissen_item_progress set best_box = box where best_box = 0 and times_correct > 0;

-- Gesamt-XP aus den bisherigen Antworten übernehmen
insert into public.wissen_profile (user_id, xp_total)
select a.user_id, sum(a.xp_earned) from public.wissen_attempts a group by a.user_id
on conflict (user_id) do update set xp_total = greatest(public.wissen_profile.xp_total, excluded.xp_total);

-- Direktes Schreiben (ältere App): XP und beste Stufe kann nur wissen_answer setzen
create or replace function private.wissen_guard() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(current_setting('clockin.wissen', true), '') = 'on' or (select auth.uid()) is null then
    return new;
  end if;
  if tg_table_name = 'wissen_attempts' then
    new.xp_earned := 0;
  elsif tg_table_name = 'wissen_item_progress' then
    new.best_box := case when tg_op = 'UPDATE' then old.best_box else 0 end;
  elsif tg_table_name = 'wissen_profile' then
    new.xp_total := case when tg_op = 'UPDATE' then old.xp_total else 0 end;
  end if;
  return new;
end $$;

drop trigger if exists guard on public.wissen_attempts;
create trigger guard before insert on public.wissen_attempts for each row execute function private.wissen_guard();
drop trigger if exists guard on public.wissen_item_progress;
create trigger guard before insert or update on public.wissen_item_progress for each row execute function private.wissen_guard();
drop trigger if exists guard on public.wissen_profile;
create trigger guard before insert or update on public.wissen_profile for each row execute function private.wissen_guard();

-- Eine Antwort speichern. p_xp = Punktwert der Frage (10/15/20) bzw. Karte (5); die Datenbank entscheidet, ob er zählt.
-- p_item 'bonus:…' = Bonus „fehlerfrei“.
create or replace function public.wissen_answer(p_item text, p_type text, p_correct boolean, p_mode text,
                                                p_answer text[] default null, p_xp integer default 0)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_me   uuid := (select auth.uid());
  v_prev public.wissen_item_progress;
  v_box  smallint;
  v_best smallint;
  v_due  timestamptz;
  v_xp   integer := 0;
  v_days integer[] := array[0, 1, 3, 7, 14, 30];
  v_total integer;
begin
  if v_me is null then
    raise exception 'Bitte anmelden.';
  end if;
  if p_type not in ('question', 'card') or p_mode not in ('lesson', 'review', 'blitzi', 'blitzrunde') or coalesce(length(p_item), 0) not between 1 and 80 then
    raise exception 'Ungültige Angaben.';
  end if;
  perform set_config('clockin.wissen', 'on', true);

  if p_item like 'bonus:%' then
    -- Bonus: höchstens einer je 10 Min., nur nach mindestens 5 Antworten mit Punkten in der letzten halben Stunde
    if (select count(*) from public.wissen_attempts a
        where a.user_id = v_me and a.xp_earned > 0 and a.item_id not like 'bonus:%' and a.created_at > now() - interval '30 minutes') >= 5
       and not exists (select 1 from public.wissen_attempts a
                       where a.user_id = v_me and a.item_id like 'bonus:%' and a.xp_earned > 0 and a.created_at > now() - interval '10 minutes') then
      v_xp := least(greatest(coalesce(p_xp, 0), 0), 10);
    end if;
  else
    select * into v_prev from public.wissen_item_progress where user_id = v_me and item_id = p_item for update;
    if p_correct and v_prev.item_id is not null and v_prev.due_at > now() then
      -- noch nicht wieder fällig: reine Übung – Stufe und Fälligkeit bleiben, keine Punkte
      v_box := v_prev.box; v_best := v_prev.best_box; v_due := v_prev.due_at;
    else
      v_box  := case when p_correct then least(6, coalesce(v_prev.box, 1) + 1) else 1 end;
      v_best := greatest(coalesce(v_prev.best_box, 0), case when p_correct then v_box else 0 end);
      v_due  := now() + make_interval(days => v_days[v_box]);
    end if;
    if p_correct and v_box > coalesce(v_prev.best_box, 0) then
      v_xp := least(greatest(coalesce(p_xp, 0), 0), case when p_type = 'card' then 5 else 20 end);
    end if;
    insert into public.wissen_item_progress (user_id, item_id, item_type, box, best_box, due_at, times_correct, times_wrong, last_seen_at)
    values (v_me, p_item, p_type, v_box, v_best, v_due, (p_correct)::int, (not p_correct)::int, now())
    on conflict (user_id, item_id) do update
      set box = excluded.box, best_box = excluded.best_box, due_at = excluded.due_at, last_seen_at = now(),
          times_correct = public.wissen_item_progress.times_correct + excluded.times_correct,
          times_wrong = public.wissen_item_progress.times_wrong + excluded.times_wrong;
  end if;

  insert into public.wissen_attempts (user_id, item_id, item_type, correct, answer, mode, xp_earned)
  values (v_me, p_item, p_type, p_correct, p_answer, p_mode, v_xp);
  insert into public.wissen_profile (user_id, xp_total, last_active_date)
  values (v_me, v_xp, (now() at time zone 'Europe/Berlin')::date)
  on conflict (user_id) do update
    set xp_total = public.wissen_profile.xp_total + excluded.xp_total, last_active_date = excluded.last_active_date, updated_at = now()
  returning xp_total into v_total;
  perform set_config('clockin.wissen', 'off', true);

  return jsonb_build_object('xp', v_xp, 'xp_total', v_total, 'box', v_box, 'best_box', v_best, 'due_at', v_due);
end $$;

revoke execute on function public.wissen_answer(text, text, boolean, text, text[], integer) from public, anon;
grant execute on function public.wissen_answer(text, text, boolean, text, text[], integer) to authenticated;

revoke execute on all functions in schema private from public;
grant execute on all functions in schema private to authenticated, service_role;

-- =============================================================================
-- Wissen · „Am Ende richtig“ zählt + Reparatur der Wiederholungen
-- =============================================================================
-- Wer eine Frage in einer Lektion erst falsch und dann (beim zweiten Anlauf) richtig hat, bekam sie bisher sofort
-- wieder als „fällig“ (Stufe 1). Jetzt gilt sie als gelernt: Stufe 2, wieder fällig frühestens morgen, ohne
-- Punkte (p_retry). Bestehende Lernstände werden einmal repariert: Stand eine Frage auf Stufe 1, war aber die
-- letzte Antwort richtig, kommt sie auf Stufe 2 (fällig 1 Tag nach dieser Antwort). (Mehrfach ausführbar.)
-- Voraussetzung: 20261121090000_wissen_fair_xp.sql
-- =============================================================================

-- alte Fassung (6 Parameter) entfernen, sonst gäbe es zwei gleichnamige Funktionen
drop function if exists public.wissen_answer(text, text, boolean, text, text[], integer);

create or replace function public.wissen_answer(p_item text, p_type text, p_correct boolean, p_mode text,
                                                p_answer text[] default null, p_xp integer default 0,
                                                p_retry boolean default false)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_me   uuid := (select auth.uid());
  v_prev public.wissen_item_progress;
  v_box  smallint;
  v_best smallint;
  v_due  timestamptz;
  v_xp   integer := 0;
  v_days integer[] := array[0, 1, 3, 7, 14, 30];
  v_total integer;
begin
  if v_me is null then
    raise exception 'Bitte anmelden.';
  end if;
  if p_type not in ('question', 'card') or p_mode not in ('lesson', 'review', 'blitzi', 'blitzrunde') or coalesce(length(p_item), 0) not between 1 and 80 then
    raise exception 'Ungültige Angaben.';
  end if;
  perform set_config('clockin.wissen', 'on', true);

  if p_item like 'bonus:%' then
    -- Bonus: höchstens einer je 10 Min., nur nach mindestens 5 Antworten mit Punkten in der letzten halben Stunde
    if (select count(*) from public.wissen_attempts a
        where a.user_id = v_me and a.xp_earned > 0 and a.item_id not like 'bonus:%' and a.created_at > now() - interval '30 minutes') >= 5
       and not exists (select 1 from public.wissen_attempts a
                       where a.user_id = v_me and a.item_id like 'bonus:%' and a.xp_earned > 0 and a.created_at > now() - interval '10 minutes') then
      v_xp := least(greatest(coalesce(p_xp, 0), 0), 10);
    end if;
  else
    select * into v_prev from public.wissen_item_progress where user_id = v_me and item_id = p_item for update;
    if p_retry and p_correct and v_prev.item_id is not null then
      -- in derselben Lektion erst falsch, dann richtig: sitzt jetzt – Stufe 2 (morgen wieder), keine Punkte
      v_box := greatest(v_prev.box, 2); v_best := v_prev.best_box;
      v_due := greatest(v_prev.due_at, now() + make_interval(days => v_days[v_box]));
    elsif p_correct and v_prev.item_id is not null and v_prev.due_at > now() then
      -- noch nicht wieder fällig: reine Übung – Stufe und Fälligkeit bleiben, keine Punkte
      v_box := v_prev.box; v_best := v_prev.best_box; v_due := v_prev.due_at;
    else
      v_box  := case when p_correct then least(6, coalesce(v_prev.box, 1) + 1) else 1 end;
      v_best := greatest(coalesce(v_prev.best_box, 0), case when p_correct then v_box else 0 end);
      v_due  := now() + make_interval(days => v_days[v_box]);
    end if;
    if p_correct and not p_retry and v_box > coalesce(v_prev.best_box, 0) then
      v_xp := least(greatest(coalesce(p_xp, 0), 0), case when p_type = 'card' then 5 else 20 end);
    end if;
    insert into public.wissen_item_progress (user_id, item_id, item_type, box, best_box, due_at, times_correct, times_wrong, last_seen_at)
    values (v_me, p_item, p_type, v_box, v_best, v_due, (p_correct)::int, (not p_correct)::int, now())
    on conflict (user_id, item_id) do update
      set box = excluded.box, best_box = excluded.best_box, due_at = excluded.due_at, last_seen_at = now(),
          times_correct = public.wissen_item_progress.times_correct + excluded.times_correct,
          times_wrong = public.wissen_item_progress.times_wrong + excluded.times_wrong;
  end if;

  insert into public.wissen_attempts (user_id, item_id, item_type, correct, answer, mode, xp_earned)
  values (v_me, p_item, p_type, p_correct, p_answer, p_mode, v_xp);
  insert into public.wissen_profile (user_id, xp_total, last_active_date)
  values (v_me, v_xp, (now() at time zone 'Europe/Berlin')::date)
  on conflict (user_id) do update
    set xp_total = public.wissen_profile.xp_total + excluded.xp_total, last_active_date = excluded.last_active_date, updated_at = now()
  returning xp_total into v_total;
  perform set_config('clockin.wissen', 'off', true);

  return jsonb_build_object('xp', v_xp, 'xp_total', v_total, 'box', v_box, 'best_box', v_best, 'due_at', v_due);
end $$;

revoke execute on function public.wissen_answer(text, text, boolean, text, text[], integer, boolean) from public, anon;
grant execute on function public.wissen_answer(text, text, boolean, text, text[], integer, boolean) to authenticated;

-- Reparatur: letzte Antwort richtig, Stufe aber noch 1 → Stufe 2
do $$ begin
  perform set_config('clockin.wissen', 'on', true);
  update public.wissen_item_progress p
     set box = 2, due_at = l.last_at + interval '1 day'
    from (select distinct on (a.user_id, a.item_id) a.user_id, a.item_id, a.correct, a.created_at as last_at
          from public.wissen_attempts a
          where a.item_id not like 'bonus:%'
          order by a.user_id, a.item_id, a.created_at desc) l
   where p.user_id = l.user_id and p.item_id = l.item_id and p.box = 1 and l.correct;
  perform set_config('clockin.wissen', 'off', true);
end $$;

-- =============================================================================
-- Wissen · Level und Wiederholungen korrigieren (einmalig)
-- =============================================================================
-- 1) Level zu hoch: Beim Umstieg auf faire Punkte wurden ALLE alten Punkte übernommen – auch die aus der alten
--    App, die für jedes erneute Durchspielen derselben Frage wieder Punkte gab. Neu berechnet: je Frage/Karte
--    zählen die alten Punkte nur einmal (höchster Wert), Bonus „fehlerfrei“ höchstens einmal pro Tag.
-- 2) Zu viele fällige Wiederholungen: Fragen, deren letzte Antwort richtig war, gelten als gelernt. Sie kommen
--    nicht alle auf einmal wieder, sondern verteilt über die nächsten 2–8 Tage. Falsch beantwortete bleiben fällig.
-- Läuft nur EINMAL (Merker in job_runs) – ein erneutes Ausführen ändert nichts. Voraussetzung: 20261122090000_wissen_retry.sql
-- =============================================================================

do $$
begin
  insert into public.job_runs (job, day) values ('wissen_fix_level_due', date '2000-01-01') on conflict do nothing;
  if not found then
    return;  -- schon gelaufen
  end if;
  perform set_config('clockin.wissen', 'on', true);

  -- 1) Gesamt-XP fair neu berechnen
  update public.wissen_profile p
     set xp_total = coalesce(x.items, 0) + coalesce(x.bonus, 0), updated_at = now()
    from (
      select u.user_id,
             (select sum(m) from (select max(a.xp_earned) m from public.wissen_attempts a
                                  where a.user_id = u.user_id and a.item_id not like 'bonus:%' group by a.item_id) i) as items,
             (select sum(m) from (select max(a.xp_earned) m from public.wissen_attempts a
                                  where a.user_id = u.user_id and a.item_id like 'bonus:%'
                                  group by (a.created_at at time zone 'Europe/Berlin')::date) b) as bonus
      from (select distinct user_id from public.wissen_profile) u
    ) x
   where p.user_id = x.user_id;

  -- 2) Gelernte Fragen verteilt wiedervorlegen (2–8 Tage), nicht alle sofort
  update public.wissen_item_progress p
     set box = greatest(p.box, 2),
         due_at = now() + make_interval(days => 2 + abs(hashtext(p.user_id::text || p.item_id)) % 7)
    from (select distinct on (a.user_id, a.item_id) a.user_id, a.item_id, a.correct
          from public.wissen_attempts a
          where a.item_id not like 'bonus:%'
          order by a.user_id, a.item_id, a.created_at desc) l
   where p.user_id = l.user_id and p.item_id = l.item_id and l.correct and p.due_at <= now() + interval '1 day';

  perform set_config('clockin.wissen', 'off', true);
end $$;

-- =============================================================================
-- Aufgaben · Fotonachweis per Telegram prüfen
-- =============================================================================
-- Sobald zu einer Aufgabe ein Fotonachweis hochgeladen wird, schickt die Function „aufgaben“ das Foto mit der
-- Aufgabe an die Empfänger (AUFGABEN_EMPFAENGER, z. B. Tobi und Domi) – mit „Freigeben“ und „Ablehnen“.
-- Ablehnen: keine Punkte für die Aufgabe, und sie wird für morgen neu angelegt – wieder mit Fotonachweis.
-- (Mehrfach ausführbar.) Voraussetzung: 20261103090000_notes_daily_telegram.sql
-- =============================================================================

create or replace function private.note_pages_proof_notify() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.deleted_at is null
     and jsonb_typeof(new.props -> '__proof') = 'object'
     and (new.props -> '__proof' ->> 'url') is distinct from (old.props -> '__proof' ->> 'url') then
    perform private.call_aufgaben(jsonb_build_object('action', 'proof_new', 'page_id', new.id));
  end if;
  return null;
end $$;

drop trigger if exists note_pages_proof_notify on public.note_pages;
create trigger note_pages_proof_notify after update of props on public.note_pages
  for each row execute function private.note_pages_proof_notify();

revoke execute on function private.note_pages_proof_notify() from public, anon, authenticated;

-- =============================================================================
-- Clock-In · Statistik für Admins und Studioleitungen
-- =============================================================================
-- team_stats(von, bis): je Person Soll/Ist-Stunden, Gutschriften, Krank-/Urlaubs-/Schultage, Verspätungen,
-- Überstunden, früher gegangen und vergessenes Ausstempeln. Sichtbar: Admins alle, Studioleitung die Leute
-- ihres Studios (gleiche Regel wie überall: private.manages_user). Höchstens 366 Tage, Ende spätestens gestern.
-- Soll je Person erst ab Beginn der Zählung: frühestens Arbeitsbeginn (employment_start) und erste Stempelung
-- in Clock-In – vorher gibt es keine Ist-Stunden, also auch kein Soll. (Mehrfach ausführbar.)
-- =============================================================================

drop function if exists public.team_stats(date, date);
create function public.team_stats(p_from date, p_to date)
returns table (
  user_id uuid, first_name text, last_name text, role public.user_role, home_location_id uuid,
  weekly_target_minutes integer, target_minutes integer, worked_minutes integer, credit_minutes integer,
  late_count integer, late_minutes integer, overtime_pending_minutes integer, overtime_approved_minutes integer,
  open_days integer, forgotten_count integer, early_count integer, early_minutes integer,
  sick_days integer, vacation_days integer, school_days integer, work_shifts integer,
  counted_from date   -- ab hier zählt das Soll (null = noch nie gestempelt)
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_to   date := least(p_to, (now() at time zone 'Europe/Berlin')::date - 1);  -- bis gestern (heute läuft noch)
  v_days integer;
  v_start date;
  u      record;
  s      record;
  v_from date;
  v_end  date;
begin
  if auth.uid() is not null and not (private.is_admin() or private.is_manager()) then
    raise exception 'Statistik nur für Admins und Studioleitungen.';
  end if;
  if p_from is null or v_to < p_from then
    return;
  end if;
  if v_to - p_from > 366 then
    raise exception 'Zeitraum zu lang (höchstens ein Jahr).';
  end if;

  for u in
    select x.id, x.first_name, x.last_name, x.role, x.home_location_id, coalesce(e.weekly_target_minutes, 0) as weekly,
           e.employment_start,
           (select min((t.recorded_at at time zone 'Europe/Berlin')::date) from public.time_logs t
            where t.user_id = x.id and t.approval_status <> 'rejected') as first_stamp
    from public.users x
    left join public.employment_details e on e.user_id = x.id
    where x.is_active and x.role <> 'admin' and x.time_tracking
      and (auth.uid() is null or private.manages_user(x.id))
    order by x.first_name, x.last_name
  loop
    user_id := u.id; first_name := u.first_name; last_name := u.last_name; role := u.role;
    home_location_id := u.home_location_id; weekly_target_minutes := u.weekly;
    -- Soll: Wochenstunden ÷ 5 je Werktag (Mo–Fr) ab Beginn der Zählung bis heute
    v_start := greatest(p_from, u.employment_start, u.first_stamp);
    counted_from := case when u.first_stamp is null then null else v_start end;
    select count(*) into v_days from generate_series(v_start, v_to, interval '1 day') d where extract(isodow from d) < 6;
    target_minutes := case when u.first_stamp is null then 0 else round(u.weekly / 5.0 * coalesce(v_days, 0)) end;
    worked_minutes := 0; credit_minutes := 0; late_count := 0; late_minutes := 0;
    overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_days := 0;
    -- Stundenberechnung in Blöcken von 90 Tagen (work_day_summary erlaubt höchstens 93)
    v_from := p_from;
    while v_from <= v_to loop
      v_end := least(v_from + 89, v_to);
      for s in select * from public.work_day_summary(u.id, v_from, v_end) loop
        worked_minutes := worked_minutes + s.worked_minutes;
        credit_minutes := credit_minutes + s.credit_minutes;
        late_count := late_count + (s.late_minutes > 0)::int;
        late_minutes := late_minutes + s.late_minutes;
        overtime_pending_minutes := overtime_pending_minutes + s.overtime_pending_minutes;
        overtime_approved_minutes := overtime_approved_minutes + s.overtime_approved_minutes;
        open_days := open_days + (s.open_session and s.day < v_to)::int;
      end loop;
      v_from := v_end + 1;
    end loop;
    select count(*) filter (where t.source = 'auto_checkout')
      into forgotten_count
    from public.time_logs t
    where t.user_id = u.id and t.approval_status <> 'rejected'
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    -- Früher gegangen: Minusstunden = Zeit bis Schichtende, wenn nicht „bis Schichtende angerechnet“ oder „krank“
    select count(*), coalesce(sum(floor(extract(epoch from sh.ends_at - t.recorded_at) / 60)), 0)::integer
      into early_count, early_minutes
    from public.time_logs t
    join public.shifts sh on sh.id = t.shift_id
    where t.user_id = u.id and t.event_type = 'clock_out' and t.approval_status <> 'rejected'
      and t.early_status is not null and t.early_status not in ('approved', 'sick')
      and t.recorded_at < sh.ends_at
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    select count(distinct sh.shift_date) filter (where sh.shift_type = 'sick'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vacation'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vocational_school'),
           count(*) filter (where sh.shift_type = 'work')
      into sick_days, vacation_days, school_days, work_shifts
    from public.shifts sh
    where sh.user_id = u.id and sh.shift_date between p_from and v_to;
    return next;
  end loop;
end $$;

revoke execute on function public.team_stats(date, date) from public, anon;
grant execute on function public.team_stats(date, date) to authenticated, service_role;

-- =============================================================================
-- Clock-In · Krankheit auch am Wochenende eintragen (für die Krankenkasse)
-- =============================================================================
-- Eine Arbeitsunfähigkeit läuft über Kalendertage – auch Samstag und Sonntag. Krank-Einträge am Wochenende
-- zählen deshalb als Krankheitstag, bringen aber keine Stunden-Gutschrift (das Soll gilt nur Mo–Fr).
-- Ausnahme: Krank statt einer geplanten Wochenend-Schicht zählt wie bisher mit der Schichtdauer. (Mehrfach ausführbar.)
-- =============================================================================

create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub (Frei: 0; Krank höchstens 6,5 Std. inkl. Arbeit)
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
  v_school   integer;
  v_absent   integer;
  v_sick     boolean;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Schule pauschal (7 Std., für alle); sonst Azubis Tagesanteil (höchstens ein Tag),
    -- sonst Pauschale bzw. Schichtdauer. „Frei“ zählt nichts.
    select (array_agg(s.shift_type order by s.starts_at))[1],
           -- Schule: ganzer Tag pauschal 7 Std.; Teil-Tag (Schule/Prüfung + Schicht) mit der Dauer
           round(case when bool_or(s.shift_type::text = 'vocational_school' and not s.credit_by_time)
                      then v_settings.school_credit_minutes
                      else coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60)
                                      filter (where s.shift_type::text = 'vocational_school' and s.credit_by_time), 0) end)::integer,
           -- Urlaub/Krank: Azubis Tagesanteil (höchstens ein Tag), sonst Pauschale bzw. Schichtdauer
           round(case when v_daily is null
                      then least(count(*) filter (where not s.from_shift and s.shift_type::text in ('vacation', 'sick')
                                                  and not (s.shift_type::text = 'sick' and extract(isodow from v_day) >= 6)), 1)
                             * v_settings.absence_credit_minutes
                           + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                      else least(coalesce(sum(s.credit_share) filter (where s.shift_type::text in ('vacation', 'sick')
                                    and not (s.shift_type::text = 'sick' and not s.from_shift and extract(isodow from v_day) >= 6)), 0), 1)
                             * v_daily end)::integer,
           coalesce(bool_or(s.shift_type::text = 'sick'), false)
      into absence, v_school, v_absent, v_sick
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status, t.early_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        -- früher gegangen, freigegeben („wenig los“) → zählt bis Schichtende
        if v_shift.id is not null and ev.early_status = 'approved' and ev.recorded_at < v_shift.ends_at then
          v_end := v_shift.ends_at;
        end if;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          -- Lücke zwischen zwei Einsätzen (Splitschicht, Herold + Schicht …) zählt als Pause,
          -- aber nur ab 15 Min. am Stück (Ruhepause nach § 4 ArbZG)
          if v_prev_end is not null and v_start > v_prev_end then
            v_minutes := floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
            if v_minutes >= v_settings.min_break_minutes then
              v_gaps := v_gaps + v_minutes;
            end if;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);

    -- Krank (auch „Schicht + krank“): Arbeitszeit + Krank-Gutschrift höchstens 6,5 Std. am Tag;
    -- tatsächlich Gearbeitetes wird nie gekürzt
    if v_sick then
      v_absent := least(v_absent, greatest(0, v_settings.sick_max_minutes - worked_minutes));
    end if;
    credit_minutes := v_school + v_absent;
    return next;
  end loop;
end $$;

-- Testkonto: users.is_test. Taucht nicht in der Statistik (team_stats), der Aufgaben-Team-Wertung (note_week_active)
-- und den Kollegen-/Dienstplanlisten der Mitarbeiter auf. Admins sehen es mit „Test“-Markierung. Wiederholbar.
alter table public.users add column if not exists is_test boolean not null default false;

-- Aufgaben-Team-Wertung: Testkonten zählen nicht
create or replace function public.note_week_active(p_from date, p_to date) returns setof uuid
language sql stable security definer set search_path = '' as $$
  select u.auth_user_id
  from public.users u
  where u.is_active and not u.is_test and u.auth_user_id is not null
    and ((select auth.uid()) is null or private.is_note_user())
    and exists (select 1 from private.note_counting_days(u.id, p_from) as d where d < p_to)
$$;

-- Statistik „Stunden & Abwesenheit“: ohne Testkonten
drop function if exists public.team_stats(date, date);
create function public.team_stats(p_from date, p_to date)
returns table (
  user_id uuid, first_name text, last_name text, role public.user_role, home_location_id uuid,
  weekly_target_minutes integer, target_minutes integer, worked_minutes integer, credit_minutes integer,
  late_count integer, late_minutes integer, overtime_pending_minutes integer, overtime_approved_minutes integer,
  open_days integer, forgotten_count integer, early_count integer, early_minutes integer,
  sick_days integer, vacation_days integer, school_days integer, work_shifts integer,
  counted_from date   -- ab hier zählt das Soll (null = noch nie gestempelt)
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_to   date := least(p_to, (now() at time zone 'Europe/Berlin')::date - 1);  -- bis gestern (heute läuft noch)
  v_days integer;
  v_start date;
  u      record;
  s      record;
  v_from date;
  v_end  date;
begin
  if auth.uid() is not null and not (private.is_admin() or private.is_manager()) then
    raise exception 'Statistik nur für Admins und Studioleitungen.';
  end if;
  if p_from is null or v_to < p_from then
    return;
  end if;
  if v_to - p_from > 366 then
    raise exception 'Zeitraum zu lang (höchstens ein Jahr).';
  end if;

  for u in
    select x.id, x.first_name, x.last_name, x.role, x.home_location_id, coalesce(e.weekly_target_minutes, 0) as weekly,
           e.employment_start,
           (select min((t.recorded_at at time zone 'Europe/Berlin')::date) from public.time_logs t
            where t.user_id = x.id and t.approval_status <> 'rejected') as first_stamp
    from public.users x
    left join public.employment_details e on e.user_id = x.id
    where x.is_active and not x.is_test and x.role <> 'admin' and x.time_tracking
      and (auth.uid() is null or private.manages_user(x.id))
    order by x.first_name, x.last_name
  loop
    user_id := u.id; first_name := u.first_name; last_name := u.last_name; role := u.role;
    home_location_id := u.home_location_id; weekly_target_minutes := u.weekly;
    -- Soll: Wochenstunden ÷ 5 je Werktag (Mo–Fr) ab Beginn der Zählung bis heute
    v_start := greatest(p_from, u.employment_start, u.first_stamp);
    counted_from := case when u.first_stamp is null then null else v_start end;
    select count(*) into v_days from generate_series(v_start, v_to, interval '1 day') d where extract(isodow from d) < 6;
    target_minutes := case when u.first_stamp is null then 0 else round(u.weekly / 5.0 * coalesce(v_days, 0)) end;
    worked_minutes := 0; credit_minutes := 0; late_count := 0; late_minutes := 0;
    overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_days := 0;
    -- Stundenberechnung in Blöcken von 90 Tagen (work_day_summary erlaubt höchstens 93)
    v_from := p_from;
    while v_from <= v_to loop
      v_end := least(v_from + 89, v_to);
      for s in select * from public.work_day_summary(u.id, v_from, v_end) loop
        worked_minutes := worked_minutes + s.worked_minutes;
        credit_minutes := credit_minutes + s.credit_minutes;
        late_count := late_count + (s.late_minutes > 0)::int;
        late_minutes := late_minutes + s.late_minutes;
        overtime_pending_minutes := overtime_pending_minutes + s.overtime_pending_minutes;
        overtime_approved_minutes := overtime_approved_minutes + s.overtime_approved_minutes;
        open_days := open_days + (s.open_session and s.day < v_to)::int;
      end loop;
      v_from := v_end + 1;
    end loop;
    select count(*) filter (where t.source = 'auto_checkout')
      into forgotten_count
    from public.time_logs t
    where t.user_id = u.id and t.approval_status <> 'rejected'
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    -- Früher gegangen: Minusstunden = Zeit bis Schichtende, wenn nicht „bis Schichtende angerechnet“ oder „krank“
    select count(*), coalesce(sum(floor(extract(epoch from sh.ends_at - t.recorded_at) / 60)), 0)::integer
      into early_count, early_minutes
    from public.time_logs t
    join public.shifts sh on sh.id = t.shift_id
    where t.user_id = u.id and t.event_type = 'clock_out' and t.approval_status <> 'rejected'
      and t.early_status is not null and t.early_status not in ('approved', 'sick')
      and t.recorded_at < sh.ends_at
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    select count(distinct sh.shift_date) filter (where sh.shift_type = 'sick'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vacation'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vocational_school'),
           count(*) filter (where sh.shift_type = 'work')
      into sick_days, vacation_days, school_days, work_shifts
    from public.shifts sh
    where sh.user_id = u.id and sh.shift_date between p_from and v_to;
    return next;
  end loop;
end $$;

revoke execute on function public.team_stats(date, date) from public, anon;
grant execute on function public.team_stats(date, date) to authenticated, service_role;

-- =============================================================================
-- Clock-In · Tauschanfragen sichtbarer machen (mehrfach ausführbar)
-- =============================================================================
-- 1) Neue Anfrage: Mitteilung an die angefragte Person (wie bisher) UND an die Studioleitung(en) zur Info.
-- 2) Neue Anfrage: Telegram-Info an die Admins („wartet auf Zustimmung von …“), Freigabe-Knöpfe wie bisher erst
--    nach der Zustimmung.
-- 3) Gegenseitige Doppel-Anfrage (beide fragen sich gegenseitig für dieselben Schichten) wird verhindert – mit Hinweis,
--    der Anfrage des anderen zuzustimmen.
-- =============================================================================

-- ---------------- 1) Mitteilungen ----------------
create or replace function private.swap_requests_inform() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  v_req  text := (select first_name from public.users where id = new.requester_id);
  v_tgt  text := (select first_name from public.users where id = new.target_user_id);
  v_what text := (select private.fmt_shift(s.starts_at, s.ends_at) from public.shifts s where s.id = new.requester_shift_id);
  v_back text := (select private.fmt_shift(s.starts_at, s.ends_at) from public.shifts s where s.id = new.target_shift_id);
  v_lead uuid;
begin
  if tg_op = 'INSERT' then
    perform private.notify_user(new.target_user_id, 'swap', v_req || ' möchte mit dir tauschen',
      'Du übernimmst ' || coalesce(v_what, '?') || coalesce(', dafür gibst du ' || v_back || ' ab', '')
      || ' – bitte zustimmen oder ablehnen.', new.id::text);
    -- Studioleitung(en) der beteiligten Studios zur Info (nicht die Beteiligten selbst)
    for v_lead in
      select distinct m.user_id
      from public.location_managers m
      join public.shifts s on s.location_id = m.location_id and s.id in (new.requester_shift_id, new.target_shift_id)
      join public.users u on u.id = m.user_id and u.is_active
      where m.user_id not in (new.requester_id, new.target_user_id)
    loop
      perform private.notify_user(v_lead, 'swap', 'Tauschanfrage: ' || v_req || ' → ' || v_tgt,
        'Schicht ' || coalesce(v_what, '?') || coalesce(' gegen ' || v_back, '') || ' – wartet auf ' || v_tgt || 's Zustimmung.',
        'lead:' || new.id::text);
    end loop;
  elsif old.target_accepted_at is null and new.target_accepted_at is not null and new.status = 'pending' then
    perform private.notify_user(new.requester_id, 'swap', v_tgt || ' hat dem Tausch zugestimmt',
      'Schicht ' || coalesce(v_what, '?') || ' – jetzt entscheidet die Studioleitung.');
  elsif old.status = 'pending' and new.status = 'approved' then
    perform private.notify_user(new.requester_id, 'swap', 'Tausch freigegeben', 'Schicht ' || coalesce(v_what, '?') || ' übernimmt ' || v_tgt || '.');
    perform private.notify_user(new.target_user_id, 'swap', 'Tausch freigegeben', 'Du übernimmst die Schicht ' || coalesce(v_what, '?') || ' von ' || v_req || '.');
  elsif old.status = 'pending' and new.status = 'rejected' then
    perform private.notify_user(new.requester_id, 'swap', 'Tausch abgelehnt',
      'Schicht ' || coalesce(v_what, '?') || coalesce(' – ' || nullif(new.decision_note, 'per Telegram'), ''));
    if old.target_accepted_at is not null then
      perform private.notify_user(new.target_user_id, 'swap', 'Tausch abgelehnt', 'Schicht ' || coalesce(v_what, '?') || ' von ' || v_req || '.');
    end if;
  end if;
  return null;
end $$;

drop trigger if exists inform on public.swap_requests;
create trigger inform after insert or update on public.swap_requests
  for each row execute function private.swap_requests_inform();

-- ---------------- 2) Telegram ----------------
create or replace function private.notify_swap_request() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' and new.status = 'pending' and new.target_accepted_at is null then
    -- nur Info: neue Anfrage, wartet auf die angefragte Person
    perform private.call_telegram(jsonb_build_object('type', 'swap_new', 'id', new.id));
  elsif new.status = 'pending' and new.target_accepted_at is not null
     and (tg_op = 'INSERT' or old.target_accepted_at is null) then
    perform private.call_telegram(jsonb_build_object('type', 'swap_request', 'id', new.id));
  end if;
  return null;
end $$;

drop trigger if exists notify_telegram on public.swap_requests;
create trigger notify_telegram after insert or update of target_accepted_at on public.swap_requests
  for each row execute function private.notify_swap_request();

-- ---------------- 3) Gegenseitige Doppel-Anfrage ----------------
create or replace function private.swap_requests_mutual() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'pending' and new.target_shift_id is not null and exists (
       select 1 from public.swap_requests r
       where r.status = 'pending'
         and r.requester_id = new.target_user_id and r.target_user_id = new.requester_id
         and r.requester_shift_id = new.target_shift_id and r.target_shift_id = new.requester_shift_id) then
    raise exception 'Schichttausch: % hat dir genau diesen Tausch schon angeboten – stimme unter Mitteilungen (Glocke) zu.',
      (select first_name from public.users where id = new.target_user_id);
  end if;
  return new;
end $$;

drop trigger if exists mutual on public.swap_requests;
create trigger mutual before insert on public.swap_requests
  for each row execute function private.swap_requests_mutual();

revoke execute on function private.swap_requests_mutual() from public, anon, authenticated;

-- =============================================================================
-- Clock-In · Prüf-Paket (mehrfach ausführbar)
-- =============================================================================
-- 1) Tausch: Zustimmen/Freigeben nur, solange keine der beiden Schichten begonnen hat.
-- 2) Tausch: offene Anfragen laufen automatisch ab, sobald die Schicht beginnt (Mitteilung an den Antragsteller).
-- 3) Testkonten: nicht im Freitags-Wochenbericht und nicht in den Zählern der Verwaltung.
-- 8) Tausch: Erinnerung, wenn eine Anfrage über 24 h unbeantwortet ist (Mitteilung + Telegram-Info an die Admins).
-- 11) Wissen: Wochen-Rangliste je Studio (nur Durchschnitt, keine Einzelnen).
-- 12) health_check(): Was hängt? (offene Anträge, vergessenes Ausstempeln, fehlende Vertragsdaten)
-- =============================================================================

-- ---------------- 1) Nicht für begonnene Schichten ----------------
create or replace function private.swap_requests_not_past() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if (new.status = 'approved' and old.status = 'pending')
     or (old.target_accepted_at is null and new.target_accepted_at is not null) then
    if exists (select 1 from public.shifts s
               where s.id in (old.requester_shift_id, old.target_shift_id) and s.starts_at <= now()) then
      raise exception 'Schichttausch: Die Schicht hat schon begonnen – Tausch nicht mehr möglich.';
    end if;
  end if;
  return new;
end $$;

drop trigger if exists not_past on public.swap_requests;
create trigger not_past before update on public.swap_requests
  for each row execute function private.swap_requests_not_past();

-- ---------------- 2) + 8) Ablauf und Erinnerung ----------------
create or replace function private.swap_housekeeping() returns void
language plpgsql security definer set search_path = '' as $$
declare
  r record;
  v_stale integer;
begin
  -- 2) abgelaufen: Schicht hat begonnen
  for r in
    select q.id, q.requester_id, (select first_name from public.users where id = q.target_user_id) as tgt,
           (select private.fmt_shift(s.starts_at, s.ends_at) from public.shifts s where s.id = q.requester_shift_id) as what
    from public.swap_requests q
    where q.status = 'pending'
      and exists (select 1 from public.shifts s where s.id in (q.requester_shift_id, q.target_shift_id) and s.starts_at <= now())
  loop
    update public.swap_requests set status = 'cancelled', decision_note = 'Abgelaufen: Die Schicht hat schon begonnen.' where id = r.id;
    perform private.notify_user(r.requester_id, 'swap', 'Tausch abgelaufen',
      'Schicht ' || coalesce(r.what, '?') || ' – ' || coalesce(r.tgt, 'die angefragte Person') || ' hat nicht rechtzeitig reagiert.');
  end loop;

  -- 8) Erinnerung nach 24 h ohne Antwort (je Anfrage einmal)
  v_stale := 0;
  for r in
    select q.id, q.target_user_id, (select first_name from public.users where id = q.requester_id) as req,
           (select private.fmt_shift(s.starts_at, s.ends_at) from public.shifts s where s.id = q.requester_shift_id) as what
    from public.swap_requests q
    where q.status = 'pending' and q.target_accepted_at is null and q.created_at < now() - interval '24 hours'
  loop
    if not exists (select 1 from public.job_runs j where j.job = 'swap_remind:' || r.id) then
      insert into public.job_runs (job, day) values ('swap_remind:' || r.id, current_date) on conflict do nothing;
      perform private.notify_user(r.target_user_id, 'swap', 'Erinnerung: ' || r.req || ' wartet auf deine Antwort',
        'Tausch ' || coalesce(r.what, '?') || ' – bitte zustimmen oder ablehnen.', 'remind:' || r.id::text);
      v_stale := v_stale + 1;
    end if;
  end loop;
  if v_stale > 0 then
    perform private.call_telegram(jsonb_build_object('type', 'swap_stale'));
  end if;
end $$;

create or replace function private.hourly_jobs() returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_local    timestamp := now() at time zone 'Europe/Berlin';
  v_day      date;
begin
  select * into v_settings from public.rule_settings;
  perform private.swap_housekeeping();
  delete from public.job_runs where day < v_local::date - 60;

  if private.job_due('auto_checkout', v_settings.auto_checkout_hour, v_local) is not null then
    perform private.auto_checkout();
  end if;
  v_day := private.job_due('absence_check', v_settings.absence_check_hour, v_local);
  if v_day is not null and extract(isodow from v_day) <> 7 then  -- Sonntag nie
    perform private.call_telegram(jsonb_build_object('type', 'absence_check', 'date', v_day));
  end if;
  v_day := private.job_due('weekly_report', v_settings.weekly_report_hour, v_local);
  if v_day is not null and extract(isodow from v_day) = v_settings.weekly_report_dow then
    perform private.call_telegram(jsonb_build_object(
      'type', 'weekly_report', 'from', date_trunc('week', v_day)::date, 'to', v_day));
  end if;
  -- Erste Woche im Monat (erster Montag, 9 Uhr): Erinnerung an Tobias, die Schultermine (IST) zu aktualisieren
  v_day := private.job_due('school_reminder', 9, v_local);
  if v_day is not null and extract(isodow from v_day) = 1 and extract(day from v_day) <= 7 then
    perform private.call_telegram(jsonb_build_object(
      'type', 'school_reminder',
      'user_id', (select u.id from public.users u
                  where u.role = 'admin' and u.is_active and u.first_name ilike 'Tobi%'
                  order by u.first_name limit 1)));
  end if;
  v_day := private.job_due('monthly_report', v_settings.monthly_report_hour, v_local);
  if v_day is not null and extract(day from v_day) = 1 and coalesce(v_settings.monthly_report_email, '') <> '' then
    perform private.call_telegram(jsonb_build_object('type', 'monthly_report', 'month', date_trunc('month', v_day)::date));
  end if;
end $$;

-- ---------------- 3) Testkonten raus ----------------
create or replace function public.weekly_report(p_from date, p_to date)
returns table (
  user_id                   uuid,
  first_name                text,
  last_name                 text,
  role                      public.user_role,
  target_minutes            integer,
  worked_minutes            integer,
  credit_minutes            integer,
  late_count                integer,
  late_minutes              integer,
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_days                 integer,
  forgotten_count           integer
)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, u.role,
         coalesce(e.weekly_target_minutes, 0),
         coalesce(sum(s.worked_minutes), 0)::integer,
         coalesce(sum(s.credit_minutes), 0)::integer,
         (count(*) filter (where s.late_minutes > 0))::integer,
         coalesce(sum(s.late_minutes), 0)::integer,
         coalesce(sum(s.overtime_pending_minutes), 0)::integer,
         coalesce(sum(s.overtime_approved_minutes), 0)::integer,
         (count(*) filter (where s.open_session))::integer,
         (select count(*) from public.time_logs t
          where t.user_id = u.id and t.source = 'auto_checkout'
            and t.recorded_at >= private.berlin_day_start(p_from)
            and t.recorded_at < private.berlin_day_start(p_to + 1))::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  cross join lateral public.work_day_summary(u.id, p_from, p_to) s
  where u.is_active and not u.is_test and u.role <> 'admin' and u.time_tracking
  group by u.id, u.first_name, u.last_name, u.role, e.weekly_target_minutes
  order by u.last_name, u.first_name
$$;

create or replace function public.admin_open_counts() returns jsonb
language sql stable security invoker set search_path = '' as $$
  select jsonb_build_object(
    'approvals', (select count(*) from public.time_logs t join public.users u on u.id = t.user_id where t.approval_status = 'pending' and not u.is_test),
    'overtime',  (select count(*) from public.time_logs t join public.users u on u.id = t.user_id where t.overtime_status = 'pending' and not u.is_test),
    'early',     (select count(*) from public.time_logs t join public.users u on u.id = t.user_id where t.early_status = 'pending' and not u.is_test),
    'swaps',     (select count(*) from public.swap_requests q join public.users u on u.id = q.requester_id
                  where q.status = 'pending' and q.target_accepted_at is not null and not u.is_test),
    'vacation',  (select count(*) from public.vacation_requests_open() v join public.users u on u.id = v.user_id where v.can_decide and not u.is_test))
$$;

-- ---------------- 11) Wissen: Wochen-Rangliste je Studio ----------------
create or replace function public.wissen_week_board(p_from date default null)
returns table (location_id uuid, name text, people integer, xp integer, avg_xp numeric, rank integer)
language sql stable security definer set search_path = '' as $$
  with w as (
    select coalesce(p_from, date_trunc('week', (now() at time zone 'Europe/Berlin'))::date) as d
  ), per as (
    select u.home_location_id as loc, u.id,
           coalesce((select sum(a.xp_earned) from public.wissen_attempts a, w
                     where a.user_id = u.auth_user_id
                       and a.created_at >= private.berlin_day_start(w.d)
                       and a.created_at < private.berlin_day_start(w.d + 7)), 0) as xp
    from public.users u
    where u.is_active and not u.is_test and u.role <> 'admin' and u.auth_user_id is not null and u.home_location_id is not null
  ), agg as (
    select l.id, l.name, count(per.id)::integer as people, coalesce(sum(per.xp), 0)::integer as xp,
           round(coalesce(sum(per.xp), 0)::numeric / greatest(count(per.id), 1), 1) as avg_xp
    from public.locations l join per on per.loc = l.id
    where l.is_active
    group by l.id, l.name
  )
  select id, name, people, xp, avg_xp, (rank() over (order by avg_xp desc))::integer from agg
  where (select auth.uid()) is null or private.current_user_id() is not null
  order by avg_xp desc, name
$$;
revoke execute on function public.wissen_week_board(date) from public, anon;
grant execute on function public.wissen_week_board(date) to authenticated, service_role;

-- ---------------- 12) Was hängt? ----------------
create or replace function public.health_check()
returns table (area text, items integer, hint text)
language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not private.is_admin() then
    raise exception 'Nur für Admins.';
  end if;
  return query
  with real_users as (select id from public.users where is_active and not is_test)
  select x.area, x.items, x.hint from (
    select 'Tauschanfragen ohne Antwort (> 2 Tage)' as area,
           (select count(*) from public.swap_requests q where q.status = 'pending' and q.target_accepted_at is null
              and q.created_at < now() - interval '2 days' and q.requester_id in (select id from real_users))::integer as items,
           'Kollege antwortet nicht – ansprechen oder Antrag stornieren lassen' as hint
    union all
    select 'Tausch wartet auf Freigabe (> 2 Tage)',
           (select count(*) from public.swap_requests q where q.status = 'pending' and q.target_accepted_at is not null
              and q.created_at < now() - interval '2 days' and q.requester_id in (select id from real_users))::integer,
           'Verwaltung → Freigaben'
    union all
    select 'Nachträge/Buchungen offen (> 3 Tage)',
           (select count(*) from public.time_logs t where t.approval_status = 'pending' and t.recorded_at < now() - interval '3 days'
              and t.user_id in (select id from real_users))::integer,
           'Verwaltung → Freigaben'
    union all
    select 'Überstunden offen (> 7 Tage)',
           (select count(*) from public.time_logs t where t.overtime_status = 'pending' and t.recorded_at < now() - interval '7 days'
              and t.user_id in (select id from real_users))::integer,
           'Verwaltung → Freigaben'
    union all
    select 'Früher gehen offen (> 3 Tage)',
           (select count(*) from public.time_logs t where t.early_status = 'pending' and t.recorded_at < now() - interval '3 days'
              and t.user_id in (select id from real_users))::integer,
           'Verwaltung → Freigaben'
    union all
    select 'Urlaubsanträge offen (> 7 Tage)',
           (select count(*) from public.vacation_requests v where v.status in ('pending_lead', 'pending_final')
              and v.created_at < now() - interval '7 days' and v.user_id in (select id from real_users))::integer,
           'Mitteilungen bzw. Freigaben → Urlaub'
    union all
    select 'Seit über 16 h eingestempelt',
           (select count(*) from real_users r
             where (select t.event_type::text from public.time_logs t where t.user_id = r.id and t.approval_status <> 'rejected'
                    order by t.recorded_at desc limit 1) in ('clock_in', 'break_start', 'break_end')
               and (select max(t.recorded_at) from public.time_logs t where t.user_id = r.id) < now() - interval '16 hours')::integer,
           'Ausstempeln vergessen – Verwaltung → Zeiten'
    union all
    select 'Mitarbeiter ohne Vertragsdaten',
           (select count(*) from public.users u where u.is_active and not u.is_test and u.role <> 'admin'
              and not exists (select 1 from public.employment_details e where e.user_id = u.id))::integer,
           'Verwaltung → Mitarbeiter → Wochenstunden eintragen'
  ) x where x.items > 0;
end $$;
revoke execute on function public.health_check() from public, anon;
grant execute on function public.health_check() to authenticated, service_role;

-- =============================================================================
-- Clock-In · Studio-Geräte (Tablets und Studio-PCs) per Klick abmelden (mehrfach ausführbar, löscht nichts)
-- =============================================================================
-- Admin setzt logout_requested_at; jedes Gerät fragt höchstens jede Minute nach (kiosk_logout_check) und meldet sich
-- ab, wenn die Anforderung NACH seinem Login liegt. Ein danach neu angemeldetes Gerät bleibt angemeldet.
-- =============================================================================

alter table public.kiosk_devices add column if not exists logout_requested_at timestamptz;

-- Admin: alle aktiven Geräte (oder nur ein Studio) abmelden → Anzahl
create or replace function public.kiosk_logout_all(p_location uuid default null) returns integer
language plpgsql security definer set search_path = '' as $$
declare
  v_count integer;
begin
  if not private.is_admin() then
    raise exception 'Nur für Admins.';
  end if;
  update public.kiosk_devices
     set logout_requested_at = now()
   where is_active and (p_location is null or location_id = p_location);
  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- Gerät: Soll ich mich abmelden? Login-Zeitpunkt = Beginn der Supabase-Sitzung (auth.sessions über die session_id
-- im Token); fehlt die, zählt der von der App übergebene Zeitpunkt p_since. Ohne beides: nicht abmelden.
create or replace function public.kiosk_logout_check(p_since timestamptz default null) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare
  v_req   timestamptz;
  v_login timestamptz;
begin
  select d.logout_requested_at into v_req from public.kiosk_devices d where d.auth_user_id = auth.uid();
  if v_req is null then
    return false;
  end if;
  begin
    select s.created_at into v_login from auth.sessions s where s.id = nullif(auth.jwt() ->> 'session_id', '')::uuid;
  exception when others then
    v_login := null;  -- auth.sessions nicht lesbar → Zeitpunkt der App
  end;
  v_login := coalesce(v_login, p_since);
  return v_login is not null and v_req > v_login;
end $$;

revoke execute on function public.kiosk_logout_all(uuid) from public, anon;
grant execute on function public.kiosk_logout_all(uuid) to authenticated;
revoke execute on function public.kiosk_logout_check(timestamptz) from public, anon;
grant execute on function public.kiosk_logout_check(timestamptz) to authenticated;

-- =============================================================================
-- Clock-In · Feiertage (Bayern) und Push-Nachrichten aufs Handy (mehrfach ausführbar, löscht nichts)
-- =============================================================================
-- Feiertage: Soll an Feiertagen (Mo–Fr) = 0; Urlaub/Krank an Feiertagen ohne Gutschrift (außer Krank statt einer
--   geplanten Schicht); Urlaubstage zählen Feiertage nicht. Gilt für Statistik, Wochenbericht und Stunden.
-- Push: Jede Mitteilung (Glocke) geht zusätzlich als Push ans Handy, wenn die Person Push eingeschaltet hat.
--   Versand über die Telegram-Funktion (type 'push'); die Schlüssel (VAPID) erzeugt die Funktion selbst.
-- =============================================================================

-- ---------------- Feiertage ----------------
create or replace function private.easter(p_year integer) returns date
language plpgsql immutable set search_path = '' as $$
declare
  a int := p_year % 19; b int := p_year / 100; c int := p_year % 100; d int := b / 4; e int := b % 4;
  f int := (b + 8) / 25; g int := (b - f + 1) / 3; h int := (19 * a + b - d - g + 15) % 30;
  i int := c / 4; k int := c % 4; l int := (32 + 2 * e + 2 * i - h - k) % 7; m int := (a + 11 * h + 22 * l) / 451;
begin
  return make_date(p_year, (h + l - 7 * m + 114) / 31, ((h + l - 7 * m + 114) % 31) + 1);
end $$;

-- Gesetzliche Feiertage in Bayern (Mariä Himmelfahrt gilt in allen Studio-Orten). Gleiche Liste wie app/src/lib/holidays.ts
create or replace function public.holiday_name(p_day date) returns text
language plpgsql immutable set search_path = '' as $$
declare
  e date := private.easter(extract(year from p_day)::int);
  md text := to_char(p_day, 'MM-DD');
begin
  return case
    when md = '01-01' then 'Neujahr'
    when md = '01-06' then 'Heilige Drei Könige'
    when p_day = e - 2 then 'Karfreitag'
    when p_day = e + 1 then 'Ostermontag'
    when md = '05-01' then 'Tag der Arbeit'
    when p_day = e + 39 then 'Christi Himmelfahrt'
    when p_day = e + 50 then 'Pfingstmontag'
    when p_day = e + 60 then 'Fronleichnam'
    when md = '08-15' then 'Mariä Himmelfahrt'
    when md = '10-03' then 'Tag der Deutschen Einheit'
    when md = '11-01' then 'Allerheiligen'
    when md = '12-25' then '1. Weihnachtstag'
    when md = '12-26' then '2. Weihnachtstag'
  end;
end $$;
grant execute on function public.holiday_name(date) to authenticated, service_role;

-- Urlaubstage: Feiertage zählen nicht
create or replace function private.vacation_days(p_from date, p_to date) returns setof date
language sql immutable set search_path = '' as $$
  select d::date from generate_series(p_from, p_to, interval '1 day') d
  where (p_from = p_to or extract(isodow from d) < 6) and public.holiday_name(d::date) is null
$$;

-- Tagesauswertung: Urlaub/Krank an Feiertagen ohne Gutschrift (Soll ist dort 0)
create or replace function public.work_day_summary(p_user uuid, p_from date, p_to date)
returns table (
  day                       date,
  planned_minutes           integer,  -- geplante Arbeitsschichten
  worked_minutes            integer,  -- angerechnete Arbeitszeit (nach Kappung und Pausen)
  break_minutes             integer,  -- abgezogene Pausen
  credit_minutes            integer,  -- Gutschrift Krank / Schule / Urlaub (Frei: 0; Krank höchstens 6,5 Std. inkl. Arbeit)
  absence                   public.shift_type,
  late_minutes              integer,  -- Verspätung über der Toleranz
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_session              boolean   -- noch eingestempelt bzw. Ausstempeln fehlt
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_settings public.rule_settings;
  v_day      date;
  v_from_ts  timestamptz;
  v_to_ts    timestamptz;
  ev         record;
  v_shift    public.shifts;
  v_in       timestamptz;
  v_break    timestamptz;
  v_breaks   integer;
  v_start    timestamptz;
  v_end      timestamptz;
  v_prev_end timestamptz;
  v_minutes  integer;
  v_presence integer;
  v_recorded integer;
  v_gaps     integer;
  v_extra    integer;
  v_started  uuid[];
  v_daily    numeric;
  v_school   integer;
  v_absent   integer;
  v_sick     boolean;
begin
  -- eigene Daten, Leitung/Admin oder System (Service-Role)
  if auth.uid() is not null and p_user is distinct from private.current_user_id() and not private.manages_user(p_user) then
    raise exception 'Keine Berechtigung für diese Auswertung.';
  end if;
  if p_to - p_from > 92 then
    raise exception 'Zeitraum zu lang (max. 93 Tage).';
  end if;
  select * into v_settings from public.rule_settings;
  -- Azubis: ein Abwesenheitstag = Wochenstunden ÷ 5,25; sonst bleibt v_daily leer (Dauer zählt)
  select e.weekly_target_minutes / v_settings.absence_week_days into v_daily
  from public.employment_details e join public.users u on u.id = e.user_id
  where e.user_id = p_user and u.role = 'trainee';

  for v_day in select generate_series(p_from, p_to, interval '1 day')::date loop
    v_from_ts := private.berlin_day_start(v_day);
    v_to_ts   := private.berlin_day_start(v_day + 1);
    day := v_day;
    late_minutes := 0; overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_session := false;
    v_presence := 0; v_recorded := 0; v_gaps := 0; v_prev_end := null;
    v_in := null; v_break := null; v_breaks := 0; v_started := '{}';

    select coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60), 0)::integer into planned_minutes
    from public.shifts s
    where s.user_id = p_user and s.shift_type = 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    -- Gutschrift: Schule pauschal (7 Std., für alle); sonst Azubis Tagesanteil (höchstens ein Tag),
    -- sonst Pauschale bzw. Schichtdauer. „Frei“ zählt nichts.
    select (array_agg(s.shift_type order by s.starts_at))[1],
           -- Schule: ganzer Tag pauschal 7 Std.; Teil-Tag (Schule/Prüfung + Schicht) mit der Dauer
           round(case when bool_or(s.shift_type::text = 'vocational_school' and not s.credit_by_time)
                      then v_settings.school_credit_minutes
                      else coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60)
                                      filter (where s.shift_type::text = 'vocational_school' and s.credit_by_time), 0) end)::integer,
           -- Urlaub/Krank: Azubis Tagesanteil (höchstens ein Tag), sonst Pauschale bzw. Schichtdauer
           round(case when v_daily is null
                      then least(count(*) filter (where not s.from_shift and s.shift_type::text in ('vacation', 'sick')
                                                  and not (s.shift_type::text = 'sick' and extract(isodow from v_day) >= 6)
                                                  and public.holiday_name(v_day) is null), 1)
                             * v_settings.absence_credit_minutes
                           + coalesce(sum(extract(epoch from s.ends_at - s.starts_at) / 60) filter (where s.from_shift), 0)
                      else least(coalesce(sum(s.credit_share) filter (where s.shift_type::text in ('vacation', 'sick')
                                    and not (s.shift_type::text = 'sick' and not s.from_shift and extract(isodow from v_day) >= 6)
                                    and not (not s.from_shift and public.holiday_name(v_day) is not null)), 0), 1)
                             * v_daily end)::integer,
           coalesce(bool_or(s.shift_type::text = 'sick'), false)
      into absence, v_school, v_absent, v_sick
    from public.shifts s
    where s.user_id = p_user and s.shift_type <> 'work' and s.starts_at >= v_from_ts and s.starts_at < v_to_ts;

    for ev in
      select t.event_type, t.recorded_at, t.shift_id, t.overtime_status, t.early_status
      from public.time_logs t
      where t.user_id = p_user and t.approval_status = 'approved'
        and t.recorded_at >= v_from_ts and t.recorded_at < v_to_ts
      order by t.recorded_at
    loop
      if ev.event_type = 'clock_in' then
        v_in := ev.recorded_at; v_break := null; v_breaks := 0;
        select * into v_shift from public.shifts where id = ev.shift_id;
      elsif v_in is null then
        continue;  -- Pause/Gehen ohne Kommen: ignorieren
      elsif ev.event_type = 'break_start' then
        v_break := ev.recorded_at;
      elsif ev.event_type = 'break_end' and v_break is not null then
        v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
        v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        v_break := null;
      elsif ev.event_type = 'clock_out' then
        if v_break is not null then  -- Gehen während der Pause: Pause endet mit Gehen
          v_minutes := ceil(extract(epoch from ev.recorded_at - v_break) / 60)::integer;
          v_breaks := v_breaks + greatest(v_minutes, v_settings.min_break_minutes);
        end if;

        -- Beginn (nur beim ersten Einsatz der Schicht): zu früh → Schichtbeginn;
        -- bis Toleranz zu spät → Schichtbeginn; sonst echte Zeit und Verspätung
        v_start := v_in;
        if v_shift.id is not null and not (v_shift.id = any (v_started)) then
          v_started := v_started || v_shift.id;
          if v_in <= v_shift.starts_at + make_interval(mins => v_settings.late_tolerance_minutes) then
            v_start := v_shift.starts_at;
          else
            late_minutes := late_minutes + floor(extract(epoch from v_in - v_shift.starts_at) / 60)::integer;
          end if;
        end if;

        -- Ende: nach Schichtende nur mit Freigabe
        v_end := ev.recorded_at;
        -- früher gegangen, freigegeben („wenig los“) → zählt bis Schichtende
        if v_shift.id is not null and ev.early_status = 'approved' and ev.recorded_at < v_shift.ends_at then
          v_end := v_shift.ends_at;
        end if;
        if v_shift.id is not null and ev.recorded_at > v_shift.ends_at then
          v_minutes := floor(extract(epoch from ev.recorded_at - v_shift.ends_at) / 60)::integer;
          if ev.overtime_status = 'approved' then
            overtime_approved_minutes := overtime_approved_minutes + v_minutes;
          else
            v_end := v_shift.ends_at;
            if ev.overtime_status = 'pending' then
              overtime_pending_minutes := overtime_pending_minutes + v_minutes;
            end if;
          end if;
        end if;

        if v_end > v_start then
          v_presence := v_presence + floor(extract(epoch from v_end - v_start) / 60)::integer;
          v_recorded := v_recorded + v_breaks;
          -- Lücke zwischen zwei Einsätzen (Splitschicht, Herold + Schicht …) zählt als Pause,
          -- aber nur ab 15 Min. am Stück (Ruhepause nach § 4 ArbZG)
          if v_prev_end is not null and v_start > v_prev_end then
            v_minutes := floor(extract(epoch from v_start - v_prev_end) / 60)::integer;
            if v_minutes >= v_settings.min_break_minutes then
              v_gaps := v_gaps + v_minutes;
            end if;
          end if;
          v_prev_end := v_end;
        end if;
        v_in := null; v_break := null; v_breaks := 0;
      end if;
    end loop;
    open_session := v_in is not null;

    -- Pausen: gestempelt (je mind. 15 Min.) + Lücken zwischen Einsätzen; Fehlendes zur Pflichtpause abziehen
    v_recorded := least(v_recorded, v_presence);
    v_extra := greatest(0, private.required_break(v_presence) - v_recorded - v_gaps);
    break_minutes  := v_recorded + v_extra;
    worked_minutes := greatest(0, v_presence - break_minutes);

    -- Krank (auch „Schicht + krank“): Arbeitszeit + Krank-Gutschrift höchstens 6,5 Std. am Tag;
    -- tatsächlich Gearbeitetes wird nie gekürzt
    if v_sick then
      v_absent := least(v_absent, greatest(0, v_settings.sick_max_minutes - worked_minutes));
    end if;
    credit_minutes := v_school + v_absent;
    return next;
  end loop;
end $$;

-- Statistik: Soll ohne Feiertage
drop function if exists public.team_stats(date, date);
create function public.team_stats(p_from date, p_to date)
returns table (
  user_id uuid, first_name text, last_name text, role public.user_role, home_location_id uuid,
  weekly_target_minutes integer, target_minutes integer, worked_minutes integer, credit_minutes integer,
  late_count integer, late_minutes integer, overtime_pending_minutes integer, overtime_approved_minutes integer,
  open_days integer, forgotten_count integer, early_count integer, early_minutes integer,
  sick_days integer, vacation_days integer, school_days integer, work_shifts integer,
  counted_from date   -- ab hier zählt das Soll (null = noch nie gestempelt)
)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_to   date := least(p_to, (now() at time zone 'Europe/Berlin')::date - 1);  -- bis gestern (heute läuft noch)
  v_days integer;
  v_start date;
  u      record;
  s      record;
  v_from date;
  v_end  date;
begin
  if auth.uid() is not null and not (private.is_admin() or private.is_manager()) then
    raise exception 'Statistik nur für Admins und Studioleitungen.';
  end if;
  if p_from is null or v_to < p_from then
    return;
  end if;
  if v_to - p_from > 366 then
    raise exception 'Zeitraum zu lang (höchstens ein Jahr).';
  end if;

  for u in
    select x.id, x.first_name, x.last_name, x.role, x.home_location_id, coalesce(e.weekly_target_minutes, 0) as weekly,
           e.employment_start,
           (select min((t.recorded_at at time zone 'Europe/Berlin')::date) from public.time_logs t
            where t.user_id = x.id and t.approval_status <> 'rejected') as first_stamp
    from public.users x
    left join public.employment_details e on e.user_id = x.id
    where x.is_active and not x.is_test and x.role <> 'admin' and x.time_tracking
      and (auth.uid() is null or private.manages_user(x.id))
    order by x.first_name, x.last_name
  loop
    user_id := u.id; first_name := u.first_name; last_name := u.last_name; role := u.role;
    home_location_id := u.home_location_id; weekly_target_minutes := u.weekly;
    -- Soll: Wochenstunden ÷ 5 je Werktag (Mo–Fr) ab Beginn der Zählung bis heute
    v_start := greatest(p_from, u.employment_start, u.first_stamp);
    counted_from := case when u.first_stamp is null then null else v_start end;
    select count(*) into v_days from generate_series(v_start, v_to, interval '1 day') d where extract(isodow from d) < 6 and public.holiday_name(d::date) is null;
    target_minutes := case when u.first_stamp is null then 0 else round(u.weekly / 5.0 * coalesce(v_days, 0)) end;
    worked_minutes := 0; credit_minutes := 0; late_count := 0; late_minutes := 0;
    overtime_pending_minutes := 0; overtime_approved_minutes := 0; open_days := 0;
    -- Stundenberechnung in Blöcken von 90 Tagen (work_day_summary erlaubt höchstens 93)
    v_from := p_from;
    while v_from <= v_to loop
      v_end := least(v_from + 89, v_to);
      for s in select * from public.work_day_summary(u.id, v_from, v_end) loop
        worked_minutes := worked_minutes + s.worked_minutes;
        credit_minutes := credit_minutes + s.credit_minutes;
        late_count := late_count + (s.late_minutes > 0)::int;
        late_minutes := late_minutes + s.late_minutes;
        overtime_pending_minutes := overtime_pending_minutes + s.overtime_pending_minutes;
        overtime_approved_minutes := overtime_approved_minutes + s.overtime_approved_minutes;
        open_days := open_days + (s.open_session and s.day < v_to)::int;
      end loop;
      v_from := v_end + 1;
    end loop;
    select count(*) filter (where t.source = 'auto_checkout')
      into forgotten_count
    from public.time_logs t
    where t.user_id = u.id and t.approval_status <> 'rejected'
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    -- Früher gegangen: Minusstunden = Zeit bis Schichtende, wenn nicht „bis Schichtende angerechnet“ oder „krank“
    select count(*), coalesce(sum(floor(extract(epoch from sh.ends_at - t.recorded_at) / 60)), 0)::integer
      into early_count, early_minutes
    from public.time_logs t
    join public.shifts sh on sh.id = t.shift_id
    where t.user_id = u.id and t.event_type = 'clock_out' and t.approval_status <> 'rejected'
      and t.early_status is not null and t.early_status not in ('approved', 'sick')
      and t.recorded_at < sh.ends_at
      and t.recorded_at >= private.berlin_day_start(p_from) and t.recorded_at < private.berlin_day_start(v_to + 1);
    select count(distinct sh.shift_date) filter (where sh.shift_type = 'sick'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vacation'),
           count(distinct sh.shift_date) filter (where sh.shift_type = 'vocational_school'),
           count(*) filter (where sh.shift_type = 'work')
      into sick_days, vacation_days, school_days, work_shifts
    from public.shifts sh
    where sh.user_id = u.id and sh.shift_date between p_from and v_to;
    return next;
  end loop;
end $$;

revoke execute on function public.team_stats(date, date) from public, anon;
grant execute on function public.team_stats(date, date) to authenticated, service_role;

-- Freitags-Wochenbericht: Soll ohne Feiertage
create or replace function public.weekly_report(p_from date, p_to date)
returns table (
  user_id                   uuid,
  first_name                text,
  last_name                 text,
  role                      public.user_role,
  target_minutes            integer,
  worked_minutes            integer,
  credit_minutes            integer,
  late_count                integer,
  late_minutes              integer,
  overtime_pending_minutes  integer,
  overtime_approved_minutes integer,
  open_days                 integer,
  forgotten_count           integer
)
language sql stable security definer set search_path = '' as $$
  select u.id, u.first_name, u.last_name, u.role,
         round(coalesce(e.weekly_target_minutes, 0) / 5.0 * (select count(*) from generate_series(p_from, p_to, interval '1 day') d
                where extract(isodow from d) < 6 and public.holiday_name(d::date) is null))::integer,
         coalesce(sum(s.worked_minutes), 0)::integer,
         coalesce(sum(s.credit_minutes), 0)::integer,
         (count(*) filter (where s.late_minutes > 0))::integer,
         coalesce(sum(s.late_minutes), 0)::integer,
         coalesce(sum(s.overtime_pending_minutes), 0)::integer,
         coalesce(sum(s.overtime_approved_minutes), 0)::integer,
         (count(*) filter (where s.open_session))::integer,
         (select count(*) from public.time_logs t
          where t.user_id = u.id and t.source = 'auto_checkout'
            and t.recorded_at >= private.berlin_day_start(p_from)
            and t.recorded_at < private.berlin_day_start(p_to + 1))::integer
  from public.users u
  left join public.employment_details e on e.user_id = u.id
  cross join lateral public.work_day_summary(u.id, p_from, p_to) s
  where u.is_active and not u.is_test and u.role <> 'admin' and u.time_tracking
  group by u.id, u.first_name, u.last_name, u.role, e.weekly_target_minutes
  order by u.last_name, u.first_name
$$;

-- ---------------- Push ----------------
create table if not exists public.push_subscriptions (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null references public.users (id) on delete cascade,
  endpoint   text not null unique,
  p256dh     text not null,
  auth       text not null,
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
drop policy if exists push_subscriptions_select on public.push_subscriptions;
create policy push_subscriptions_select on public.push_subscriptions for select to authenticated
  using (user_id = (select private.current_user_id()));
revoke all on public.push_subscriptions from anon, authenticated;
grant select on public.push_subscriptions to authenticated;

-- Schlüssel für Web-Push (VAPID): nur die Telegram-Funktion (Service-Role) liest/schreibt; keine Policies = kein Zugriff
create table if not exists public.push_config (
  id          integer primary key default 1 check (id = 1),
  public_key  text,
  private_key text,
  subject     text,
  updated_at  timestamptz not null default now()
);
alter table public.push_config enable row level security;
revoke all on public.push_config from anon, authenticated;

-- Öffentlicher Schlüssel fürs Handy; fehlt er, erzeugt die Funktion ihn (nächster Aufruf liefert ihn)
create or replace function public.push_public_key(p_origin text default null) returns text
language plpgsql security definer set search_path = '' as $$
declare
  v_key text;
begin
  if private.current_user_id() is null then
    raise exception 'Nicht angemeldet.';
  end if;
  select public_key into v_key from public.push_config where id = 1;
  if v_key is null then
    if p_origin ~ '^https://' then
      insert into public.push_config (id, subject) values (1, p_origin) on conflict (id) do update set subject = coalesce(public.push_config.subject, excluded.subject);
    end if;
    perform private.call_telegram(jsonb_build_object('type', 'push_init'));
  end if;
  return v_key;
end $$;

create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text) returns void
language plpgsql security definer set search_path = '' as $$
declare
  v_me uuid := private.current_user_id();
begin
  if v_me is null then
    raise exception 'Nicht angemeldet.';
  end if;
  insert into public.push_subscriptions (user_id, endpoint, p256dh, auth) values (v_me, p_endpoint, p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = v_me, p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
end $$;

create or replace function public.push_unsubscribe(p_endpoint text) returns void
language sql security definer set search_path = '' as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = private.current_user_id();
$$;

revoke execute on function public.push_public_key(text) from public, anon;
grant execute on function public.push_public_key(text) to authenticated;
revoke execute on function public.push_subscribe(text, text, text) from public, anon;
grant execute on function public.push_subscribe(text, text, text) to authenticated;
revoke execute on function public.push_unsubscribe(text) from public, anon;
grant execute on function public.push_unsubscribe(text) to authenticated;

-- Mitteilung → zusätzlich Push (nur wenn die Person Push eingeschaltet hat)
create or replace function private.notify_user(p_user uuid, p_kind text, p_title text, p_body text default null, p_ref text default null)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if p_user is null or p_user is not distinct from private.current_user_id() then
    return;
  end if;
  if p_ref is not null and exists (
       select 1 from public.notifications n
       where n.user_id = p_user and n.kind = p_kind and n.ref = p_ref and n.read_at is null) then
    return;
  end if;
  insert into public.notifications (user_id, kind, ref, title, body) values (p_user, p_kind, p_ref, p_title, p_body);
  if exists (select 1 from public.push_subscriptions ps where ps.user_id = p_user) then
    perform private.call_telegram(jsonb_build_object('type', 'push', 'user_id', p_user, 'kind', p_kind, 'title', p_title, 'body', p_body));
  end if;
  delete from public.notifications where user_id = p_user and created_at < now() - interval '90 days';
exception when others then
  raise warning 'Mitteilung fehlgeschlagen: %', sqlerrm;  -- darf nie eine Buchung verhindern
end $$;

-- =============================================================================
-- Clock-In · Schicht-Statistik nach dem Ausstempeln: 12 Std. statt 30 Min. Zeit (mehrfach ausführbar)
-- =============================================================================
-- Die App fragt die Zahlen jetzt erneut ab, wenn die Abfrage verloren ging (Neuladen, Reiterwechsel, iPhone im
-- Hintergrund). Damit das klappt, nimmt die Datenbank sie bis 12 Std. nach dem „Gehen“ an – solange danach
-- nicht wieder gestempelt wurde (es zählt immer das letzte Ausstempeln).
-- =============================================================================
create or replace function public.shift_report_submit(p_values jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := private.current_user_id();
  v_log  public.time_logs;
  v_id   uuid;
  n      integer[];
begin
  if v_user is null then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  select * into v_log from public.time_logs
  where user_id = v_user and approval_status <> 'rejected' and recorded_at > now() - interval '16 hours'
  order by recorded_at desc limit 1;
  if not found or v_log.event_type <> 'clock_out' or v_log.received_at < now() - interval '12 hours' then
    raise exception 'Die Statistik wird nach dem Ausstempeln eingetragen (bis 12 Std. danach).';
  end if;
  n := array[
    coalesce((p_values ->> 'trainings')::integer, 0), coalesce((p_values ->> 'kvs')::integer, 0),
    coalesce((p_values ->> 'pts_given')::integer, 0), coalesce((p_values ->> 'direct_contacts')::integer, 0),
    coalesce((p_values ->> 'vip_contacts')::integer, 0), coalesce((p_values ->> 'flyers')::integer, 0),
    coalesce((p_values ->> 'called_former')::integer, 0), coalesce((p_values ->> 'called_wellpass')::integer, 0),
    coalesce((p_values ->> 'called_leads')::integer, 0), coalesce((p_values ->> 'pts_booked')::integer, 0)];
  if exists (select 1 from unnest(n) x where x < 0 or x > 10000) then
    raise exception 'Bitte nur ganze Zahlen ab 0 eintragen.';
  end if;
  if (select sum(x) from unnest(n) x) = 0 then
    raise exception 'Bitte trag mindestens eine Kennzahl ein – überall 0 geht nicht.';
  end if;
  insert into public.shift_reports (user_id, location_id, time_log_id, trainings, kvs, pts_given, direct_contacts,
                                    vip_contacts, flyers, called_former, called_wellpass, called_leads, pts_booked)
  values (v_user, v_log.location_id, v_log.id, n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9], n[10])
  on conflict (time_log_id) do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Für dieses Ausstempeln ist die Statistik schon gespeichert.';
  end if;
  return v_id;
end $$;

-- =============================================================================
-- Clock-In · Fotonachweis pro Mitarbeiter (mehrfach ausführbar)
-- =============================================================================
-- Die Studioleitung (oder ein Admin) kann für eine Person festlegen: bei ALLEN Aufgaben ein Foto als Nachweis.
-- Die App verlangt dann beim Abhaken jeder Aufgabe ein Foto (zusätzlich zu einzeln markierten Aufgaben).
-- =============================================================================

alter table public.users add column if not exists photo_required boolean not null default false;

create or replace function public.set_photo_required(p_user uuid, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not (private.is_admin() or private.manages_user(p_user)) then
    raise exception 'Nur die eigene Studioleitung oder ein Admin.';
  end if;
  update public.users set photo_required = coalesce(p_on, false) where id = p_user;
end $$;

revoke execute on function public.set_photo_required(uuid, boolean) from public, anon;
grant execute on function public.set_photo_required(uuid, boolean) to authenticated;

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

-- =============================================================================
-- Clock-In · Schicht-Statistik: 4 neue Kennzahlen (mehrfach ausführbar)
-- =============================================================================
-- Ausgemachte Probetrainings, verkaufte Drinks, verkaufte Metabolic Restarts, verkaufte Trainingsbekleidung (Teile).
-- Bestehende Abgaben bleiben unverändert (neue Spalten = 0).
-- =============================================================================
alter table public.shift_reports
  add column if not exists trials_booked  integer not null default 0 check (trials_booked >= 0),
  add column if not exists drinks_sold    integer not null default 0 check (drinks_sold >= 0),
  add column if not exists metabolic_sold integer not null default 0 check (metabolic_sold >= 0),
  add column if not exists apparel_sold   integer not null default 0 check (apparel_sold >= 0);

-- „überall 0 geht nicht“ zählt die neuen Felder mit
alter table public.shift_reports drop constraint if exists shift_reports_not_all_zero;
alter table public.shift_reports add constraint shift_reports_not_all_zero check (
  trainings + kvs + pts_given + direct_contacts + vip_contacts + flyers
  + called_former + called_wellpass + called_leads + pts_booked
  + trials_booked + drinks_sold + metabolic_sold + apparel_sold > 0);

create or replace function public.shift_report_submit(p_values jsonb) returns uuid
language plpgsql security definer set search_path = '' as $$
declare
  v_user uuid := private.current_user_id();
  v_log  public.time_logs;
  v_id   uuid;
  n      integer[];
begin
  if v_user is null then
    raise exception 'Bitte im Mitarbeiter-Portal anmelden.';
  end if;
  select * into v_log from public.time_logs
  where user_id = v_user and approval_status <> 'rejected' and recorded_at > now() - interval '16 hours'
  order by recorded_at desc limit 1;
  if not found or v_log.event_type <> 'clock_out' or v_log.received_at < now() - interval '12 hours' then
    raise exception 'Die Statistik wird nach dem Ausstempeln eingetragen (bis 12 Std. danach).';
  end if;
  n := array[
    coalesce((p_values ->> 'trainings')::integer, 0), coalesce((p_values ->> 'kvs')::integer, 0),
    coalesce((p_values ->> 'pts_given')::integer, 0), coalesce((p_values ->> 'direct_contacts')::integer, 0),
    coalesce((p_values ->> 'vip_contacts')::integer, 0), coalesce((p_values ->> 'flyers')::integer, 0),
    coalesce((p_values ->> 'called_former')::integer, 0), coalesce((p_values ->> 'called_wellpass')::integer, 0),
    coalesce((p_values ->> 'called_leads')::integer, 0), coalesce((p_values ->> 'pts_booked')::integer, 0),
    coalesce((p_values ->> 'trials_booked')::integer, 0), coalesce((p_values ->> 'drinks_sold')::integer, 0),
    coalesce((p_values ->> 'metabolic_sold')::integer, 0), coalesce((p_values ->> 'apparel_sold')::integer, 0)];
  if exists (select 1 from unnest(n) x where x < 0 or x > 10000) then
    raise exception 'Bitte nur ganze Zahlen ab 0 eintragen.';
  end if;
  if (select sum(x) from unnest(n) x) = 0 then
    raise exception 'Bitte trag mindestens eine Kennzahl ein – überall 0 geht nicht.';
  end if;
  insert into public.shift_reports (user_id, location_id, time_log_id, trainings, kvs, pts_given, direct_contacts,
                                    vip_contacts, flyers, called_former, called_wellpass, called_leads, pts_booked,
                                    trials_booked, drinks_sold, metabolic_sold, apparel_sold)
  values (v_user, v_log.location_id, v_log.id, n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9], n[10],
          n[11], n[12], n[13], n[14])
  on conflict (time_log_id) do nothing
  returning id into v_id;
  if v_id is null then
    raise exception 'Für dieses Ausstempeln ist die Statistik schon gespeichert.';
  end if;
  return v_id;
end $$;

-- =============================================================================
-- Clock-In · Schicht-Statistik: Gesamtübersicht nur für Admins (mehrfach ausführbar)
-- =============================================================================
-- Jede Person sieht nur ihre eigenen Zahlen beim Ausstempeln. Alle Zahlen sehen nur Admins (Tobias, Dominik).
-- Die Studioleitung sieht die Zahlen ihres Teams nicht mehr.
-- =============================================================================
drop policy if exists shift_reports_select on public.shift_reports;
create policy shift_reports_select on public.shift_reports for select to authenticated
  using (user_id = (select private.current_user_id()) or (select private.is_admin()));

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

-- =============================================================================
-- Clock-In · „Ausgemachte Probetrainings“ war doppelt („Ausgemachte PTs“ = Probetrainings)
-- =============================================================================
-- Das Feld wird nicht mehr abgefragt. Bereits eingetragene Werte zählen zu „Ausgemachte PTs“ (Spalte bleibt, = 0).
-- (Mehrfach ausführbar.)
-- =============================================================================
update public.shift_reports set pts_booked = pts_booked + trials_booked, trials_booked = 0 where trials_booked > 0;

-- =============================================================================
-- Clock-In · Blitzi: 138 Items (Frisuren, „Keine Kappe“, Blitzi-Farben)
-- =============================================================================
-- (Mehrfach ausführbar.)
-- =============================================================================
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

-- =============================================================================
-- Clock-In · Blitzi-Prestige: beim ersten Mal 3 Items, danach 1
-- =============================================================================
-- (Mehrfach ausführbar.)
-- =============================================================================
drop function if exists public.blitzi_prestige(uuid, text, text);

create or replace function public.blitzi_prestige(p_user uuid, p_items text[], p_nickname text default null) returns jsonb
language plpgsql security definer set search_path = '' as $$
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
  if cardinality(v_prof.items) >= 138 then
    raise exception 'Alle 138 Items sind schon gesammelt.';
  end if;
  -- Beim ersten Prestige 3 Items, danach 1 (höchstens so viele, wie noch fehlen)
  v_need := least(case when v_prof.prestige = 0 then 3 else 1 end, 138 - cardinality(v_prof.items));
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
end $$;

revoke execute on function public.blitzi_prestige(uuid, text[], text) from public, anon;
grant execute on function public.blitzi_prestige(uuid, text[], text) to authenticated, service_role;

-- 20261211090000_blitzi_142_items_min_stage.sql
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

-- Blitzi: 147 Items (Vape-Papagei, Chill-Schildkröte, Bier-Schweinchen, Energy-Maus, Baby-Beagle Peter; Katze mit Zigarette)
alter table public.blitzi_profiles drop constraint if exists blitzi_profiles_prestige_check;
alter table public.blitzi_profiles add constraint blitzi_profiles_prestige_check check (prestige between 0 and 147);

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
  if cardinality(v_prof.items) >= 147 then
    raise exception 'Alle 147 Items sind schon gesammelt.';
  end if;
  -- Beim ersten Prestige 3 Items, danach 1 (höchstens so viele, wie noch fehlen)
  v_need := least(case when v_prof.prestige = 0 then 3 else 1 end, 147 - cardinality(v_prof.items));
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

-- ===== 20261217090000_blitzi_149_items.sql =====
-- Blitzi: 149 Items (Bosnien-Fahne als Item, Bosnien-Flagge als Farbe)
alter table public.blitzi_profiles drop constraint if exists blitzi_profiles_prestige_check;
alter table public.blitzi_profiles add constraint blitzi_profiles_prestige_check check (prestige between 0 and 149);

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
  if cardinality(v_prof.items) >= 149 then
    raise exception 'Alle 149 Items sind schon gesammelt.';
  end if;
  -- Beim ersten Prestige 3 Items, danach 1 (höchstens so viele, wie noch fehlen)
  v_need := least(case when v_prof.prestige = 0 then 3 else 1 end, 149 - cardinality(v_prof.items));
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


-- ===== 20261217100000_blitzi_152_items.sql =====
-- Blitzi: 152 Items (3 Läuferbrillen)
alter table public.blitzi_profiles drop constraint if exists blitzi_profiles_prestige_check;
alter table public.blitzi_profiles add constraint blitzi_profiles_prestige_check check (prestige between 0 and 152);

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
  if cardinality(v_prof.items) >= 152 then
    raise exception 'Alle 152 Items sind schon gesammelt.';
  end if;
  -- Beim ersten Prestige 3 Items, danach 1 (höchstens so viele, wie noch fehlen)
  v_need := least(case when v_prof.prestige = 0 then 3 else 1 end, 152 - cardinality(v_prof.items));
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


select '✅ Clock-In Datenbank eingerichtet' as status, count(*) as studios from public.locations;
