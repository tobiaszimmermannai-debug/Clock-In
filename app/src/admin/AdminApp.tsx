// Verwaltung (Leitung/Admin): Anmeldung inkl. 2FA, danach Dienstplan, Team, Zeiten, Freigaben, Tablets
import { type FormEvent, type ReactNode, useCallback, useEffect, useState } from "react";
import { Shell, type ShellTab } from "../components/Shell";
import { Tasks } from "../components/Tasks";
import { BrandMark, Field, Notice, Segmented } from "../components/ui";
import { staffLoginEmail } from "../lib/config";
import { isQrSession } from "../lib/qrLogin";
import { adminDb } from "../lib/supabase";
import type { Role } from "../lib/types";
import { Approvals } from "./Approvals";
import { Plan } from "./Plan";
import { Presence } from "./Presence";
import { QrLogin } from "./QrLogin";
import { SchoolImport } from "./SchoolImport";
import { Sickness } from "./Sickness";
import { Staff } from "./Staff";
import { Statistics } from "./Statistics";
import { Tablets } from "./Tablets";
import { Times } from "./Times";
import { Vacations } from "./Vacations";
import { loadApprovers } from "../lib/approvers";
import { asLead } from "../lib/lead";

export type Profile = { id: string; first_name: string; last_name: string; role: Role };

type Phase =
  | { kind: "loading" }
  | { kind: "login"; error?: string; qr?: boolean }
  | { kind: "mfa-verify"; factorId: string; error?: string }
  | { kind: "mfa-enroll"; factorId: string; qr: string; secret: string; error?: string }
  | { kind: "denied"; text: string }
  | { kind: "ready"; profile: Profile; mfa: boolean };

export function AdminApp() {
  const [phase, setPhase] = useState<Phase>({ kind: "loading" });

  const resolve = useCallback(async () => {
    const { data } = await adminDb.auth.getSession();
    if (!data.session) return setPhase({ kind: "login" });

    const { data: rawProfile, error: profileError } = await adminDb
      .from("users")
      .select("id, first_name, last_name, role")
      .eq("auth_user_id", data.session.user.id)
      .maybeSingle<Profile>();
    const profile = rawProfile ? await asLead(adminDb, rawProfile) : rawProfile;
    if (profileError) return setPhase({ kind: "denied", text: "Keine Verbindung – deine Daten konnten nicht geladen werden. Bitte Internet prüfen und die Seite neu laden." });
    void loadApprovers(adminDb);
    if (!profile || (profile.role !== "admin" && profile.role !== "manager")) {
      return setPhase({ kind: "denied", text: "Die Verwaltung ist nur für Studioleitung und Admins." });
    }
    // Studioleitung: Passwort oder (freiwillig) QR-Code mit dem Stempel-Handy – QR-Pflicht und Timer nur am Studio-PC
    if (profile.role === "manager" && isQrSession(data.session)) return setPhase({ kind: "ready", profile, mfa: false });

    const { data: aal } = await adminDb.auth.mfa.getAuthenticatorAssuranceLevel();
    if (aal?.currentLevel === "aal2") return setPhase({ kind: "ready", profile, mfa: true });

    const { data: factors } = await adminDb.auth.mfa.listFactors();
    const verified = factors?.totp.find((f) => f.status === "verified");
    if (verified) return setPhase({ kind: "mfa-verify", factorId: verified.id });

    // Admins brauchen 2FA zwingend, Studioleitung optional
    if (profile.role !== "admin") return setPhase({ kind: "ready", profile, mfa: false });
    for (const f of factors?.all ?? []) {
      if (f.factor_type === "totp" && f.status === "unverified") await adminDb.auth.mfa.unenroll({ factorId: f.id });
    }
    const { data: enrolled, error } = await adminDb.auth.mfa.enroll({ factorType: "totp", friendlyName: "Clock-In" });
    if (error || !enrolled) return setPhase({ kind: "denied", text: `2FA-Einrichtung fehlgeschlagen: ${error?.message}` });
    setPhase({ kind: "mfa-enroll", factorId: enrolled.id, qr: enrolled.totp.qr_code, secret: enrolled.totp.secret });
  }, []);

  useEffect(() => {
    void resolve();
  }, [resolve]);

  async function verify(factorId: string, code: string) {
    const { error } = await adminDb.auth.mfa.challengeAndVerify({ factorId, code });
    if (error) {
      setPhase((p) => (p.kind === "mfa-verify" || p.kind === "mfa-enroll" ? { ...p, error: "Code falsch oder abgelaufen." } : p));
      return;
    }
    void resolve();
  }

  async function logout() {
    await adminDb.auth.signOut();
    setPhase({ kind: "login" });
  }

  if (phase.kind === "ready") {
    return <AdminHome profile={phase.profile} onLogout={logout} />;
  }

  return (
    <AuthLayout title="Verwaltung" text="Für Studioleitung und Geschäftsführung">
      {phase.kind === "loading" && <p className="muted" style={{ textAlign: "center" }}>Lädt …</p>}
      {phase.kind === "login" && <LoginChoice error={phase.error} qr={phase.qr} onDone={resolve} />}
      {phase.kind === "denied" && (
        <div className="panel stack">
          <Notice tone="warn">{phase.text}</Notice>
          <button type="button" className="btn btn-outline" onClick={logout}>Abmelden</button>
        </div>
      )}
      {phase.kind === "mfa-verify" && (
        <CodeForm
          title="Bestätigungscode"
          text="Code aus deiner Authenticator-App eingeben."
          error={phase.error}
          onSubmit={(code) => verify(phase.factorId, code)}
        />
      )}
      {phase.kind === "mfa-enroll" && (
        <CodeForm
          title="2FA einrichten"
          text="Admin-Rechte gibt es nur mit zweitem Faktor. QR-Code mit einer Authenticator-App scannen (z. B. Google Authenticator, Microsoft Authenticator) und den 6-stelligen Code eingeben."
          error={phase.error}
          onSubmit={(code) => verify(phase.factorId, code)}
        >
          <img className="qr" src={phase.qr} alt="QR-Code für die Authenticator-App" width={200} height={200} />
          <p className="muted small">
            Ohne Kamera: Schlüssel manuell eingeben <code className="secret">{phase.secret}</code>
          </p>
        </CodeForm>
      )}
      {phase.kind !== "loading" && (
        <p className="auth-foot"><a href="#/">Zur Startseite</a></p>
      )}
    </AuthLayout>
  );
}

// Zentrierte Anmelde-Seite mit Logo (Verwaltung, Portal, Tablet)
export function AuthLayout(props: { title: string; text: string; children: ReactNode }) {
  return (
    <div className="auth">
      <div className="auth-card">
        <div className="auth-head">
          <BrandMark size={30} />
          <h1>{props.title}</h1>
          <p>{props.text}</p>
        </div>
        {props.children}
      </div>
    </div>
  );
}

// Studioleitung: QR-Code (Standard); Tobias & Dominik: Passwort + 2FA
function LoginChoice(props: { error?: string; qr?: boolean; onDone: () => void }) {
  const [mode, setMode] = useState<"qr" | "password">(props.qr ? "qr" : "password");
  return (
    <div className="stack">
      <Segmented label="Anmeldung" value={mode} onChange={setMode} fill
        options={[{ id: "password", label: "Passwort" }, { id: "qr", label: "QR-Code (Stempel-Handy)" }]} />
      {props.error && <Notice tone="warn">{props.error}</Notice>}
      {mode === "qr" ? <QrLogin onDone={props.onDone} /> : <Login onDone={props.onDone} />}
    </div>
  );
}

function Login(props: { error?: string; onDone: () => void }) {
  const [error, setError] = useState(props.error);
  const [busy, setBusy] = useState(false);

  async function submit(e: FormEvent<HTMLFormElement>) {
    e.preventDefault();
    const form = new FormData(e.currentTarget);
    setBusy(true);
    const { error } = await adminDb.auth.signInWithPassword({
      email: staffLoginEmail(String(form.get("email"))),
      password: String(form.get("password")),
    });
    setBusy(false);
    if (error) return setError("Anmeldung fehlgeschlagen. E-Mail oder Passwort falsch.");
    props.onDone();
  }

  return (
    <form className="panel form" onSubmit={submit}>
      <Field label="E-Mail oder Benutzername">
        <input id="admin-email" name="email" autoComplete="username" autoCapitalize="none" spellCheck={false} required />
      </Field>
      <Field label="Passwort">
        <input id="admin-password" name="password" type="password" autoComplete="current-password" required />
      </Field>
      {error && <Notice tone="error">{error}</Notice>}
      <button type="submit" className="btn btn-primary" disabled={busy}>{busy ? "Anmelden …" : "Anmelden"}</button>
    </form>
  );
}

function CodeForm(props: {
  title: string;
  text: string;
  error?: string;
  onSubmit: (code: string) => Promise<void>;
  children?: React.ReactNode;
}) {
  const [code, setCode] = useState("");
  const [busy, setBusy] = useState(false);
  return (
    <form
      className="panel form"
      onSubmit={async (e) => {
        e.preventDefault();
        setBusy(true);
        await props.onSubmit(code);
        setBusy(false);
        setCode("");
      }}
    >
      <h2>{props.title}</h2>
      <p className="muted">{props.text}</p>
      {props.children}
      <Field label="6-stelliger Code">
        <input
          id="mfa-code"
          inputMode="numeric"
          autoComplete="one-time-code"
          pattern="[0-9]{6}"
          maxLength={6}
          value={code}
          onChange={(e) => setCode(e.target.value.replace(/\D/g, ""))}
          required
        />
      </Field>
      {props.error && <Notice tone="error">{props.error}</Notice>}
      <button type="submit" className="btn btn-primary" disabled={busy || code.length !== 6}>Bestätigen</button>
    </form>
  );
}

type TabId = "plan" | "team" | "times" | "tasks" | "stats" | "settings";
type TeamView = "people" | "vacation" | "sick" | "school";
type TimesView = "presence" | "approvals" | "times";

// Navigation: 5 Bereiche (inkl. Aufgaben), zusammengehörige Seiten als Unterauswahl (Team: Personen/Urlaub/Krankheit/Schule,
// Zeiten: Wer ist da (Admin)/Freigaben/Stempelzeiten, Einstellungen: Tablets und Studios – nur Admin)
function AdminHome(props: { profile: Profile; onLogout: () => void }) {
  const { profile } = props;
  const isAdmin = profile.role === "admin";
  // Link aus Telegram: #/admin/aufgabe/<id> öffnet die Aufgabe im Bereich „Aufgaben“
  const [taskLink] = useState(() => /^#\/admin\/aufgabe\/([\w-]+)/.exec(location.hash)?.[1] ?? null);
  const [tab, setTab] = useState<TabId>(taskLink ? "tasks" : "plan");
  useEffect(() => {
    if (taskLink) history.replaceState(null, "", "#/admin");
  }, [taskLink]);
  const [teamView, setTeamView] = useState<TeamView>("people");
  const [timesView, setTimesView] = useState<TimesView>(isAdmin ? "presence" : "times");
  const [open, setOpen] = useState(0);

  // Zähler für offene Freigaben in der Navigation
  useEffect(() => {
    // eine Abfrage statt vier (Nachträge, Überstunden, früher gegangen, Schichttausch)
    void adminDb.rpc("admin_open_counts").then(async ({ data, error }) => {
      if (!error) {
        const c = (data ?? {}) as Record<string, number>;
        return setOpen(Object.values(c).reduce((n, x) => n + (Number(x) || 0), 0));
      }
      // SQL-Update noch nicht eingespielt → wie bisher einzeln zählen
      const r = await Promise.all([
        adminDb.from("time_logs").select("id", { count: "exact", head: true }).eq("approval_status", "pending"),
        adminDb.from("time_logs").select("id", { count: "exact", head: true }).eq("overtime_status", "pending"),
        adminDb.from("time_logs").select("id", { count: "exact", head: true }).eq("early_status", "pending"),
        adminDb.from("swap_requests").select("id", { count: "exact", head: true }).eq("status", "pending"),
      ]);
      setOpen(r.reduce((n, x) => n + (x.count ?? 0), 0));
    });
  }, [tab, timesView]);

  const tabs: ShellTab<TabId>[] = [
    { id: "plan", label: "Dienstplan", icon: "calendar" },
    { id: "team", label: "Team", icon: "users" },
    { id: "times", label: "Zeiten", icon: "clock", badge: open },
    { id: "tasks", label: "Aufgaben", icon: "tasks" },
    { id: "stats", label: "Statistik", icon: "chart" },
    ...(isAdmin ? [{ id: "settings", label: "Einstellungen", icon: "settings" } as const] : []),
  ];

  // Zeiten öffnen: mit offenen Freigaben zuerst die Freigaben, sonst „Wer ist da?“ (Admin) bzw. Stempelzeiten
  function openTab(id: TabId) {
    if (id === "times" && tab !== "times") setTimesView(open > 0 ? "approvals" : isAdmin ? "presence" : "times");
    setTab(id);
  }

  return (
    <Shell
      title="Clock-In"
      subtitle={`${profile.first_name} · ${isAdmin ? "Admin" : "Studioleitung"}`}
      tabs={tabs}
      current={tab}
      onTab={openTab}
      onLogout={props.onLogout}
      full={tab === "tasks"}
    >
      {tab === "plan" && <Plan profile={profile} />}
      {tab === "team" && (
        <>
          {isAdmin && (
            <SubNav<TeamView> label="Team" value={teamView} onChange={setTeamView}
              options={[
                { id: "people", label: "Personen" },
                { id: "vacation", label: "Urlaub" },
                { id: "sick", label: "Krankheit" },
                { id: "school", label: "Schule" },
              ]} />
          )}
          {(!isAdmin || teamView === "people") && <Staff profile={profile} />}
          {isAdmin && teamView === "vacation" && <Vacations />}
          {isAdmin && teamView === "sick" && <Sickness />}
          {isAdmin && teamView === "school" && <SchoolImport />}
        </>
      )}
      {tab === "times" && (
        <>
          <SubNav<TimesView> label="Zeiten" value={timesView} onChange={setTimesView}
            options={[
              ...(isAdmin ? [{ id: "presence", label: "Wer ist da" } as const] : []),
              { id: "approvals", label: open > 0 ? `Freigaben (${open})` : "Freigaben" },
              { id: "times", label: "Stempelzeiten" },
            ]} />
          {timesView === "presence" && isAdmin && <Presence />}
          {timesView === "approvals" && <Approvals profile={profile} />}
          {timesView === "times" && <Times profile={profile} />}
        </>
      )}
      {tab === "tasks" && <Tasks db={adminDb} initialPage={taskLink} />}
      {tab === "stats" && <Statistics profile={profile} />}
      {tab === "settings" && isAdmin && <Tablets />}
    </Shell>
  );
}

// Unterauswahl oben im Bereich
function SubNav<T extends string>(props: { label: string; value: T; onChange: (v: T) => void; options: { id: T; label: string }[] }) {
  return (
    <div className="subnav">
      <Segmented label={props.label} value={props.value} onChange={props.onChange} options={props.options} fill />
    </div>
  );
}
