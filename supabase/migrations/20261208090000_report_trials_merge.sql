-- =============================================================================
-- Clock-In · „Ausgemachte Probetrainings“ war doppelt („Ausgemachte PTs“ = Probetrainings)
-- =============================================================================
-- Das Feld wird nicht mehr abgefragt. Bereits eingetragene Werte zählen zu „Ausgemachte PTs“ (Spalte bleibt, = 0).
-- (Mehrfach ausführbar.)
-- =============================================================================
update public.shift_reports set pts_booked = pts_booked + trials_booked, trials_booked = 0 where trials_booked > 0;
