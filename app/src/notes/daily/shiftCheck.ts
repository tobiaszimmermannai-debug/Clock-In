// Schicht-Prüfung der Tagesaufgaben (alle 30 Minuten vom Server "aufgaben" aufgerufen). Reine Berechnung, keine Abfragen.
// * s30 – 30 Min. nach Schichtbeginn weniger als 3 Tagesaufgaben geplant → Push an die Person
// * s3h – 3 Std. nach Schichtbeginn weniger als 3 geplant → Telegram an die Geschäftsführung, Push an die Studioleitung
// * end – nach Schichtende weniger als 3 erledigt → Telegram an die Geschäftsführung, Push an die Studioleitung
// „Geplant“ = alle Tagesaufgaben des Tages (selbst eingetragen – auch wenn noch nicht freigegeben – und zugewiesen).

export const MIN_TASKS = 3;
const MIN = 60_000;

export type ShiftRow = { user_id: string; location_id: string | null; starts_at: string; ends_at: string };
export type CheckKind = "s30" | "s3h" | "end";
/** Arbeitstag einer Person: erste Schicht bis letzte Schicht des Tages */
export type WorkDay = { userId: string; start: number; end: number; locationIds: string[] };

export function workDays(shifts: ShiftRow[]): WorkDay[] {
  const by = new Map<string, WorkDay>();
  for (const s of shifts) {
    const start = Date.parse(s.starts_at);
    const end = Date.parse(s.ends_at);
    if (!Number.isFinite(start) || !Number.isFinite(end)) continue;
    const d = by.get(s.user_id) ?? { userId: s.user_id, start, end, locationIds: [] };
    d.start = Math.min(d.start, start);
    d.end = Math.max(d.end, end);
    if (s.location_id && !d.locationIds.includes(s.location_id)) d.locationIds.push(s.location_id);
    by.set(s.user_id, d);
  }
  return [...by.values()];
}

/** Welche Prüfung ist gerade dran? (höchstens eine je Person und Lauf; doppelt verhindert das Protokoll) */
export function dueCheck(day: WorkDay, now: number): CheckKind | null {
  if (now >= day.end) return now < day.end + 6 * 60 * MIN ? "end" : null;
  if (now >= day.start + 180 * MIN) return "s3h";
  if (now >= day.start + 30 * MIN) return "s30";
  return null;
}

/** Muss gemeldet werden? */
export const needsAlert = (kind: CheckKind, planned: number, done: number) =>
  kind === "end" ? done < MIN_TASKS : planned < MIN_TASKS;

export const EMPLOYEE_PUSH = { title: "Tägliche Aufgaben", body: "Bitte denk an die täglichen Aufgaben :)" };

export function alertText(kind: Exclude<CheckKind, "s30">, who: { name: string; studio: string; planned: number; done: number }): string {
  return kind === "s3h"
    ? `⏰ ${who.name} (${who.studio}): 3 Std. nach Schichtbeginn erst ${who.planned} von ${MIN_TASKS} Tagesaufgaben geplant.`
    : `📋 ${who.name} (${who.studio}) hat heute nur ${who.done} von ${MIN_TASKS} Tagesaufgaben erledigt (${who.planned} geplant).`;
}
