-- =============================================================================
-- Clock-In · Schicht-Statistik: Gesamtübersicht nur für Admins (mehrfach ausführbar)
-- =============================================================================
-- Jede Person sieht nur ihre eigenen Zahlen beim Ausstempeln. Alle Zahlen sehen nur Admins (Tobias, Dominik).
-- Die Studioleitung sieht die Zahlen ihres Teams nicht mehr.
-- =============================================================================
drop policy if exists shift_reports_select on public.shift_reports;
create policy shift_reports_select on public.shift_reports for select to authenticated
  using (user_id = (select private.current_user_id()) or (select private.is_admin()));
