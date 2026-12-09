// Datenmodell: Seiten bilden einen Baum; Datenbanken sind Seiten, deren Kinder die Zeilen sind.

export type Space = "private" | "team";
export type PageKind = "page" | "database";

export type Color = "default" | "gray" | "brown" | "orange" | "yellow" | "green" | "blue" | "purple" | "pink" | "red";

export type PropType =
  | "title"
  | "text"
  | "number"
  | "select"
  | "multi_select"
  | "status"
  | "date"
  | "person"
  | "checkbox"
  | "url"
  | "email"
  | "phone"
  | "created_time"
  | "last_edited_time"
  | "created_by"
  | "formula"
  | "relation"
  | "rollup";

export type StatusGroup = "todo" | "doing" | "done";

export type SelectOption = { id: string; name: string; color: Color; group?: StatusGroup };

export type RollupFn =
  | "show"
  | "count"
  | "count_values"
  | "count_unique"
  | "empty"
  | "not_empty"
  | "sum"
  | "average"
  | "min"
  | "max"
  | "range"
  | "earliest"
  | "latest"
  | "checked"
  | "unchecked"
  | "percent_checked";

export type PropDef = {
  id: string;
  name: string;
  type: PropType;
  options?: SelectOption[];
  format?: "number" | "euro" | "percent";
  /** Formel, z. B. prop("Preis") * prop("Menge") */
  formula?: string;
  /** Verknüpfung: Ziel-Datenbank und (bei gegenseitiger Verknüpfung) die Gegen-Eigenschaft dort */
  relation?: { dbId: string; backPropId?: string };
  /** Rollup: Werte der verknüpften Einträge zusammenfassen */
  rollup?: { relationPropId: string; targetPropId: string; fn: RollupFn };
};

export type ViewType = "table" | "board" | "list" | "calendar" | "gallery";

export type FilterOp =
  | "contains"
  | "not_contains"
  | "is"
  | "is_not"
  | "empty"
  | "not_empty"
  | "gt"
  | "lt"
  | "before"
  | "after";

export type Filter = { id: string; prop: string; op: FilterOp; value?: string };
export type Sort = { prop: string; dir: "asc" | "desc" };

export type ViewDef = {
  id: string;
  name: string;
  type: ViewType;
  filters: Filter[];
  sorts: Sort[];
  /** Ausgeblendete Eigenschaften (Titel ist immer sichtbar) */
  hidden: string[];
  /** Spaltenbreiten in der Tabelle */
  widths?: Record<string, number>;
  /** Board: Gruppierung nach Auswahl/Status/Person */
  groupBy?: string;
  /** Kalender: Datums-Eigenschaft */
  dateProp?: string;
};

export type DbSchema = {
  properties: PropDef[];
  views: ViewDef[];
  /** Systemdatenbank, z. B. "studio_tasks" für Wochen- & Monatsaufgaben */
  role?: string;
};

export type PropValue = string | number | boolean | string[] | null;

export type PageOptions = {
  fullWidth?: boolean;
  smallText?: boolean;
  font?: "default" | "serif" | "mono";
  locked?: boolean;
};

export type PageMeta = {
  id: string;
  parentId: string | null;
  space: Space;
  ownerId: string;
  kind: PageKind;
  title: string;
  icon: string | null;
  cover: string | null;
  props: Record<string, PropValue>;
  schema: DbSchema | null;
  options: PageOptions;
  position: number;
  archivedAt: string | null;
  createdAt: string;
  createdBy: string | null;
  updatedAt: string;
  updatedBy: string | null;
  /** Gelöscht (ausgeblendet) – sieht nur noch die Leitung */
  deletedAt: string | null;
  deletedBy: string | null;
};

/** BlockNote-Dokument (JSON) */
export type Blocks = unknown[];

export type PagePatch = Partial<Omit<PageMeta, "id" | "createdAt" | "createdBy">> & {
  content?: Blocks;
  plain?: string;
  /** Yjs-Dokument (Base64) – Grundlage für gemeinsames Bearbeiten und Kommentare */
  ydoc?: string | null;
};

export type NewPage = PageMeta & { content: Blocks; plain: string };

export type Member = {
  id: string;
  name: string;
  color: Color;
  role?: string;
  /** Heimatstudio (Clock-In) */
  studioId?: string | null;
  /** Studio-PC statt Person */
  device?: boolean;
  /** Testkonto (Clock-In): zählt in keiner Rangliste */
  test?: boolean;
  /** Leitung verlangt bei allen Aufgaben dieser Person ein Foto (Clock-In users.photo_required) */
  photoAll?: boolean;
  /** Heute eingecheckt in diesem Studio (Aushilfe: anderes als das Heimatstudio) */
  hereId?: string | null;
};

export type Studio = { id: string; name: string };

/** Eigene Rechte: Leitung (Admin/Studioleitung) bzw. Studio-PC */
export type Access = {
  oversee: boolean;
  admin: boolean;
  studio: boolean;
  studioName?: string;
  studioLocationId?: string | null;
  /** Mitarbeiter, gerade nicht eingecheckt: Aufgaben gesperrt */
  locked?: boolean;
};

/** Erledigte Aufgabe, einer Person gutgeschrieben */
export type Completion = {
  pageId: string;
  userId: string;
  points: number;
  doneAt: string;
  /** Feierabend-Punkt (Statistik beim Ausstempeln abgegeben): +1, zählt nicht als Aufgabe und nicht für die Serie */
  bonus?: boolean;
};

/** Blitzi: Prestige (wie oft Stufe 30 + Item gewählt), Items (für immer), Spitzname */
export type BlitziProfile = {
  userId: string;
  nickname: string | null;
  prestige: number;
  items: string[];
  resetDay: string | null;
  /** feste Mindeststufe (vom Admin gesetzt), sonst nur nach Serie */
  minStage?: number | null;
};

/** Ausstempel-Statistik einer Schicht (Clock-In, shift_reports) */
export type ShiftReport = {
  id: string;
  userId: string;
  authUserId: string | null;
  name: string;
  studioId: string | null;
  createdAt: string;
  values: Record<string, number>;
};

export type StoreEvent =
  | { type: "upsert"; page: PageMeta; content?: Blocks; ydoc?: string | null }
  | { type: "delete"; id: string }
  /** Live-Verbindung (neu) steht – einmal mit dem Server abgleichen, falls zwischendurch etwas verpasst wurde */
  | { type: "resync" };

/** Nachrichten zwischen Editoren derselben Seite (Yjs-Änderungen, Cursor/Anwesenheit) */
export type CollabMessage =
  | { type: "update"; data: string }
  | { type: "awareness"; data: string }
  | { type: "hello"; from: string; sv: string }
  | { type: "sync"; to: string; data: string; sv?: string };

export type CollabChannel = { send(message: CollabMessage): void; close(): void };

/** Gespeicherter Inhalt einer Seite inkl. Live-Stand und der darin enthaltenen Änderungsschritte */
export type DocState = { content: Blocks; ydoc: string | null; updateIds: number[] };

export type Version = { id: string; pageId: string; createdAt: string; createdBy: string | null; title: string; content?: Blocks };

/** Speicher-Schnittstelle: lokal (Browser) oder Supabase (gemeinsam mit Clock-In) */
export interface NotesStore {
  readonly kind: "local" | "supabase";
  me(): Promise<Member>;
  members(): Promise<Member[]>;
  listPages(): Promise<PageMeta[]>;
  getContent(id: string): Promise<Blocks>;
  /** Inhalt und Yjs-Stand einer Seite (zusammengefasster Stand + alle seither gespeicherten Änderungen) */
  getDoc(id: string): Promise<DocState>;
  /** Kleine Yjs-Änderung speichern (beim Tippen); liefert die ID des Schritts, falls der Speicher sie kennt */
  appendDocUpdate(pageId: string, data: string): Promise<number | null>;
  /** Neue Änderungsschritte seit afterId (falls Live-Nachrichten fehlten) */
  pullDocUpdates(pageId: string, afterId: number): Promise<{ id: number; data: string }[]>;
  /**
   * Stand zusammenfassen: gespeicherten Stand an build übergeben (wird dort eingemischt), Ergebnis samt
   * Inhalt schreiben – nur wenn niemand zwischendurch geschrieben hat – und eingearbeitete Schritte löschen.
   */
  compactDoc(pageId: string, build: (stored: string | null) => { ydoc: string; content: Blocks }, includedIds: number[]): Promise<Blocks>;
  /** Kanal für Live-Bearbeitung einer Seite */
  collab(pageId: string, onMessage: (message: CollabMessage) => void): CollabChannel;
  listVersions(pageId: string): Promise<Version[]>;
  getVersion(id: string): Promise<Version | null>;
  saveVersion(version: { pageId: string; title: string; content: Blocks }): Promise<void>;
  create(page: NewPage): Promise<void>;
  update(id: string, patch: PagePatch): Promise<void>;
  /** Löschen = ausblenden (danach sieht die Seiten nur noch die Leitung) */
  remove(ids: string[]): Promise<void>;
  /** Wirklich löschen (nur Leitung) */
  purge(ids: string[]): Promise<void>;
  /** Ausgeblendete Seiten zurückholen (nur Leitung) */
  restoreDeleted(ids: string[]): Promise<void>;
  access(): Promise<Access>;
  /** Studios (Clock-In-Standorte) */
  locations(): Promise<Studio[]>;
  /** Erledigte Aufgaben seit einem Zeitpunkt (für Serie, Tagesziel, Rangliste) */
  completions(sinceIso: string): Promise<Completion[]>;
  /** Gutschrift setzen (erledigt) oder zurücknehmen (wieder offen) */
  setCompletion(pageId: string, userIds: string[], points: number, done: boolean): Promise<void>;
  /** Tage mit Arbeitsbeginn laut Stempeluhr (YYYY-MM-DD); null = unbekannt */
  /** Dienstplan eines Tages aus ClockIn: eingeplant und abwesend (Krank, Schule, Urlaub); null = unbekannt */
  dayPlan(day: string): Promise<{ planned: string[]; absent: string[] } | null>;
  /** Wer darf gerade an seine Aufgaben (eingecheckt oder ohne Zeiterfassung)? null = unbekannt */
  unlocked(): Promise<string[] | null>;
  /** Tagesaufgabe freigeben (true) oder ablehnen (false) – nur Leitung */
  decideFocus(pageId: string, userId: string, ok: boolean): Promise<string>;
  /** Arbeitstage je Person (eigene und die betreuter Personen); null = unbekannt */
  workDays(sinceIso: string): Promise<Record<string, string[]> | null>;
  /** Wer hat im Zeitraum gearbeitet (Teiler der Team-Wertung)? null = unbekannt (ältere Datenbank) */
  weekActive(fromDay: string, toDay: string): Promise<string[] | null>;
  /** IDs der Seiten, deren Inhalt den Suchbegriff enthält */
  search(query: string): Promise<string[]>;
  favorites(): Promise<string[]>;
  setFavorite(id: string, on: boolean): Promise<void>;
  /** Datei hochladen → im Dokument gespeicherte Adresse */
  upload(file: File, pageId: string): Promise<string>;
  /** Gespeicherte Adresse → anzeigbare Adresse (z. B. signierte URL) */
  resolveUrl(url: string): Promise<string>;
  subscribe(onEvent: (event: StoreEvent) => void): () => void;
  // ---- optional (nur mit Clock-In-Datenbank) ----
  /** Blitzi-Profile aller (Prestige, Items, Spitzname) */
  blitziProfiles?(): Promise<BlitziProfile[]>;
  /** Stufe 30: Item wählen (beim ersten Mal mit Spitzname) */
  /** Prestige: beim ersten Mal 3 Items, danach 1 */
  prestige?(userId: string, items: string[], nickname?: string): Promise<BlitziProfile>;
  /** Wer ist heute wo eingecheckt (Person → Studio) */
  hereToday?(): Promise<Record<string, string>>;
  /** Ausstempel-Statistik (RLS: eigene; Studioleitung ihr Studio; Admin alle) */
  shiftReports?(sinceIso?: string): Promise<ShiftReport[]>;
}
