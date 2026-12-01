// Stempeln am Handy: QR-Code am Tablet scannen → Kommen / Pause / Gehen.
// Der Server prüft: eigenes registriertes Handy, frischer QR-Code, gleiches WLAN wie das Tablet.
import { useCallback, useEffect, useRef, useState } from "react";
import { ACTIONS, ACTION_ICON, GREETING } from "../components/actions";
import { TaskReminder } from "../components/TaskReminder";
import { WeeklyPodium } from "../components/WeeklyPodium";
import { QrScanner } from "../components/QrScanner";
import { FeierabendScreen, ShiftReportForm } from "../components/ShiftReport";
import { Icon, LeadingIcon, Notice, PageHeader, Pill, Row, Section } from "../components/ui";
import { type Notice as ShiftNote, relevantShift, shiftNotice } from "../lib/shiftInfo";
import { type EarlyReason, type StampCheck, StampError, parseToken, stamp, stampCheck } from "../lib/stamp";
import { currentState, validateAction, type WorkState } from "../lib/status";
import { portalDb } from "../lib/supabase";
import { addDays, berlinDate, berlinTime, fmtDay, fmtHM } from "../lib/dates";
import { fmtClock } from "../lib/time";
import { DEFAULT_RULES, EVENT_LABEL, type EventType, type LogEntry, type RuleSettings, type Shift, SHIFT_TYPE_LABEL, type ShiftType, studioShort } from "../lib/types";
import { parsePcToken } from "./PcUnlock";
import { parseQrLoginToken } from "../lib/qrLogin";
import type { Me } from "./PortalApp";
import { VacationRow } from "./Vacation";
import { approvers } from "../lib/approvers";
import { clearPendingReport, pendingReport, savePendingReport } from "../lib/pendingReport";
import type { Progress, ProgressMap } from "../lib/wissen";
import { loadSwapOffers } from "./SwapOffers";


type Context = { shifts: Shift[]; rules: RuleSettings };
type Phase =
  | { kind: "idle" }
  | { kind: "scan" }
  | { kind: "checking" }
  | { kind: "choose"; token: string; check: StampCheck; ctx: Context; busy?: boolean }
  // mehr als 30 Min. vor Schichtende gehen: erst nach dem Grund fragen
  | { kind: "early"; choose: Extract<Phase, { kind: "choose" }>; minutes: number; end: string; busy?: boolean }
  | { kind: "done"; event: EventType; at: string; location: string; note: ShiftNote | null; registered: boolean; pending: boolean; early?: boolean; slow?: boolean }
  // nach „Gehen“: erst Statistik, dann Feierabend-Blitzi, dann der Fertig-Screen
  | { kind: "report"; done: Extract<Phase, { kind: "done" }> }
  | { kind: "feierabend"; done: Extract<Phase, { kind: "done" }> }
  | { kind: "error"; text: string; detail?: string };

function StatusPill(props: { state: WorkState; since?: string | null }) {
  const seit = props.since ? ` seit ${fmtClock(props.since)}` : "";
  if (props.state === "in") return <Pill tone="ok">Eingestempelt{seit}</Pill>;
  if (props.state === "break") return <Pill tone="warn">In der Pause{seit}</Pill>;
  return <Pill>Nicht eingestempelt</Pill>;
}

// Schichten ±1 Tag und Regeln – vor dem Buchen laden (danach gäbe es schon die Aushilfsschicht)
async function loadContext(userId: string): Promise<Context> {
  const now = Date.now();
  const [shifts, rules] = await Promise.all([
    portalDb
      .from("shifts")
      .select("id, user_id, location_id, shift_type, starts_at, ends_at")
      .eq("user_id", userId)
      .gte("starts_at", new Date(now - 86_400_000).toISOString())
      .lte("starts_at", new Date(now + 86_400_000).toISOString()),
    portalDb.from("rule_settings").select("late_tolerance_minutes, overtime_threshold_minutes, min_break_minutes, help_shift_minutes, early_leave_minutes").maybeSingle(),
  ]);
  return { shifts: (shifts.data ?? []) as Shift[], rules: (rules.data as RuleSettings | null) ?? DEFAULT_RULES };
}

function errorPhase(e: unknown): Phase {
  return e instanceof StampError
    ? { kind: "error", text: e.message, detail: e.detail }
    : { kind: "error", text: "Keine Verbindung. Bitte Internet prüfen." };
}

// „Heute“: die nächsten eigenen Einträge im Dienstplan auf einen Blick
type Upcoming = { id: string; shift_type: ShiftType; starts_at: string; ends_at: string; location: { name: string } | null };

// Kleiner Tagesüberblick: offene Aufgaben, fällige Wissensfragen, Tauschanfragen an mich (jeweils nur, wenn > 0)
function useTodayCounts(meId: string) {
  const [counts, setCounts] = useState<{ tasks: number | null; wissen: number; swaps: number }>({ tasks: null, wissen: 0, swaps: 0 });
  useEffect(() => {
    let alive = true;
    void (async () => {
      const [tasks, wissen, swaps] = await Promise.all([
        import("../notes/reminder").then((m) => m.countOpenTasks(portalDb)).catch(() => null),
        (async () => {
          const { data, error } = await portalDb.from("wissen_item_progress").select("item_id, item_type, box, best_box, due_at, times_correct, times_wrong");
          if (error) return 0;
          const w = await import("../lib/wissen");
          const progress: ProgressMap = new Map(((data ?? []) as Progress[]).map((p) => [p.item_id, p]));
          return w.dueQuestions(progress).length + w.dueCards(progress).length;
        })().catch(() => 0),
        loadSwapOffers(meId).then((l) => l.length).catch(() => 0),
      ]);
      if (alive) setCounts({ tasks, wissen, swaps });
    })();
    return () => {
      alive = false;
    };
  }, [meId]);
  return counts;
}

function Today(props: { meId: string; onOpenPlan?: () => void; onOpenTasks?: () => void; onOpenWissen?: () => void; onOpenInbox?: () => void }) {
  const [list, setList] = useState<Upcoming[]>();
  const counts = useTodayCounts(props.meId);
  useEffect(() => {
    void portalDb
      .from("shifts")
      .select("id, shift_type, starts_at, ends_at, location:locations(name)")
      .eq("user_id", props.meId)
      .gte("ends_at", new Date().toISOString())
      .order("starts_at")
      .limit(2)
      .then(({ data, error }) => setList(error ? [] : ((data ?? []) as unknown as Upcoming[])));
  }, [props.meId]);
  if (!list) return null;
  const today = berlinDate();
  const label = (s: Upcoming) => {
    const day = berlinDate(s.starts_at);
    const when = day === today ? "Heute" : day === addDays(today, 1) ? "Morgen" : fmtDay(day);
    return s.shift_type === "work"
      ? `${when} · ${berlinTime(s.starts_at)}–${berlinTime(s.ends_at)}`
      : `${when} · ${SHIFT_TYPE_LABEL[s.shift_type]}`;
  };
  return (
    <Section title="Als Nächstes">
      {list.length === 0 && <Row leading={<LeadingIcon name="calendar" />} title="Keine Schicht eingetragen" subtitle="Im Dienstplan steht für dich nichts an." chevron={!!props.onOpenPlan} onClick={props.onOpenPlan} />}
      {list.map((s) => (
        <Row key={s.id} leading={<LeadingIcon name="calendar" />} title={label(s)}
          subtitle={s.shift_type === "work" ? studioShort(s.location?.name ?? "") : undefined}
          chevron={!!props.onOpenPlan} onClick={props.onOpenPlan} />
      ))}
      {counts.swaps > 0 && (
        <Row leading={<LeadingIcon name="swap" />} title={`${counts.swaps} Tauschanfrage${counts.swaps === 1 ? "" : "n"} an dich`} subtitle="Bitte zustimmen oder ablehnen"
          trailing={<Pill tone="warn">offen</Pill>} chevron={!!props.onOpenInbox} onClick={props.onOpenInbox} />
      )}
      {props.onOpenTasks && (
        <Row leading={<LeadingIcon name="tasks" />} title="Meine Aufgaben"
          subtitle={counts.tasks === null ? "Tagesaufgaben – offen, erledigt, anfragen" : counts.tasks === 0 ? "Alles erledigt 🎉" : `${counts.tasks} offen`}
          chevron onClick={props.onOpenTasks} />
      )}
      {counts.wissen > 0 && (
        <Row leading={<LeadingIcon name="book" />} title="Wissen" subtitle={`${counts.wissen} Fragen zum Wiederholen fällig`} chevron={!!props.onOpenWissen} onClick={props.onOpenWissen} />
      )}
    </Section>
  );
}

// Nur das eigene Handy stempelt (prüft auch der Server) – nicht Studio-PC oder -Tablet
const IS_PHONE = typeof navigator === "undefined" || !navigator.userAgent || /mobi|iphone|ipod/i.test(navigator.userAgent);

export function Stamp(props: { me: Me; token?: string; onTokenUsed: () => void; onOpenVacation?: () => void; onOpenTasks?: () => void; onOpenPlan?: () => void; onOpenWissen?: () => void; onOpenInbox?: () => void }) {
  const [phase, setPhase] = useState<Phase>({ kind: "idle" });
  // Offene Schicht-Statistik von vorhin? (App neu geladen, Reiter gewechselt, iPhone im Hintergrund) → wieder abfragen,
  // außer die Zahlen sind laut Datenbank schon da
  useEffect(() => {
    const p = pendingReport<Extract<Phase, { kind: "done" }>>(props.me.id);
    if (!p) return;
    let alive = true;
    void portalDb.from("shift_reports").select("id").eq("user_id", props.me.id).gte("created_at", p.at).limit(1)
      .then(({ data, error }) => {
        if (!alive) return;
        if (!error && data?.length) return clearPendingReport();
        setPhase((cur) => (cur.kind === "idle" ? { kind: "report", done: p.done } : cur));
      });
    return () => {
      alive = false;
    };
  }, [props.me.id]);
  const [status, setStatus] = useState<{ state: WorkState; since?: string }>();
  const onTokenUsed = useRef(props.onTokenUsed);
  onTokenUsed.current = props.onTokenUsed;

  const loadStatus = useCallback(async () => {
    const { data } = await portalDb
      .from("time_logs")
      .select("client_event_id, user_id, event_type, recorded_at, approval_status")
      .eq("user_id", props.me.id)
      .gte("recorded_at", new Date(Date.now() - 16 * 3_600_000).toISOString())
      .order("recorded_at");
    setStatus(currentState((data ?? []) as LogEntry[], new Date()));
  }, [props.me.id]);

  useEffect(() => {
    void loadStatus();
  }, [loadStatus]);

  const check = useCallback(async (token: string) => {
    setPhase({ kind: "checking" });
    try {
      const [result, ctx] = await Promise.all([stampCheck(token), loadContext(props.me.id)]);
      setPhase({ kind: "choose", token, check: result, ctx });
    } catch (e) {
      setPhase(errorPhase(e));
    }
  }, [props.me.id]);

  // Direkt aus der Kamera-App geöffnet: …/#/s/<code>
  useEffect(() => {
    if (!props.token) return;
    onTokenUsed.current();
    void check(props.token);
  }, [props.token, check]);

  function scanned(text: string) {
    // QR am Studio-PC (Schichtplanung freigeben, nur Studioleitung)
    const pc = parsePcToken(text);
    if (pc) {
      setPhase({ kind: "idle" });
      location.hash = `#/pc/${pc}`;
      return;
    }
    // QR in der Verwaltung an einem anderen Gerät (Anmeldung der Studioleitung)
    const login = parseQrLoginToken(text);
    if (login) {
      setPhase({ kind: "idle" });
      location.hash = `#/q/${login}`;
      return;
    }
    const token = parseToken(text);
    if (!token) return setPhase({ kind: "error", text: "Das ist kein Clock-In-Code. Bitte den QR-Code am Studio-Tablet scannen." });
    void check(token);
  }

  async function book(p: Extract<Phase, { kind: "choose" }>, event: EventType, earlyReason?: EarlyReason) {
    // Früher gehen? Dann erst fragen: wenig los (immer Minusstunden, nur Info) oder krank (Freigabe)
    if (event === "clock_out" && !earlyReason) {
      const shift = relevantShift(p.ctx.shifts, props.me.id, new Date());
      const minutes = shift ? Math.round((Date.parse(shift.ends_at) - Date.now()) / 60_000) : 0;
      if (shift && minutes > (p.ctx.rules.early_leave_minutes ?? 30)) return setPhase({ kind: "early", choose: p, minutes, end: shift.ends_at });
    }
    setPhase((prev) => (prev.kind === "early" ? { ...prev, busy: true } : { ...p, busy: true }));
    try {
      const result = await stamp(p.token, event, earlyReason);
      const at = new Date(result.recorded_at);
      const note = shiftNotice(event, relevantShift(p.ctx.shifts, props.me.id, at), at, {
        since: p.check.since ?? undefined,
        rules: p.ctx.rules,
      });
      const done = {
        kind: "done" as const, event, at: result.recorded_at, location: result.location, note,
        registered: p.check.registered, pending: !!result.pending, early: !!result.early, slow: earlyReason === "slow",
      };
      // Gehen → Statistik offen merken; jede andere Buchung (z. B. wieder Kommen) beendet eine alte offene Abfrage
      if (event === "clock_out") savePendingReport(props.me.id, result.recorded_at, done);
      else clearPendingReport();
      setPhase(event === "clock_out" ? { kind: "report", done } : done);
      void loadStatus();
    } catch (e) {
      setPhase(errorPhase(e));
    }
  }

  if (phase.kind === "scan") {
    return (
      <>
        <PageHeader title="QR-Code scannen" />
        <QrScanner onResult={scanned} />
        <button type="button" className="btn btn-outline btn-block" onClick={() => setPhase({ kind: "idle" })}>Abbrechen</button>
      </>
    );
  }

  if (phase.kind === "checking") {
    return (
      <div className="panel stamp-hero">
        <span className="stamp-hero-icon"><Icon name="wifi" size={34} /></span>
        <h2>Prüfe …</h2>
        <p className="muted">Handy, QR-Code und Studio-WLAN</p>
      </div>
    );
  }

  if (phase.kind === "early") {
    const p = phase.choose;
    return (
      <>
        <PageHeader title="Früher gehen?" subtitle={phase.end ? `Schicht bis ${fmtClock(phase.end)} Uhr` : undefined} />
        <div className="panel stamp-hero">
          <span className="stamp-hero-icon"><Icon name="clock" size={34} /></span>
          <h2>{phase.minutes ? `${fmtHM(phase.minutes)} Std. vor Schichtende` : "Warum gehst du früher?"}</h2>
          <p className="muted">Warum gehst du früher? Bei „wenig los“ zählt die fehlende Zeit als Minusstunden. Bei „krank“ entscheiden {approvers()}.</p>
          <div className="early-actions">
            <button type="button" className="btn btn-outline btn-block btn-lg" disabled={phase.busy} onClick={() => void book(p, "clock_out", "slow")}>
              📉 Wenig los / weniger Trainings
            </button>
            <button type="button" className="btn btn-outline btn-block btn-lg" disabled={phase.busy} onClick={() => void book(p, "clock_out", "sick")}>
              🤒 Ich bin krank
            </button>
          </div>
        </div>
        <button type="button" className="btn btn-plain btn-block" disabled={phase.busy} onClick={() => setPhase(p)}>Zurück</button>
      </>
    );
  }

  if (phase.kind === "choose") {
    const { check: c } = phase;
    return (
      <>
        <PageHeader title={studioShort(c.location)} subtitle={<StatusPill state={c.state} since={c.since} />} />
        {c.registered && (
          <Notice tone="ok">Dieses Handy ist jetzt dein Stempel-Handy. Stempeln geht ab sofort nur noch damit.</Notice>
        )}
        {c.unverified && (
          <Notice tone="warn">
            Dieses Handy bzw. dieser Browser ist für dich noch nicht freigegeben. Du kannst trotzdem stempeln –
            die Buchung zählt, sobald {approvers()} sie freigeben. Tipp: immer in der Clock-In-App über
            „Stempeln → Scannen“ stempeln.
          </Notice>
        )}
        <div className="stamp-actions">
          {ACTIONS.map((a) => {
            const blocked = validateAction(c.state, c.since ?? undefined, a);
            return (
              <button
                key={a}
                type="button"
                className={`action action-${a}`}
                disabled={!!blocked || phase.busy}
                title={blocked ?? undefined}
                onClick={() => void book(phase, a)}
              >
                <Icon name={ACTION_ICON[a]} stroke={2.2} />
                {EVENT_LABEL[a]}
              </button>
            );
          })}
        </div>
        <button type="button" className="btn btn-outline btn-block" onClick={() => setPhase({ kind: "idle" })}>Abbrechen</button>
      </>
    );
  }

  if (phase.kind === "report") {
    const done = phase.done;
    return <ShiftReportForm db={portalDb} firstName={props.me.first_name} onSaved={() => (clearPendingReport(), setPhase({ kind: "feierabend", done }))} />;
  }

  if (phase.kind === "feierabend") {
    const done = phase.done;
    return <FeierabendScreen db={portalDb} onDone={() => setPhase(done)} />;
  }

  if (phase.kind === "done") {
    return (
      <div className="panel stamp-done">
        <span className={`result-icon action-${phase.event}`} aria-hidden="true"><Icon name="check" stroke={3} /></span>
        <h2>{GREETING[phase.event](props.me.first_name)}</h2>
        <p className="result-line">
          {EVENT_LABEL[phase.event]} · {fmtClock(phase.at)} Uhr · {studioShort(phase.location)}
        </p>
        {phase.note && <Notice tone={phase.note.tone}>{phase.note.text}</Notice>}
        {phase.registered && <Notice tone="ok">Dieses Handy ist jetzt dein Stempel-Handy.</Notice>}
        {phase.pending && (
          <Notice tone="warn">Gespeichert – wartet auf Freigabe durch {approvers()} (anderes Handy/Browser).</Notice>
        )}
        {phase.slow && !phase.early && (
          <Notice tone="info">Früher gegangen (wenig los) – die fehlende Zeit bis Schichtende zählt als Minusstunden.</Notice>
        )}
        {phase.early && (
          <Notice tone="warn">Früher gegangen – {approvers()} entscheiden, wie die restliche Zeit zählt. Gute Besserung, falls du krank bist!</Notice>
        )}
        {phase.event === "clock_in" && <WeeklyPodium db={portalDb} userKey={props.me.id} />}
        {(phase.event === "clock_in" || phase.event === "break_start") && props.onOpenTasks && props.me.role !== "admin" && (
          <TaskReminder db={portalDb} reason={phase.event === "break_start" ? "break" : "clock_in"} onOpen={props.onOpenTasks} />
        )}
        <button type="button" className="btn btn-primary btn-block" onClick={() => setPhase({ kind: "idle" })}>Fertig</button>
      </div>
    );
  }

  return (
    <>
      <PageHeader title="Stempeln" subtitle={status && <StatusPill state={status.state} since={status.since} />} />
      {phase.kind === "error" && (
        <Notice tone="error">
          {phase.text}
          {phase.detail && <span className="error-detail">Netz: {phase.detail}</span>}
        </Notice>
      )}
      <div className="panel stamp-hero">
        <span className="stamp-hero-icon"><Icon name="qr" size={34} /></span>
        <h2>QR-Code am Tablet oder PC scannen</h2>
        {IS_PHONE ? (
          <>
            <p className="muted">Kommen, Pause und Gehen – im Studio direkt am Tablet oder PC.</p>
            <button type="button" className="btn btn-primary btn-block btn-lg" onClick={() => setPhase({ kind: "scan" })}>
              <Icon name="qr" size={20} /> {phase.kind === "error" ? "Erneut scannen" : "Scannen"}
            </button>
          </>
        ) : (
          <Notice tone="warn">Stempeln geht nur mit deinem eigenen Handy – nicht am PC oder Tablet.</Notice>
        )}
      </div>
      <Today meId={props.me.id} onOpenPlan={props.onOpenPlan} onOpenTasks={props.onOpenTasks} onOpenWissen={props.onOpenWissen} onOpenInbox={props.onOpenInbox} />
      <VacationRow meId={props.me.id} onOpen={props.onOpenVacation} />
      <Section title="So geht's" footer={`Kein Handy dabei oder Probleme? Bitte ${approvers()} anrufen.`}>
        <Row leading={<LeadingIcon name="wifi" />} title="Mit dem Studio-WLAN verbinden" subtitle="Mobile Daten am besten ausschalten" />
        <Row leading={<LeadingIcon name="qr" />} title="QR-Code am Tablet oder PC scannen" subtitle="Am besten hier mit „Scannen“ – dann erkennt das System dein Handy sicher" />
        <Row leading={<LeadingIcon name="checkCircle" />} title="Kommen, Pause oder Gehen wählen" />
      </Section>
    </>
  );
}
