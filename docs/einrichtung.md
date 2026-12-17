# Einrichtung im Browser (ohne Terminal)

Dauer ca. 20 Minuten. Platzhalter in `<…>` ersetzen.
Die Dateien liegen auf GitHub unter `supabase/` – Datei öffnen → Button **„Copy raw file“**.

---

## Teil A – Supabase-Projekt anlegen
1. [supabase.com/dashboard](https://supabase.com/dashboard) → anmelden → **New project**
2. Name: `clock-in` · Datenbank-Passwort: **Generate** → im Passwort-Manager speichern
3. Region: **Central EU (Frankfurt)** (DSGVO) · Plan: **Free** → **Create new project**
4. ~2 Minuten warten.

`<REF>` = Projekt-ID, steht in der Adresszeile: `supabase.com/dashboard/project/<REF>`

> Free Tier pausiert nur nach 7 Tagen ohne Nutzung – durch die täglichen Stempelungen kein Thema.

## Teil B – Datenbank-Schema einspielen
1. Links **SQL Editor** → **New query**
2. Inhalt von **`supabase/setup_komplett.sql`** komplett einfügen → **Run**
3. Ergebnis: „✅ Clock-In Datenbank eingerichtet · 4“

Bei Fehler einfach erneut ausführen – das Skript räumt halbfertige Versuche selbst auf
(und bricht ab, sobald echte Stempeldaten existieren).

## Teil C – Admin-Konten anlegen (du + Dominik)
1. **Authentication → Users → Add user → Create new user**
   E-Mail + Passwort, Haken bei **Auto Confirm User**.
2. SQL Editor (pro Person einmal):
   ```sql
   insert into public.users (auth_user_id, first_name, last_name, role)
   select id, '<Vorname>', '<Nachname>', 'admin' from auth.users where email = '<E-Mail>';
   ```

## Teil D – Telegram-Function deployen
1. **Edge Functions → Deploy a new function → Via Editor**
2. Name: `telegram` → Beispielcode komplett ersetzen durch `supabase/functions/telegram/index.ts` → **Deploy**
3. In der Function → **Details/Settings** → **Verify JWT** (JWT-Prüfung) **ausschalten** → speichern.
   (Aufrufer sind Datenbank und Telegram; abgesichert über eigene Secrets.)

## Teil E – Secrets erzeugen
1. SQL Editor (`<REF>` ersetzen):
   ```sql
   select vault.create_secret(encode(extensions.gen_random_bytes(32), 'hex'), 'notify_secret');
   select vault.create_secret('https://<REF>.supabase.co/functions/v1', 'edge_functions_url');
   select
     (select decrypted_secret from vault.decrypted_secrets where name = 'notify_secret') as notify_secret,
     encode(extensions.gen_random_bytes(32), 'hex') as webhook_secret;
   ```
   Beide angezeigten Werte kopieren.
2. **Edge Functions → Secrets** → drei Einträge anlegen:

   | Name | Wert |
   |---|---|
   | `TELEGRAM_BOT_TOKEN` | Token von @BotFather |
   | `NOTIFY_SECRET` | `notify_secret` aus Schritt 1 |
   | `TELEGRAM_WEBHOOK_SECRET` | `webhook_secret` aus Schritt 1 |

## Teil F – Bot mit Supabase verbinden
Diese Adresse in den Browser eingeben (alles eine Zeile):
```
https://api.telegram.org/bot<TOKEN>/setWebhook?url=https://<REF>.supabase.co/functions/v1/telegram&secret_token=<WEBHOOK_SECRET>
```
Antwort muss `"ok":true` enthalten.

## Teil G – Euch im Bot freischalten
1. Bot in Telegram öffnen → **Start** → Bot antwortet mit deiner **Chat-ID**.
2. SQL Editor:
   ```sql
   insert into public.telegram_links (user_id, chat_id)
   select id, <CHAT_ID> from public.users where first_name = '<Vorname>' and role = 'admin';
   ```
3. Erneut `/start` senden → „✅ Verbunden als …“. Dasselbe für Dominik.

## Teil H – Test
SQL Editor – erzeugt eine Test-Freigabe-Anfrage:
```sql
insert into public.time_logs (user_id, location_id, event_type, recorded_at, source, note, approval_status)
select u.id, l.id, 'clock_in', now(), 'manual', 'Test', 'pending'
from public.users u, public.locations l
where u.first_name = '<Vorname>' and l.code = 'KRAILLING';
```
→ In Telegram kommt „📝 Nachtrag wartet auf Freigabe“ mit ✅/❌. Button drücken → Nachricht zeigt „Freigegeben von …“.
Testeintrag danach löschen: `delete from public.time_logs where note = 'Test';`

---

## Teil I – Updates einspielen (nur wenn Teil B schon lief)
**SQL Editor → New query** → nacheinander ausführen:
1. `supabase/migrations/20261006090000_consent_kiosk_accounts.sql`
2. `supabase/migrations/20261006120000_rules_engine.sql`
3. `supabase/migrations/20261006150000_portal_swaps_report.sql`
4. `supabase/migrations/20261006180000_studio_staffing.sql`
5. `supabase/migrations/20261007120000_phone_stamping.sql` (Stempeln mit Handy + Tablet statt Gesichtserkennung)
6. `supabase/migrations/20261007150000_forgotten_checkout.sql` (Ausstempeln vergessen = nur mit Freigabe)
7. `supabase/migrations/20261008090000_tablet_delete.sql` (Tablets löschen in der Verwaltung)
8. `supabase/migrations/20261008120000_acquisition_shifts.sql` (Akquise-Schichten, auch in anderen Studios)
9. `supabase/migrations/20261008150000_vacation_sick.sql` (Urlaub mit Zähler, Krank statt Schicht, Schule)
10. `supabase/migrations/20261009090000_sick_days_good_boy.sql` (Krank-Tage, „Good Boy“ am Tablet, „Noch nicht da“-Meldung)
11. `supabase/migrations/20261009120000_help_requests.sql` (Aushilfe anfragen und stellen)
12. `supabase/migrations/20261009150000_help_without_request.sql` (Aushilfe stellen auch ohne Anfrage)
13. `supabase/migrations/20261009180000_sick_documents.sql` (Krankheit: Attest / Karenztag-Zettel abhaken)
14. `supabase/migrations/20261010090000_unknown_phone.sql` (anderes Handy/Browser → Buchung zur Freigabe statt Sperre)
15. `supabase/migrations/20261010120000_vacation_allowances.sql` (Urlaubsanspruch je Jahr, Standard 20 Tage)
16. `supabase/migrations/20261011090000_school_import.sql` (Schul-Abgleich mit dem IST-Bildungspartner)
17. `supabase/migrations/20261011120000_saturday_auto_free.sql` (Samstag automatisch frei)
18. `supabase/migrations/20261012090000_herold_shifts.sql` (Schichttyp „Herold + Schicht“)
19. `supabase/migrations/20261012120000_school_7h_day_off.sql` (Schule 7 Std., „Frei“ für Vollzeitkräfte)
20. `supabase/migrations/20261012150000_monthly_report_network.sql` (Netz-Check /16, Monatsübersicht per Mail)
21. `supabase/migrations/20261013090000_pc_terminals.sql` (PC als Terminal je Studio, Stempeln nur per Handy)
22. `supabase/migrations/20261013120000_monthly_report_v2.sql` (Monatsbericht 2.0: Soll/Ist, Verspätungen, Krank)
23. `supabase/migrations/20261018090000_split_shifts.sql` (früher gehen mit Freigabe, Schule/Prüfung + Schicht, Splitschicht, Pausen)
24. `supabase/migrations/20261021090000_day_correction_any_phone.sql` (Tag korrigieren, mehrere Handys je Person)
25. `supabase/migrations/20261022090000_presence.sql` („Wer ist da?“ – Live-Überblick)
26. `supabase/migrations/20261027090000_sick_cap_sunday.sql` (Krank höchstens 6,5 Std. am Tag, Sonntag ohne Planung/Telegram)
27. `supabase/migrations/20261029090000_school_reminder.sql` (Erinnerung „Schule aktualisieren“ am ersten Montag im Monat)
28. `supabase/migrations/20261029090000_notes.sql` (Bereich „Aufgaben“: Seiten, Notizen, Aufgaben-Datenbanken, Datei-Speicher)
29. `supabase/migrations/20261030090000_notes_collab.sql` (Aufgaben: gleichzeitig bearbeiten, Kommentare, Versionsverlauf)
30. `supabase/migrations/20261031090000_notes_hardening.sql` (Aufgaben: Dateien nur für Berechtigte, weniger Datenverkehr beim Tippen)
31. `supabase/migrations/20261101090000_notes_roles_gamification.sql` (Aufgaben: Leitung sieht alles, Studio-PC, Blitzi/Serie/Rangliste)
32. `supabase/migrations/20261102090000_notes_streak_days.sql` (Aufgaben: Serie zählt nur echte Arbeitstage – Samstag ohne Schicht, Schule, Urlaub, Krank unterbrechen nie)
33. `supabase/migrations/20261103090000_notes_daily_telegram.sql` (Aufgaben: Tagesaufgaben mit Freigabe, Abwesenheiten aus dem Dienstplan, Telegram-Benachrichtigungen – danach Teil O)
34. `supabase/migrations/20261104090000_less_logs.sql` (weniger Logs: Cron alle 5 Min. 6–22 Uhr, Tablet-Scan, ein Zähler)
35. `supabase/migrations/20261104100000_time_tracking.sql` (Personen ohne Zeiterfassung, z. B. Praktikanten – danach Teil P)
36. `supabase/migrations/20261104110000_notes_checkin_gate.sql` (Aufgaben: Mitarbeiter sehen sie nur eingecheckt)
37. `supabase/migrations/20261105090000_notes_task_rules.sql` (Aufgaben: Fotonachweis und Verschieben)
38. `supabase/migrations/20261106090000_notes_assigned_visible.sql` (Aufgaben: Zugewiesenes – auch aus privaten Listen der Leitung – ist für die Person sichtbar)
39. `supabase/migrations/20261108090000_shift_wishes_pc_plan_stats.sql` (Schichtwünsche, Dienstplan am Studio-PC per QR, Ausstempel-Statistik – danach Funktion `pc-plan` deployen, Teil R)
40. `supabase/migrations/20261108100000_notes_studio_teams_prestige.sql` (Aufgaben: jedes Studio sieht nur seine Aufgaben, Aushilfen, Team-Ranking, Prestige/Items)
41. `supabase/migrations/20261109090000_shift_wish_no_times.sql` (Schichtwunsch annehmen: Leitung trägt die Zeit selbst ein, Wunsch nur als Hinweis)
42. `supabase/migrations/20261110090000_qr_login.sql` (Studioleitung meldet sich in der Verwaltung per QR-Code mit dem Stempel-Handy an – danach Funktion `qr-login` deployen)
43. `supabase/migrations/20261111090000_wissen.sql` (Reiter „Wissen“: Lernfortschritt für Lektionen, Blitzi-Karteikarten, Blitzrunde)
44. `supabase/migrations/20261111100000_notes_guest_scheduled.sql` (Aufgaben: Aushilfe zählt auch laut Dienstplan – Reiter am PC des Gaststudios schon vor dem Einstempeln)
45. `supabase/migrations/20261115090000_swap_overlap_check.sql` (Schichttausch: Überschneidung schon beim Antrag verständlich melden – danach Funktion `telegram` neu deployen)
46. `supabase/migrations/20261116090000_notes_fair_points.sql` (Aufgaben: Gutschrift behält ihr erstes Datum, Team-Wertung nur mit Anwesenden – danach Funktion `aufgaben` neu deployen)
47. `supabase/migrations/20261117090000_approver_names.sql` (Name der Freigeber einstellbar: rule_settings.approver_names)
48. `supabase/migrations/20261118090000_swap_accept_stamp_fixes.sql` (Tausch braucht Zustimmung der angefragten Person, „wenig los“ = Minusstunden ohne Freigabe, Stempel-Sicherungen, stündliche Aufgaben werden nachgeholt – danach Funktion `telegram` neu deployen)
49. `supabase/migrations/20261119090000_notifications.sql` (Mitteilungen im Portal (Glocke): Tausch, Dienstplan-Änderungen, Entscheidungen)
50. `supabase/migrations/20261120090000_vacation_requests.sql` (Urlaubsantrag: Mitarbeiter → Studioleitung → Freigeber (rule_settings.vacation_approver_user_id, sonst Admin „Domi…“) – danach Funktion `telegram` neu deployen)
51. `supabase/migrations/20261121090000_wissen_fair_xp.sql` (Wissen: Punkte vergibt die Datenbank (keine Punkte für falsche Antworten und reines Wiederholen), Gesamt-XP für das Level)
52. `supabase/migrations/20261122090000_wissen_retry.sql` (Wissen: erst falsch, dann richtig = gelernt (keine sofortige Wiederholung); repariert bestehende Lernstände)
53. `supabase/migrations/20261123090000_wissen_fix_level_due.sql` (Wissen einmalig korrigieren: Level aus fairen Punkten neu berechnen, gelernte Fragen verteilt wiedervorlegen)
54. `supabase/migrations/20261124090000_notes_proof_telegram.sql` (Aufgaben: Fotonachweis per Telegram an die Empfänger mit Freigeben/Ablehnen (Ablehnen = morgen wieder mit Foto) – danach Functions `aufgaben` und `telegram` neu deployen)
55. `supabase/migrations/20261125090000_team_stats.sql` (Statistik für Admins und Studioleitungen: Stunden, Krank, Urlaub, Verspätungen, Überstunden je Person (team_stats))
56. `supabase/migrations/20261126090000_sick_weekends.sql` (Krank auch Sa/So eintragen (Kalendertage für die Krankenkasse) – am Wochenende ohne Stunden-Gutschrift)
57. `supabase/migrations/20261127090000_test_account.sql` (Testkonto (users.is_test): nicht in Statistik, Team-Wertung und Kollegenlisten)
58. `supabase/migrations/20261128090000_swap_offer_notify.sql` (Tauschanfragen: Mitteilung an Leitung, Telegram-Info, keine gegenseitige Doppel-Anfrage)
59. `supabase/migrations/20261129090000_pruef_paket.sql` (Prüf-Paket: Tausch-Ablauf/Erinnerung/Sperre, Testkonten raus aus Wochenbericht, Wissen-Studio-Wertung, health_check)
60. `supabase/migrations/20261130090000_kiosk_logout.sql` (Geräte abmelden: Admin meldet Tablets/Studio-PCs zentral ab (kiosk_logout_all, kiosk_logout_check))
61. `supabase/migrations/20261201090000_feiertage_push.sql` (Feiertage Bayern (Soll, Urlaub, Berichte) und Push-Nachrichten aufs Handy)
62. `supabase/migrations/20261202090000_report_window.sql` (Schicht-Statistik bis 12 Std. nach dem Ausstempeln speicherbar)
63. `supabase/migrations/20261203090000_photo_required.sql` (Fotonachweis bei allen Aufgaben pro Mitarbeiter (users.photo_required, set_photo_required))
64. `supabase/migrations/20261204090000_shift_tasks_check.sql` (Alle 30 Min.: Push nach 30 Min., Meldung nach 3 Std. und nach Schichtende (weniger als 3 Tagesaufgaben))
65. `supabase/migrations/20261205090000_report_sales.sql` (4 neue Kennzahlen beim Ausstempeln: Probetrainings, Drinks, Metabolic Restarts, Trainingsbekleidung)
66. `supabase/migrations/20261206090000_report_admin_only.sql` (Ausstempel-Zahlen: jeder sieht nur die eigenen, alle sehen nur Tobias und Dominik)
67. `supabase/migrations/20261207090000_herold_auto.sql` (Studioleitung bekommt die festen Herold-Termine automatisch; wer keine Studioleitung mehr ist, verliert die künftigen)
68. `supabase/migrations/20261208090000_report_trials_merge.sql` (Doppeltes Feld entfernt; eingetragene Probetrainings zählen zu Ausgemachte PTs)
69. `supabase/migrations/20261209100000_blitzi_138_items.sql` (Blitzi: 138 Items – 20 Frisuren, „Keine Kappe“, 17 Blitzi-Farben, Haustiere unbegrenzt)
70. `supabase/migrations/20261210090000_blitzi_first_prestige_3_items.sql` (Blitzi-Prestige: beim ersten Mal 3 Items wählen, danach 1)
71. `supabase/migrations/20261211090000_blitzi_142_items_min_stage.sql` (Blitzi: 142 Items, optionale Mindest-Stufe)
72. `supabase/migrations/20261212090000_blitzi_147_items.sql` (Blitzi: 147 Items – 5 neue Haustiere mit Klick-Animation)
73. `supabase/migrations/20261212100000_auto_reject_12h.sql` (Überstunden / früher gegangen: nach 12 Std. ohne Entscheidung automatisch abgelehnt)
74. `supabase/migrations/20261216090000_trainee_studio_lead.sql` (Azubis können Studioleitung sein – Dienstplan schreiben, Azubi-Stunden bleiben)
75. `supabase/migrations/20261216100000_shift_reminder_24h.sql` (Push-Erinnerung 24 Std. vor Schichtbeginn)
76. `supabase/migrations/20261216110000_short_notice_plan_change.sql` (Kurzfristige Planänderung < 24 Std.: immer eigene Mitteilung + Push)
77. `supabase/migrations/20261217090000_blitzi_149_items.sql` (Blitzi: 149 Items – Bosnien-Fahne + Bosnien-Flagge)
78. `supabase/migrations/20261217100000_blitzi_152_items.sql` (Blitzi: 152 Items – 3 Läuferbrillen)

Danach `select jobname, schedule from cron.job;` → Zeilen `clockin-hourly` (Auto-Checkout, 18-Uhr-Abfrage,
Wochenbericht) und `clockin-staffing` (Studio besetzt?). Fehlen sie: **Integrations → Cron** aktivieren und
Datei 2 und 4 erneut ausführen.
Die Funktion `telegram` mit dem neuen Code neu deployen (Teil D).
(Bei Neuinstallation ist alles bereits in `setup_komplett.sql` enthalten.)

## Teil J – Funktion `account-admin` (Tablet-Konten und Mitarbeiter-Zugänge)
1. **Edge Functions → Deploy a new function → Via Editor**
2. Name: `account-admin` → Code aus `supabase/functions/account-admin/index.ts` → **Deploy**
3. **Verify JWT bleibt AN** (Standard) – nur angemeldete Admins mit 2FA dürfen sie nutzen.

## Teil K – App online stellen (Vercel, kostenlos)
1. [vercel.com](https://vercel.com) → **Sign up with GitHub**
2. **Add New → Project** → Repository `Clock-In` importieren (Zugriff erlauben)
3. **Root Directory:** `app` (Edit) · Framework: Vite (wird erkannt)
4. **Environment Variables:**

   | Name | Wert |
   |---|---|
   | `VITE_SUPABASE_URL` | `https://<REF>.supabase.co` |
   | `VITE_SUPABASE_ANON_KEY` | Supabase → Project Settings → API Keys → **anon / publishable** (öffentlicher Schlüssel) |

5. **Deploy** → Adresse z. B. `clock-in-xyz.vercel.app`. Jede Änderung im Repository wird automatisch neu veröffentlicht.

## Teil L – Tablets einrichten
1. Am Handy/PC `https://<deine-vercel-adresse>/#/admin` öffnen → anmelden → 2FA einrichten.
2. **Tablets → Neues Tablet**: Name, Benutzername (z. B. `krailling`), Studio → Passwort notieren.
3. Am Tablet in Chrome die Vercel-Adresse öffnen → Menü → **Zum Startbildschirm hinzufügen**.
4. App öffnen → Benutzername + Passwort → das Tablet zeigt Uhr und QR-Code.
   Das Tablet muss im **Studio-WLAN** sein (nicht über mobile Daten).
5. Android: **Bildschirm fixieren** aktivieren (Einstellungen → Sicherheit), damit niemand die App verlässt.

## Teil M – Mitarbeiter aufs Handy
1. Verwaltung → **Team** → Person antippen → **Zugang anlegen** → Benutzername (Vorschlag `vorname.nachname`) + Startpasswort weitergeben.
2. Mitarbeiter öffnet `https://<deine-vercel-adresse>/#/portal` → anmelden → Menü → **Zum Startbildschirm hinzufügen**.
3. Erstes Stempeln: im Studio-WLAN **Stempeln → Scannen** → QR-Code am Tablet. Dieses Handy wird dabei
   automatisch als Stempel-Handy registriert (ihr bekommt eine Telegram-Meldung).
4. Im Portal außerdem: Stunden (Soll/Ist), Dienstplan aller Studios, Schichttausch, Passwort ändern.

---

## Teil N – Aufgaben am Studio-PC
Der PC im Studio zeigt die Aufgaben aller Mitarbeiter (das Tablet bleibt reines Stempelgerät):
1. Am PC die App öffnen → **„PC im Studio als Terminal“** → mit dem eigenen Zugang anmelden, Studio wählen → anfragen.
2. Tobias oder Dominik geben frei (Telegram oder Einstellungen).
3. Der PC zeigt danach **Aufgaben** (und bei Bedarf den Stempel-QR). Jeder tippt auf seinen Namen („Wer bist du?“);
   nach 10 Minuten ohne Eingabe fragt der PC wieder. Private Seiten erscheinen am PC nie.

## Teil O – Aufgaben per Telegram (Tagesaufgaben, Freigaben, Tagesreminder)
Neue Tagesaufgaben der Leitung gehen sofort an die anderen Empfänger; Tagesaufgaben, die Mitarbeiter selbst
eintragen, warten auf Freigabe (Knöpfe in Telegram oder Team-Übersicht). Mo–Fr um 6, 14 und 20 Uhr kommt der
Tagesreminder; wer laut Dienstplan krank, in der Schule oder im Urlaub ist, steht mit „-“ drin.
Gesendet wird über denselben Bot wie die Stempeluhr (Klicks auf die Aufgaben-Knöpfe reicht `telegram` weiter).
1. Function `telegram` mit dem neuen Code neu deployen (Teil D) – sie kennt jetzt die Aufgaben-Knöpfe.
2. **Edge Functions → Deploy a new function → Via Editor**, Name `aufgaben`, Code komplett ersetzen durch
   `supabase/functions/aufgaben/index.ts` → **Deploy** → **Verify JWT ausschalten** (wie bei `telegram`).
3. **Edge Functions → Secrets** (gelten für alle Functions; `NOTIFY_SECRET` und `TELEGRAM_BOT_TOKEN` gibt es schon):
   | Name | Wert |
   | --- | --- |
   | `AUFGABEN_EMPFAENGER` | `[{"id":123456789,"kz":"TZ","name":"Tobias"},{"id":…,"kz":"DO","name":"Dominik"}]` (Telegram-ID über @userinfobot) |
   | `AUFGABEN_APP_URL` | `https://<eure-clockin-adresse>/#/admin/aufgabe/{id}` |
   | `AUFGABEN_TELEGRAM_AUS` | `1` = alle automatischen Nachrichten aus (zum Abschalten; sonst weglassen) |
   | optional `AUFGABEN_STUNDE_FRUEH` / `_MITTAG` / `_ABEND` | Berliner Stunde, Standard 6 / 14 / 20 |
   Jeder Empfänger muss den Stempeluhr-Bot schon einmal gestartet haben (Admins haben das).
4. Hübscher Name: in Telegram @BotFather → `/setname` (Anzeigename), `/setuserpic` (Bild), `/setdescription`.
   Token und Webhook bleiben gleich. **Niemals** setWebhook/deleteWebhook mit dem Token aufrufen.
5. **Trockenlauf** (sendet nichts): Edge Functions → `aufgaben` → **Test** → POST, Header `x-notify-secret` =
   `NOTIFY_SECRET`, Body `{"action":"reminder","kind":"frueh"}` → zeigt den Text. Mit `"dryRun": false` wird wirklich gesendet.
6. Prüfen: `select jobname from cron.job;` → Zeile `aufgaben-hourly` (stündlich; die Function sendet nur Mo–Fr zur Berliner Stunde).

## Teil P – Praktikanten ohne Stempeln (z. B. Dolly)
1. Verwaltung → Team → Personen → **Neue Person** (Vorname, Nachname, Studio) anlegen.
2. Person öffnen → **Zeiterfassung (Stempeln)** ausschalten → sie kann nicht stempeln, bekommt keine
   „nicht eingestempelt“-Meldung, keine 18-Uhr-Abfrage und erscheint nicht im Wochenbericht.
3. **Zugang anlegen** → Benutzername/Passwort weitergeben. Im Portal sieht sie nur Dienstplan, Aufgaben und Konto –
   ihre Aufgaben immer (auch ohne Einchecken).

## Teil Q – Studio-Dashboard (Aufgaben am PC im Studio)
- **PC im Studio:** `https://<eure-clockin-adresse>/#/kiosk/pc` öffnen → mit eigenem Zugang anmelden, Studio wählen →
  anfragen → Tobias/Dominik geben frei. Danach zeigt der PC dauerhaft das Studio-Dashboard (Reiter Team,
  Studioleitung, je Mitarbeiter). Am besten im Vollbild (F11) und ohne Bildschirmsperre.
- **Leitung am eigenen Rechner:** `https://<eure-clockin-adresse>/#/admin/aufgabe/studio` (Admin mit 2FA bzw. Studioleitung).
- Mitarbeiter sehen ihre Aufgaben nach dem Einchecken (QR-Code am Tablet) im Portal unter „Aufgaben“; am PC
  öffnet sich ihr Reiter, sobald sie eingecheckt sind.
- **Wochen- & Monatsaufgaben:** Wochenaufgaben legt die Studioleitung bzw. der Studio-PC fürs eigene Studio selbst an
  (Team-Reiter „＋ Neue Wochenaufgabe …“, optional „jede Woche“) – ohne Freigabe. Monatsaufgaben verteilen nur
  Tobias & Dominik (Seite „Wochen & Monat“ → Monat → „Aufgabe verteilen“).
- **Punkte & Level:** 1 Punkt je erledigter Aufgabe, höchstens 3 pro Person und Tag (Wochenranking, Telegram).
  Blitzi steigt höchstens eine Stufe pro Tag (ab der ersten erledigten Aufgabe des Tages, solange die Serie hält).
- **Jede Aufgabe als Tagesaufgabe:** 📌 an der Aufgabe (in Listen oder in der geöffneten Aufgabe) → „Für mich“
  bzw. (Leitung) für eine andere Person. Im Fenster „Aufgabe anpinnen“ lassen sich alle offenen Aufgaben durchsuchen.
- **Am PC anlegen/anpinnen:** im Reiter der Person „＋ Neue Aufgabe …“ oder bei „Aufgabe anpinnen“ direkt eintippen
  (bis zu 3 auf einmal). Die Aufgaben landen in der Team-Liste „Aufgaben <Studio>“ (legt die App selbst an);
  vom PC/Mitarbeitern angepinnte Tagesaufgaben warten wie gewohnt auf Freigabe.

## Teil R – Wünsche, Dienstplan am PC, Ranking, Statistik
- **Funktion `pc-plan`** deployen (Edge Functions → Deploy new function → Name `pc-plan`, Code aus
  `supabase/functions/pc-plan/index.ts`, „Verify JWT“ **an**). Danach `aufgaben` neu deployen (Team-Ranking).
- **Schichtwünsche:** Mitarbeiter wählen im Portal (Dienstplan → „Schichtwunsch“) Tag, Studio und früh/mittel/spät
  (bis 8 Wochen im Voraus). Die Studioleitung sieht offene Wünsche im Dienstplan: „Eintragen“ öffnet das normale Eintragen-Fenster
  (Zeit legt sie selbst fest, der Wunsch steht nur als Hinweis dabei) oder sie lehnt ab. Keine Benachrichtigung an Tobias/Dominik. Schichtzeiten stehen in der Tabelle `shift_slots`.
- **Dienstplan am Studio-PC:** Reiter „Dienstplan“ zeigt alle Studios (nur lesen). Zum Planen: „Planung freigeben“ →
  QR mit dem registrierten Stempel-Handy der Studioleitung scannen. Bearbeiten nur fürs Heimatstudio;
  nach 5 Min. ohne Eingabe wieder gesperrt. Die Studioleitung braucht dafür ein registriertes Stempel-Handy.
- **Ranking:** Team-Wertung = Wochenpunkte aller ÷ Personen je Studio (Reiter „Ranking“, rechts live, Podium Montag).
- **Prestige:** Auf Stufe 30 ein Item aus 100 wählen, Blitzi startet bei 1; beim ersten Mal Spitzname.
- **Wissen:** Reiter „Wissen“ im Portal – Lernpfad mit 14 Lektionen (220 Fragen aus dem QM-Handbuch), Blitzi-Karteikarten
  (Einarbeitung Woche 1–6), Blitzrunde (60 s), Wiederholung nach Leitner, Serie und Tagesziel (30 XP). Inhalte liegen in
  `app/src/content/wissen/` (neue Fragen mit neuen IDs ergänzen, bestehende IDs nie ändern) – Themen (Kapitel) stehen in `topics.json`, eine Unit gehört über `topicId` zu einem Thema (ohne Angabe: Einarbeitung), Übersicht: `docs/wissen-fragen-und-loesungen.md`.
- **Studioleitung plant am Handy:** Im Mitarbeiter-Portal → Dienstplan → „Planen“ – normale Anmeldung, ohne QR-Code und ohne
  Timer. QR-Code und automatisches Sperren nach 5 Min. gibt es nur am Studio-PC. In der Verwaltung (`#/admin`) meldet sich die
  Studioleitung mit Passwort an (QR-Code mit dem Stempel-Handy optional, Funktion `qr-login`).
- **Tagesaufgaben nach dem Einchecken:** Nach „Kommen“ (und einmal am Tag beim Öffnen) zeigt Clock-In die 3 Plätze
  für Tagesaufgaben. Wer schon etwas im Kopf hat, tippt es ein → „Anfragen“: Die Aufgabe landet in der Team-Liste des
  Studios, die Studioleitung bekommt die Freigabe per Telegram. Leitungen tragen direkt ein. Kurze Anleitung ist eingebaut.
- **Statistik:** Nach „Gehen“ trägt jede Person 10 Kennzahlen ein (+1 Punkt). Reiter „Statistik“: eigene Zahlen;
  Admin alle, Studioleitung ihr Heimatstudio.

## Gut zu wissen
- **2FA:** Admin-Rechte in der App gelten nur mit zweitem Faktor (Authenticator-App).
  Die Einrichtung per QR-Code kommt mit dem Admin-Login der App. Der SQL Editor ist davon nicht betroffen.
- **Telegram absichern:** Freigaben per Button laufen über euer Telegram-Konto → dort
  *Einstellungen → Datenschutz → Zweistufige Bestätigung* aktivieren.
- **Nur Freigaben, keine Einzelmeldungen:**
  `update public.telegram_links set notify_bookings = false where chat_id = <CHAT_ID>;`
- **Fehlersuche:** Edge Functions → `telegram` bzw. `account-admin` → **Logs**.
- **Regeln (änderbar in `rule_settings`):** bis 5 Min. zu spät = pünktlich · Überstunden nur nach Freigabe ·
  jede Pause mind. 15 Min., gesetzlich 30/45 Min. ab 6/9 Std. · Ausstempeln vergessen → um 23 Uhr
  automatisch zur geplanten Endzeit eingetragen, zählt aber erst nach Freigabe per Telegram · 18 Uhr Abfrage
  Krank/Schule/Urlaub (Samstag: automatisch frei, gefragt wird nur, wenn im eigenen Studio niemand eingestempelt
  hat) · Einstempeln ohne Schicht = Aushilfsschicht im Dienstplan.
- **Urlaub, Krank, Schule:** Urlaub je Tag 6,5 Std., Krank statt Schicht mit den Stunden der Schicht
  (ab Uhrzeit nur der Rest). Azubis: Urlaub/Krank je Tag Wochenstunden ÷ 5,25 (`absence_week_days`), Krank ab
  Uhrzeit anteilig. Schule für alle 7 Std. (`school_credit_minutes`).
  Krank setzt nur die Studioleitung (eigenes Studio und eigene Leute) oder ein Admin – gegen eine geplante
  Schicht oder als ganzer Tag (pauschal, Uhrzeiten zählen nicht). Urlaubsanspruch pro Jahr steht im
  Arbeitsvertrag (Team → Person); Mitarbeiter sehen ihre Urlaubstage im Portal unter Konto und Stunden.
- **Verwaltung:** Dienstplan · Team (Personen / Urlaub / Krankheit) · Zeiten (Freigaben / Stempelzeiten) ·
  Einstellungen (Tablets, Studios; nur Admin). „Krankheit“: Krankheitsfälle mit Haken „Attest da“ /
  „Karenztag-Zettel da“. „Urlaub“: je Jahr und Studio Anspruch, genommen, eingetragen, Resturlaub; Person
  antippen → Anspruch für dieses und nächstes Jahr (manuell, z. B. anteilig; Standard 20 =
  `rule_settings.default_vacation_days`).
- **Schul-Abgleich (IST):** Team → Schule. bildungspartner.ist.de → Termine → alles kopieren → einfügen →
  Vorschau (neu / geändert / entfällt / Konflikt mit Schicht; jeden Eintrag einzeln abhaken) → zweite
  Bestätigung („Ja, so übernehmen“) – erst dann wird etwas geändert. Alle 2 Wochen wiederholen.
  Importierte Schultage tragen `import_source = 'ist'` und werden beim nächsten Abgleich angepasst oder entfernt;
  von Hand eingetragene bleiben. Abgesagte Termine und reine Monatsangaben werden übersprungen.
- **Resturlaub für Mitarbeiter:** Startseite (Stempeln), Konto und Stunden – zählt runter, sobald Urlaub im
  Dienstplan eingetragen ist.
- **Stempel-Handy:** Der Schlüssel liegt im Browser-Speicher (iPhone: installierte App und Safari getrennt).
  Unbekanntes Handy/Browser → Buchung wartet auf Freigabe (📱 in Telegram / Freigaben); mit ✅ zählt sie und das
  Handy wird gemerkt. Handy einer anderen Person → gesperrt. Der QR-Code führt immer zur Hauptadresse
  (`PRODUCTION_URL` in `app/src/lib/config.ts`, eigene Domain: `VITE_PUBLIC_URL`).
- **Noch nicht da:** 5 Min. (Verspätungs-Toleranz) nach Schichtbeginn nicht eingestempelt → ⏰-Meldung per
  Telegram (je Schicht einmal, an alle mit Studio-Meldungen). Prüfung jede Minute (Job `clockin-staffing`).
- **Tablet „Good Job“:** Gehen spätestens zum Schichtende → 3 Sekunden Bild `app/public/good-job.webp`.
- **Aushilfe:** Studio fragt im Dienstplan an (Eintragen → Art „Aushilfe anfragen“); alle sehen die Anfrage unter
  „Aushilfe gesucht“. Eine andere Studioleitung tippt „Stellen“ und wählt einen eigenen Mitarbeiter – die Schicht
  steht dann im anfragenden Studio. Auch ohne Anfrage (telefonisch/WhatsApp abgesprochen): Eintragen → „Aushilfe
  stellen“ → Studio, Mitarbeiter, Zeit. Die Studioleitung plant so nur ihre eigenen Leute in fremden Studios.
- **Akquise:** zählt wie eine Schicht, aber nicht als „Studio besetzt“. Studioleitung darf eigene Leute auch
  in anderen Studios zur Akquise einplanen.
- **Herold + Schicht:** Eintragen → „Herold + Schicht“: erst Herold im Studio Krailling, danach die Schicht im
  eigenen Studio – zwei Einträge, je einmal ein- und auschecken (Krailling, dann Studio). Herold zählt wie
  Arbeitszeit, aber nicht als „Krailling besetzt“. Studioleitung trägt das für sich und ihre Leute ein.
- **Noch ohne Schicht:** Im Dienstplan stehen unter dem Tag alle eigenen Leute ohne Eintrag (gestrichelt
  markiert) – „Planen“ öffnet die Schicht-Eingabe. Vollzeitkräfte (ab 35 Std./Woche laut Personen-Daten) lassen
  sich dort mit „Frei“ auf frei setzen (zählt keine Stunden, keine 18-Uhr-Nachfrage).
- **Schule:** zählt je Tag pauschal 7 Std. – für alle, auch Azubis. Als Teil des Tages (Eintragen → „Schule/Prüfung +
  Schicht“, z. B. Nachprüfung 8–10:30 + Schicht 13–18) zählt sie mit der eingetragenen Dauer.
- **Splitschicht:** Eintragen → „Splitschicht (2 Zeiten)“ – zwei Zeiten im selben Studio, zu jedem Teil ein- und
  auschecken.
- **Früher gehen:** Wer mehr als 30 Min. vor Schichtende geht (`early_leave_minutes`), wird am Handy gefragt:
  „wenig los / weniger Trainings“ oder „krank“. Tobias/Dominik entscheiden per Telegram oder unter Zeiten →
  Freigaben: krank → ab dem Gehen „Krank statt Schicht“ (Gutschrift für den Rest), OK → zählt bis Schichtende,
  abgelehnt → nur die gearbeitete Zeit (Minusstunden).
- **Krank höchstens 6,5 Std. am Tag:** Krank und „Schicht + krank“ zählen zusammen mit der Arbeitszeit höchstens
  6,5 Std. (`rule_settings.sick_max_minutes`). Beispiel: 4 Std. gearbeitet, dann krank → 2,5 Std. Gutschrift.
  Wer schon länger gearbeitet hat, behält seine Arbeitszeit (es wird nichts gekürzt), bekommt aber keine Krank-Gutschrift.
- **Sonntag:** keine „Noch ohne Schicht“-Liste, keine 18-Uhr-Abfrage, keine Meldungen „nicht eingestempelt“ /
  „Studio nicht besetzt“ und keine einfachen Stempel-Meldungen. Freigaben (z. B. fremdes Handy) kommen weiter.
- **Dienstplan – mehrtägige Abwesenheiten:** Krank, Urlaub, Schule und Frei an aufeinanderfolgenden Tagen erscheinen
  in der Wochenansicht als ein durchgehender Balken mit ausgeschriebenem Titel (z. B. „Mia Lang · Urlaub“, bei IST-Schule
  mit Kurs), wie im Google Kalender. Geht der Block über die Woche hinaus: ◂/▸ und Zeitraum („26. Okt. – 4. Nov.“).
  Wochenenden dazwischen zählen als durchgehend. Tagesansicht und Listen zeigen den Zeitraum ebenfalls.
- **Erinnerung Schule:** am ersten Montag jedes Monats um 9 Uhr per Telegram „Tobi: Bitte Schule aktualisieren“
  (an Tobias; gibt es keinen Admin mit Vorname „Tobi…“, an alle Admins). Eintragen: Team → Schule → IST-Termine.
- **Weniger Datenverkehr (Free Plan):** Tablets pingen alle 15 Sek. (nachts und bei ausgeschaltetem Bildschirm
  jede Minute, nach einem Scan kurz alle 2 Sek. für die Begrüßung). Besetzungs-/No-Show-Prüfung alle 5 Min.,
  nur 6–22 Uhr. Seiten wie „Wer ist da?“ und Aufgaben laden nur nach, solange der Tab sichtbar ist.
- **Wer ist da? (nur Admins):** Zeiten → „Wer ist da“, alle Studios auf einer Seite. Je Studio: arbeitet (seit wann), Pause (seit
  wann, wie lange), fehlt (Schicht begonnen, nicht eingestempelt), kommt noch, gegangen, nicht gekommen, abwesend
  (krank/Urlaub/Schule/frei). Aktualisiert sich alle 30 Sek.
- **Tag korrigieren (Admin):** Zeiten → Stempelzeiten → Person → Tag antippen → Buchungen ändern, löschen
  oder ergänzen (z. B. falsche Pause) → „Tag neu speichern“. Ersetzt alle Stempelungen des Tages in einem
  Schritt (Grund Pflicht, im Änderungsprotokoll); Pausen, Schicht und Überstunden werden neu berechnet.
  Admins können ohne 7-Tage-Grenze nachtragen.
- **Mehrere Handys:** Team → Person → Stempel-Handy → „Mehrere Handys/Browser erlauben“ – die Person stempelt
  dann auch mit einem anderen Handy/Browser ohne Freigabe.
- **Pausen (§ 4 ArbZG):** über den ganzen Tag – mehr als 6 Std. → 30 Min., mehr als 9 Std. → 45 Min.
  Gestempelte Pausen und Lücken zwischen zwei Teilen (Splitschicht, Herold + Schicht) zählen mit, Lücken aber
  erst ab 15 Min. am Stück.
- **Stempeln per Handy – WLAN:** Handy und Tablet müssen im selben Adressbereich sein (IPv4 /16, z. B. 93.104.x.x),
  nicht exakt dieselbe Adresse – Anbieter wie M-net (CGNAT) geben Geräten im selben WLAN verschiedene Adressen.
- **Monatsbericht per Mail:** am 1. jedes Monats um 7 Uhr an `rule_settings.monthly_report_email`
  (gf@bsnewfitness.de). Aufbau wie in Personio/Papershift: Kennzahlen des Vormonats (Ist/Soll, Minusstunden,
  Verspätungen, Krank, Urlaub) → Auffälligkeiten (Minusstunden, ab 3× zu spät, viel krank, Schicht ohne
  Stempelung, Ausstempeln vergessen) → je Studio eine Zeile pro Mitarbeiter (Soll/Ist/Saldo, Verspätungen mit
  Ampel, Verspätungen 3 Monate, Krank Monat/Jahr, Urlaub, Resturlaub) → Wochenübersicht (Ist/Soll je KW) →
  Ausblick aktueller und kommender Monat (geplant gegen Soll). Excel-Anhang mit Übersicht, Wochen, Ausblick,
  Dienstplan und je Mitarbeiter einem Stundenzettel. Soll = Wochenstunden ÷ 7 × Kalendertage (wie im Portal).
  Versand über Resend (Secret `RESEND_API_KEY`; ohne eigene Domain muss das Resend-Konto mit der
  Empfänger-Adresse angelegt sein). Sofort testen: im Telegram-Bot `/monatsbericht`.
- **PC als zweites Terminal:** Am PC die App öffnen → „PC im Studio als Terminal“ → mit dem eigenen
  Clock-In-Zugang anmelden (wird direkt danach wieder abgemeldet) → Studio wählen → „Freigabe anfragen“.
  Tobias/Dominik bekommen die Anfrage per Telegram („✅ Ja, passt“) oder unter Einstellungen → PC-Anfragen.
  Danach zeigt der PC den QR-Code wie das Tablet (fest dem Studio zugeordnet).
- **Stempeln nur mit dem eigenen Handy:** Am Studio-PC oder -Tablet (auch per Kamera auf den Code des
  anderen Geräts) geht Stempeln nicht – Server und App prüfen, ob es ein Handy ist.
- **Schichttausch:** normal nur im eigenen Studio (Studioleitung gibt frei). Knopf „Mit anderem Studio“:
  beide Studioleitungen müssen zustimmen; ein Admin (auch per Telegram) gibt für beide frei.
- **Studio besetzt:** erste Stempelung des Tages je Studio → 🟢-Meldung; 10 Min. nach der ersten geplanten
  Schicht noch niemand da → 🔴-Warnung. Im Bot: `/kurz` = nur Wichtiges, `/alle` = jede Stempelung.
- **Wochenbericht:** freitags 19 Uhr per Telegram (Stunden, Verspätungen, Überstunden, wie oft nicht ausgestempelt,
  offene Freigaben).
- **Stempeln (Handy + Tablet):** Das Tablet zeigt einen QR-Code, der alle 30 Sek. wechselt. Gebucht wird nur, wenn
  (1) das Konto mit seinem **eigenen registrierten Handy** stempelt, (2) der QR-Code frisch ist (also vor Ort gescannt) und
  (3) Handy und Tablet im **selben Netz** sind (gleiche Internet-Adresse des Studio-WLANs).
  Ein Handy gehört genau einer Person – Kollegen können niemanden mit dem eigenen Handy einstempeln.
  Neues Handy: Verwaltung → Team → Person → **Stempel-Handy zurücksetzen**. Schutz gegen normales Mogeln, nicht gegen Hacker.
  Ohne Handy oder bei Problemen: Anruf bei Tobias oder Dominik → Nachtrag in der Verwaltung.
