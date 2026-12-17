// Blitzis Items: 152 Stück (inkl. 23 Frisuren und 18 Blitzi-Farben), je Prestige (Stufe 30 erreicht) wählt man eines – es bleibt für immer.
// Jedes Item ist eine eigene SVG-Zeichnung (keine Emojis am Körper) und sitzt an Ankerpunkten, die Blitzi je Stufe
// neu berechnet (Kopf, Augen, Hände, Arme, Rumpf, Beine, Füße). Die Items entwickeln sich mit:
// Stufe 1–7 einfach, ab 8 mit mehr Details, ab 20 größer/edler, Stufe 30 in Gold-Edition.
// Pro Platz (Kopf, Augen, Oberteil, Hand …) trägt Blitzi immer nur ein Item – das zuletzt gewählte gewinnt.
import type { ReactNode } from "react";

export type ItemCat = "pet" | "glasses" | "hat" | "hair" | "tattoo" | "prop" | "outfit" | "shoes" | "effect" | "face" | "color";

export const ITEM_CATS: { id: ItemCat; label: string }[] = [
  { id: "pet", label: "Haustiere" },
  { id: "glasses", label: "Brillen" },
  { id: "hat", label: "Kopfbedeckung" },
  { id: "hair", label: "Frisuren" },
  { id: "tattoo", label: "Tattoos" },
  { id: "prop", label: "Props" },
  { id: "outfit", label: "Kleidung & Accessoires" },
  { id: "shoes", label: "Schuhe" },
  { id: "effect", label: "Effekte" },
  { id: "face", label: "Gesicht & Extras" },
  { id: "color", label: "Blitzi-Farben" },
];

/** Ankerpunkte, die Blitzi je Stufe liefert (Koordinaten im Blitzi-SVG, Boden bei y = 0) */
export type ArmPoints = { side: 1 | -1; sx: number; sy: number; ex: number; ey: number; hx: number; hy: number };
export type Anchors = {
  stage: number;
  head: { cy: number; rx: number; ry: number };
  eye: { x: number; y: number };
  mouthY: number;
  neckY: number;
  chest: { cy: number; rx: number };
  belly: { cy: number; rx: number; ry: number };
  beltY: number;
  hasBelt: boolean;
  bellyRx: number;
  shoulder: { x: number; y: number; r: number };
  armW: number;
  /** [links, rechts] */
  armPts: ArmPoints[];
  thigh: { x: number; y: number; rx: number; ry: number };
  /** Blitzi-Frau: Hüfte */
  hips?: { cy: number; rx: number; ry: number };
  feet: { x: number; y: number; rx: number; ry: number }[];
  torsoClip: string;
  /** Füllung von Blitzis Haut (Farbverlauf) – zum Nachzeichnen der Pfote über gehaltenen Dingen */
  skin: string;
};

type Layer = "back" | "body" | "legs" | "front";
type Layers = Partial<Record<Layer, ReactNode>>;
/** n = Nummer im Platz, m = Anzahl im Platz */
type Ctx = { a: Anchors; t: 0 | 1 | 2 | 3; k: string; n: number; m: number };

/** Plätze am Körper – je Platz höchstens so viele Items gleichzeitig (Reihenfolge = Zeichenreihenfolge) */
const SLOTS = {
  color: 1,
  aura: 1,
  back: 1,
  pet: Infinity,
  chestTattoo: 1,
  tattoo: 2,
  top: 1,
  shoes: 1,
  belt: 1,
  neck: 1,
  wrist: 1,
  hair: 1,
  beard: 1,
  stache: 1,
  cheek: 1,
  eyes: 1,
  forehead: 1,
  head: 1,
  ears: 1,
  halo: 1,
  bag: 1,
  hand: 1,
  above: 1,
  around: 1,
} as const;
type Slot = keyof typeof SLOTS;
const SLOT_ORDER = Object.keys(SLOTS) as Slot[];

export type Item = {
  id: string;
  name: string;
  cat: ItemCat;
  slot: Slot;
  /** ersetzt Blitzis schwarze Kappe */
  hat?: boolean;
  /** eigenes Bild in der Auswahl (statt Blitzi mit Item) */
  icon?: ReactNode;
  /** Blitzi-Farbe */
  skin?: Skin;
  /** Frauenfrisur: Blitzi wird zur Blitzi-Frau (Wimpern, Rouge, Sport-BH) */
  fem?: boolean;
  /** Tier mit Antipp-Animation */
  act?: boolean;
  render: (c: Ctx) => Layers;
};

// ---------------------------------------------------------------------------------------------
// Zeichen-Helfer
// ---------------------------------------------------------------------------------------------
const O = "#3a2914";
const GOLD = "#f6c544";
const GOLD_D = "#b9861a";
const GOLD_L = "#fff1b0";
const tierOf = (stage: number): Ctx["t"] => (stage >= 30 ? 3 : stage >= 20 ? 2 : stage >= 8 ? 1 : 0);
const deg = (dx: number, dy: number) => (Math.atan2(dy, dx) * 180) / Math.PI;
const lerp = (a: number, b: number, f: number) => a + (b - a) * f;

type Sh = { e: [number, number, number, number] } | { l: [number, number, number, number, number] };

function capsule([x1, y1, x2, y2, w]: [number, number, number, number, number]): string {
  const len = Math.hypot(x2 - x1, y2 - y1) || 1;
  const nx = (-(y2 - y1) / len) * (w / 2);
  const ny = ((x2 - x1) / len) * (w / 2);
  const r = w / 2;
  return `M${x1 + nx} ${y1 + ny} L${x2 + nx} ${y2 + ny} A${r} ${r} 0 0 0 ${x2 - nx} ${y2 - ny} L${x1 - nx} ${y1 - ny} A${r} ${r} 0 0 0 ${x1 + nx} ${y1 + ny} Z`;
}
const shapeEl = (s: Sh, key: number, props: Record<string, unknown>) =>
  "e" in s ? <ellipse key={key} cx={s.e[0]} cy={s.e[1]} rx={s.e[2]} ry={s.e[3]} {...props} /> : <path key={key} d={capsule(s.l)} {...props} />;

/** Mehrere Formen als eine Fläche mit gemeinsamer Kontur */
function blob(shapes: Sh[], fill: string, sw = 2.6): ReactNode {
  return (
    <g>
      {shapes.map((s, i) => shapeEl(s, i, { fill: O, stroke: O, strokeWidth: sw * 2, strokeLinejoin: "round" }))}
      {shapes.map((s, i) => shapeEl(s, i + 100, { fill }))}
    </g>
  );
}

const bolt = (x: number, y: number, s: number, fill: string, stroke = O, sw = 1.2) => (
  <path
    d={`M${x + 1.5 * s} ${y - 5 * s} L${x - 2.6 * s} ${y + 0.6 * s} H${x + 0.2 * s} L${x - 1.4 * s} ${y + 5 * s} L${x + 2.8 * s} ${y - 0.8 * s} H${x} Z`}
    fill={fill}
    stroke={stroke}
    strokeWidth={sw}
    strokeLinejoin="round"
  />
);
const star = (x: number, y: number, r: number, fill: string, stroke = O, sw = 1) => {
  const pts = Array.from({ length: 10 }, (_, i) => {
    const rr = i % 2 ? r * 0.45 : r;
    const an = (Math.PI / 5) * i - Math.PI / 2;
    return `${x + rr * Math.cos(an)},${y + rr * Math.sin(an)}`;
  }).join(" ");
  return <polygon points={pts} fill={fill} stroke={stroke} strokeWidth={sw} strokeLinejoin="round" />;
};
const sparkle = (x: number, y: number, r: number, fill = "#fff") => (
  <path
    d={`M${x} ${y - r} Q${x + r * 0.18} ${y - r * 0.18} ${x + r} ${y} Q${x + r * 0.18} ${y + r * 0.18} ${x} ${y + r} Q${x - r * 0.18} ${y + r * 0.18} ${x - r} ${y} Q${x - r * 0.18} ${y - r * 0.18} ${x} ${y - r}Z`}
    fill={fill}
    stroke="#e0a800"
    strokeWidth="0.6"
  />
);
const heart = (x: number, y: number, s: number) =>
  `M${x} ${y + 4 * s} C${x - 9 * s} ${y - 2 * s} ${x - 5 * s} ${y - 9 * s} ${x} ${y - 4.5 * s} C${x + 5 * s} ${y - 9 * s} ${x + 9 * s} ${y - 2 * s} ${x} ${y + 4 * s}Z`;

/** Pfote über einem gehaltenen Gegenstand nachzeichnen (wirkt „gegriffen“) */
const paw = (a: Anchors, i: 0 | 1) => {
  const h = a.armPts[i];
  return <ellipse cx={h.hx} cy={h.hy} rx={a.armW * 0.64} ry={a.armW * 0.6} fill={a.skin} stroke={O} strokeWidth="2.6" />;
};

/** Maßstab für Gegenstände: wächst mit der Stufe leicht mit */
const propScale = (a: Anchors) => Math.min(1.6, Math.max(0.95, a.armW / 15));

/** Kappen-Geometrie (wie Blitzis eigene Kappe, etwas größer) */
const capGeo = (a: Anchors) => {
  const base = a.head.cy - a.head.ry * 0.3;
  const rx = a.head.rx * 1.06;
  const ry = a.head.ry * 1.1;
  const half = rx * Math.sqrt(Math.max(0, 1 - ((base - a.head.cy) / ry) ** 2));
  return { base, rx, ry, half, top: a.head.cy - ry };
};

// ---------------------------------------------------------------------------------------------
// Kleidung
// ---------------------------------------------------------------------------------------------
type TopOpts = {
  color: string;
  sleeves: "none" | "short" | "long";
  /** Details auf dem Rumpf (im Rumpf-Ausschnitt) */
  body?: (a: Anchors, hem: number) => ReactNode;
  /** Details auf den Ärmeln */
  sleeve?: (p: ArmPoints, a: Anchors, end: { x: number; y: number }) => ReactNode;
  back?: (a: Anchors) => ReactNode;
  /** Schultern frei (Tanktop, Weste) */
  bareShoulders?: boolean;
  hemDown?: number;
};
const hemOf = (a: Anchors, down = 0) => (a.hasBelt ? a.beltY - 3 : Math.max(a.beltY, a.belly.cy + a.belly.ry * 0.45)) + down;

function top(a: Anchors, k: string, o: TopOpts): Layers {
  const hem = hemOf(a, o.hemDown);
  const clip = `${k}-hem`;
  const topY = a.head.cy;
  const sleeves =
    o.sleeves === "none"
      ? null
      : a.armPts.map((p, i) => {
          const f = o.sleeves === "short" ? 0.62 : 1;
          const ux = lerp(p.sx, p.ex, f);
          const uy = lerp(p.sy, p.ey, f);
          const shapes: Sh[] = [{ e: [p.sx, p.sy, a.shoulder.r + 2, a.shoulder.r + 2] }, { l: [p.sx, p.sy, ux, uy, a.armW + 5] }];
          let end = { x: ux, y: uy };
          if (o.sleeves === "long") {
            const fx = lerp(p.ex, p.hx, 0.5);
            const fy = lerp(p.ey, p.hy, 0.5);
            shapes.push({ l: [p.ex, p.ey, fx, fy, a.armW * 0.92 + 5] }, { e: [p.ex, p.ey, (a.armW + 5) / 2, (a.armW + 5) / 2] });
            end = { x: fx, y: fy };
          }
          return (
            <g key={i}>
              {blob(shapes, o.color, 1.6)}
              {o.sleeve?.(p, a, end)}
              {o.sleeves === "long" && paw(a, i as 0 | 1)}
            </g>
          );
        });
  return {
    back: o.back?.(a),
    body: (
      <g>
        <clipPath id={clip}>
          <rect x={-200} y={topY} width={400} height={hem - topY} />
        </clipPath>
        <g clipPath={`url(#${clip})`}>
          <g clipPath={`url(#${a.torsoClip})`}>
            <rect x={-200} y={topY} width={400} height={hem - topY + 2} fill={o.color} />
            {/* leichte Schattierung unten */}
            <rect x={-200} y={lerp(topY, hem, 0.62)} width={400} height={hem} fill="#000" opacity="0.08" />
            {o.bareShoulders &&
              [-1, 1].map((s) => <ellipse key={s} cx={s * a.shoulder.x} cy={a.shoulder.y} rx={a.shoulder.r * 1.25} ry={a.shoulder.r * 1.25} fill={a.skin} />)}
            {o.body?.(a, hem)}
          </g>
        </g>
        {/* Saum */}
        <g clipPath={`url(#${a.torsoClip})`}>
          <path d={`M-200 ${hem} H200`} stroke={O} strokeWidth="2.6" />
        </g>
      </g>
    ),
    front: sleeves ? <g>{sleeves}</g> : undefined,
  };
}

/** Parallele Streifen entlang einer Strecke (für Ärmel und Hosenbeine) */
const stripes = (x1: number, y1: number, x2: number, y2: number, n: number, gap: number, color: string, w: number) => {
  const len = Math.hypot(x2 - x1, y2 - y1) || 1;
  const nx = -(y2 - y1) / len;
  const ny = (x2 - x1) / len;
  return Array.from({ length: n }, (_, i) => {
    const off = (i - (n - 1) / 2) * gap;
    return <path key={i} d={`M${x1 + nx * off} ${y1 + ny * off} L${x2 + nx * off} ${y2 + ny * off}`} stroke={color} strokeWidth={w} strokeLinecap="round" />;
  });
};

/** Hose über den Oberschenkeln */
function pants(a: Anchors, color: string, detail?: (side: number) => ReactNode): ReactNode {
  const t = a.thigh;
  return (
    <g>
      {blob(
        [
          { e: [-t.x, t.y, t.rx + 2.5, t.ry + 2.5] },
          { e: [t.x, t.y, t.rx + 2.5, t.ry + 2.5] },
          { e: [0, t.y - t.ry * 0.35, t.x + t.rx * 0.2, t.ry * 0.85] },
        ],
        color,
        1.8,
      )}
      <path d={`M0 ${t.y - t.ry * 0.9} V${t.y + t.ry * 0.6}`} stroke={O} strokeWidth="1.6" opacity="0.5" />
      {[-1, 1].map((s) => (
        <g key={s}>{detail?.(s)}</g>
      ))}
    </g>
  );
}

// ---------------------------------------------------------------------------------------------
// Gegenstände in der Hand
// ---------------------------------------------------------------------------------------------
/** Gegenstand an der Pfote: (0,0) = Griff, Zeichnung in Einheiten (≈ 30 = Kopfbreite) */
function held(a: Anchors, draw: ReactNode, over?: ReactNode, i: 0 | 1 = 1, maxS = 9): Layers {
  const h = a.armPts[i];
  const s = Math.min(maxS, propScale(a));
  const tf = `translate(${h.hx} ${h.hy}) scale(${s})`;
  return {
    front: (
      <g>
        <g transform={tf}>{draw}</g>
        {paw(a, i)}
        {over && <g transform={tf}>{over}</g>}
      </g>
    ),
  };
}

function doener(t: Ctx["t"], k: string): { draw: ReactNode; over: ReactNode } {
  const big = [0.85, 0.9, 0.95, 1][t];
  const foil = t === 3;
  const paper = foil ? `url(#${k}-foil)` : "#fbf8f1";
  return {
    draw: (
      <g transform={`scale(${big})`}>
        <defs>
          <linearGradient id={`${k}-foil`} x1="0" y1="0" x2="1" y2="1">
            <stop offset="0" stopColor="#fff3b8" />
            <stop offset="0.45" stopColor={GOLD} />
            <stop offset="0.55" stopColor="#ffe27a" />
            <stop offset="1" stopColor={GOLD_D} />
          </linearGradient>
          <linearGradient id={`${k}-bread`} x1="0" y1="0" x2="0" y2="1">
            <stop offset="0" stopColor="#f3cf8e" />
            <stop offset="1" stopColor="#d99a4e" />
          </linearGradient>
        </defs>
        {/* Fladenbrot hinten */}
        <path d="M-15 -6 C-20 -30 -12 -46 0 -48 C12 -46 20 -30 15 -6 Z" fill={`url(#${k}-bread)`} stroke={O} strokeWidth="2" />
        <path d="M-9 -38 q2 -3 5 -1 M4 -42 q3 -1 4 2" stroke="#b9772f" strokeWidth="1.2" fill="none" strokeLinecap="round" />
        {/* Füllung */}
        <g stroke={O} strokeWidth="1.1" strokeLinejoin="round">
          {/* Fleisch */}
          <path d="M-12 -14 C-13 -26 -8 -33 -3 -34 L-1 -14 Z" fill="#9a5a2c" />
          <path d="M-4 -12 C-5 -27 0 -36 5 -35 L7 -12 Z" fill="#b06a35" />
          <path d="M4 -13 C5 -25 9 -31 13 -30 L12 -12 Z" fill="#8c4f25" />
          <path d="M-8 -20 l4 -1 M1 -24 l4 -1 M7 -20 l3 0" stroke="#6b3818" strokeWidth="1" fill="none" />
          {/* Salat */}
          <path d="M-14 -24 q-3 -6 2 -8 q1 -5 6 -3 q3 -4 6 0 q4 -3 6 1 q5 -2 6 3 q4 1 2 6 q-6 -3 -10 0 q-6 -3 -10 0 q-4 -2 -8 1z" fill="#6cc04a" />
          {t >= 1 && <path d="M-10 -31 q2 -6 7 -4 q4 -4 7 1 q-5 0 -7 3 q-3 -2 -7 0z" fill="#8bd65e" />}
          {/* Tomaten */}
          <path d="M-9 -26 a4.5 4.5 0 0 1 9 0 z" fill="#e5484d" />
          <path d="M3 -28 a4.5 4.5 0 0 1 9 0 z" fill="#ef5a5f" />
          {/* Zwiebeln */}
          {t >= 1 && (
            <g fill="none" stroke="#a855f7" strokeWidth="1.6">
              <path d="M-3 -31 q3 -3 6 0" />
              <path d="M8 -33 q2.5 -2.5 5 0" />
            </g>
          )}
          {/* Peperoni & Chili */}
          {t >= 2 && <path d="M-15 -33 q-4 -7 2 -11 q2 4 1 11z" fill="#9bd03a" />}
          {t >= 2 && <path d="M12 -38 q5 -6 9 -2 q-3 4 -9 2z" fill="#e5484d" />}
        </g>
        {/* Soße */}
        <path d="M-13 -16 q4 3 8 0 q4 3 8 0 q4 3 9 0 l-1 4 q-12 4 -24 0z" fill="#fffdf7" stroke="#d9d4c7" strokeWidth="0.8" />
        {t >= 2 && <path d="M8 -12 q2 6 0 9 q-2 -3 0 -9z" fill="#fffdf7" stroke="#d9d4c7" strokeWidth="0.6" />}
        {/* Brot vorne */}
        <path d="M-15 -12 Q0 -6 15 -12 L14 -3 Q0 3 -14 -3 Z" fill={`url(#${k}-bread)`} stroke={O} strokeWidth="2" />
        {/* Papier */}
        <path d="M-15 -6 L15 -6 L12 20 Q0 24 -12 20 Z" fill={paper} stroke={O} strokeWidth="2" strokeLinejoin="round" />
        <path d="M-15 -6 L-6 8 L-1 -6 M15 -6 L6 8" stroke={foil ? GOLD_D : "#d9d2c0"} strokeWidth="1.2" fill="none" />
        {!foil && <path d="M-11 12 H11" stroke="#e5484d" strokeWidth="2.2" opacity="0.85" />}
      </g>
    ),
    over:
      t === 3 ? (
        <g>
          {sparkle(-16, -46, 4.5)}
          {sparkle(18, -34, 3.5)}
        </g>
      ) : null,
  };
}

/** Designer-Tasche (eigenes Monogramm, kein echtes Logo) – hängt in der linken Armbeuge */
function designerBag(c: Ctx): Layers {
  const { a, t, k } = c;
  const p = a.armPts[0];
  const s = Math.min(1.5, propScale(a)) * [0.82, 0.95, 1.05, 1.12][t];
  const x = lerp(p.ex, p.hx, 0.08);
  const y = lerp(p.ey, p.hy, 0.08);
  const w = 30;
  const hgt = t === 0 ? 18 : 23;
  const by = 13; // Oberkante der Tasche unter dem Griff
  const gold = t === 3 ? "#ffe27a" : GOLD;
  return {
    front: (
      <g transform={`translate(${x} ${y}) scale(${s})`}>
        <defs>
          <pattern id={`${k}-mono`} width="8" height="8" patternUnits="userSpaceOnUse">
            <rect width="8" height="8" fill="#d6c29a" />
            <circle cx="2.6" cy="2.6" r="1.6" fill="none" stroke="#6e4f33" strokeWidth="0.9" />
            <circle cx="4.1" cy="2.6" r="1.6" fill="none" stroke="#6e4f33" strokeWidth="0.9" />
            <path d="M2 5.5 l0.9 -1.6 0.9 1.6 -0.9 1.6z" fill="#6e4f33" opacity="0.8" transform="translate(2.6 0)" />
          </pattern>
          <linearGradient id={`${k}-sheen`} x1="0" y1="0" x2="1" y2="1">
            <stop offset="0" stopColor="#fff" stopOpacity="0.35" />
            <stop offset="0.5" stopColor="#fff" stopOpacity="0" />
          </linearGradient>
        </defs>
        {/* Griff: Leder (Stufe 1–19) bzw. Bambus (ab 20) */}
        {t >= 2 ? (
          <path d={`M${-w * 0.32} ${by} C${-w * 0.36} -4 ${w * 0.36} -4 ${w * 0.32} ${by}`} fill="none" stroke="#a8662c" strokeWidth="4.2" strokeLinecap="round" />
        ) : (
          <path d={`M${-w * 0.3} ${by} C${-w * 0.32} -2 ${w * 0.32} -2 ${w * 0.3} ${by}`} fill="none" stroke="#5a3a22" strokeWidth="3" strokeLinecap="round" />
        )}
        {t >= 2 && <path d={`M${-w * 0.26} ${by - 9} l1.5 0 M${w * 0.22} ${by - 9} l1.5 0 M-1 ${by - 13} l1.5 0`} stroke="#6e3f17" strokeWidth="1.4" strokeLinecap="round" />}
        {/* Korpus */}
        <path
          d={`M${-w / 2} ${by + 2} Q${-w / 2} ${by} ${-w / 2 + 3} ${by} H${w / 2 - 3} Q${w / 2} ${by} ${w / 2} ${by + 2} L${w / 2 + 2} ${by + hgt - 3} Q${w / 2 + 2} ${by + hgt} ${w / 2 - 2} ${by + hgt} H${-w / 2 + 2} Q${-w / 2 - 2} ${by + hgt} ${-w / 2 - 2} ${by + hgt - 3} Z`}
          fill={`url(#${k}-mono)`}
          stroke={O}
          strokeWidth="2"
          strokeLinejoin="round"
        />
        {/* Klappe in braunem Leder */}
        <path d={`M${-w / 2} ${by + 1} H${w / 2} L${w / 2 - 2} ${by + hgt * 0.45} Q0 ${by + hgt * 0.62} ${-w / 2 + 2} ${by + hgt * 0.45} Z`} fill="#6b3f22" stroke={O} strokeWidth="1.6" strokeLinejoin="round" />
        {/* Web-Streifen grün-rot-grün */}
        {t >= 1 && (
          <g>
            <rect x={-w / 2 - 1.5} y={by + hgt * 0.68} width={w + 3} height="5" fill="#1f6b3a" />
            <rect x={-w / 2 - 1.5} y={by + hgt * 0.68 + 1.6} width={w + 3} height="1.8" fill="#c8273a" />
          </g>
        )}
        {/* Gold-Verschluss: zwei verschlungene Ringe */}
        <g fill="none" stroke={gold} strokeWidth="1.8">
          <circle cx="-2" cy={by + hgt * 0.45} r="2.8" />
          <circle cx="2" cy={by + hgt * 0.45} r="2.8" />
        </g>
        <path d={`M${-w / 2} ${by + 1} H${w / 2} L${w / 2 + 2} ${by + hgt - 3} H${-w / 2 - 2}Z`} fill={`url(#${k}-sheen)`} />
        {/* Kette ab Stufe 20 */}
        {t >= 2 && <path d={`M${w / 2} ${by + 2} q8 10 2 ${hgt}`} fill="none" stroke={gold} strokeWidth="1.6" strokeDasharray="2.2 1.2" />}
        {t === 3 && (
          <g>
            {sparkle(-w / 2 - 3, by - 2, 4)}
            {sparkle(w / 2 + 4, by + hgt - 4, 3)}
          </g>
        )}
      </g>
    ),
  };
}

// ---------------------------------------------------------------------------------------------
// Brillen
// ---------------------------------------------------------------------------------------------
const temples = (a: Anchors, color: string, w = 2) => (
  <g stroke={color} strokeWidth={w} strokeLinecap="round">
    <path d={`M${-a.eye.x - 9} ${a.eye.y - 3} L${-a.head.rx * 0.93} ${a.eye.y - 6}`} />
    <path d={`M${a.eye.x + 9} ${a.eye.y - 3} L${a.head.rx * 0.93} ${a.eye.y - 6}`} />
  </g>
);
function lenses(a: Anchors, shape: (cx: number, cy: number) => string, fill: string, frame: string, fw = 2.2): ReactNode {
  const { x, y } = a.eye;
  return (
    <g>
      {temples(a, frame, fw * 0.9)}
      {[-1, 1].map((s) => (
        <path key={s} d={shape(s * x, y)} fill={fill} stroke={frame} strokeWidth={fw} strokeLinejoin="round" />
      ))}
      <path d={`M${-x + 8} ${y - 2} Q0 ${y - 6} ${x - 8} ${y - 2}`} stroke={frame} strokeWidth={fw} fill="none" strokeLinecap="round" />
      {[-1, 1].map((s) => (
        <path key={`g${s}`} d={`M${s * x - 4} ${y - 4} l3 -2`} stroke="#fff" strokeWidth="1.6" strokeLinecap="round" opacity="0.8" />
      ))}
    </g>
  );
}
const rr = (cx: number, cy: number, w: number, h: number, r: number) =>
  `M${cx - w / 2 + r} ${cy - h / 2} H${cx + w / 2 - r} Q${cx + w / 2} ${cy - h / 2} ${cx + w / 2} ${cy - h / 2 + r} V${cy + h / 2 - r} Q${cx + w / 2} ${cy + h / 2} ${cx + w / 2 - r} ${cy + h / 2} H${cx - w / 2 + r} Q${cx - w / 2} ${cy + h / 2} ${cx - w / 2} ${cy + h / 2 - r} V${cy - h / 2 + r} Q${cx - w / 2} ${cy - h / 2} ${cx - w / 2 + r} ${cy - h / 2}Z`;
const circ = (cx: number, cy: number, r: number) => `M${cx - r} ${cy} a${r} ${r} 0 1 0 ${2 * r} 0 a${r} ${r} 0 1 0 ${-2 * r} 0Z`;

// Läufer-Schildbrille: ein durchgehendes Verspiegelungsglas, oben Rahmen, unten randlos, Nasen-Aussparung
const runShield = (a: Anchors, k: string, t: number, frame: string, stops: string[], accent?: string) => {
  const { x, y } = a.eye;
  const L = x + 14, top = y - 10, bot = y + 8;
  const g = stops;
  return (
    <g>
      <defs>
        <linearGradient id={`${k}-rs`} x1="0" y1="0" x2="1" y2="0.6">
          {g.map((c, i) => <stop key={i} offset={i / (g.length - 1)} stopColor={c} />)}
        </linearGradient>
      </defs>
      {temples(a, t === 3 ? GOLD : frame, 2.6)}
      <path
        d={`M${-L} ${top + 1} Q0 ${top - 3} ${L} ${top + 1} L${L - 2} ${bot - 3} Q${x + 6} ${bot + 3} 4.5 ${y + 3} Q0 ${y - 1} -4.5 ${y + 3} Q${-x - 6} ${bot + 3} ${-L + 2} ${bot - 3}Z`}
        fill={`url(#${k}-rs)`}
        stroke="#2a2a30"
        strokeWidth="1.6"
        strokeLinejoin="round"
      />
      <path d={`M${-L - 1} ${top + 1.5} Q0 ${top - 3.5} ${L + 1} ${top + 1.5}`} fill="none" stroke={t === 3 ? GOLD : frame} strokeWidth={t >= 2 ? 4.2 : 3.4} strokeLinecap="round" />
      {t >= 1 && <path d={`M-3 ${top - 0.6} H3`} stroke={accent ?? "#2a2a30"} strokeWidth="2.2" strokeLinecap="round" />}
      <path d={`M${-x - 6} ${top + 4} l7 -1 M${x - 3} ${top + 3.4} l6 0`} stroke="#fff" strokeWidth="1.6" strokeLinecap="round" opacity="0.75" />
      {t >= 2 && <path d={`M${-x - 2} ${bot - 4} l4 -5 M${x + 1} ${bot - 4} l4 -5`} stroke="#fff" strokeWidth="1.1" strokeLinecap="round" opacity="0.5" />}
      {t === 3 && sparkle(L - 1, top - 2, 3, GOLD_L)}
    </g>
  );
};

// ---------------------------------------------------------------------------------------------
// Tattoos (Tinte auf dem Oberarm)
// ---------------------------------------------------------------------------------------------
const INK = "#24336b";
function armTattoo(c: Ctx, art: (s: number, t: Ctx["t"]) => ReactNode): Layers {
  const { a, n } = c;
  const p = a.armPts[n === 0 ? 0 : 1];
  const x = lerp(p.sx, p.ex, 0.55);
  const y = lerp(p.sy, p.ey, 0.55);
  const s = Math.max(0.8, a.armW / 15);
  return {
    front: (
      <g transform={`translate(${x} ${y}) rotate(${deg(p.ex - p.sx, p.ey - p.sy) - 90})`} opacity="0.85">
        {art(s, c.t)}
      </g>
    ),
  };
}

// ---------------------------------------------------------------------------------------------
// Haustiere (neben Blitzi am Boden, wachsen mit)
// ---------------------------------------------------------------------------------------------
type PetSpot = { x: number; y: number; size: number; flip: 1 | -1; air: boolean };
/** Liegt der Punkt auf Blitzis Körper (Kopf, Ohren, Rumpf, Arme, Beine)? – grobe Umrisse mit etwas Luft */
const onBody = (a: Anchors, px: number, py: number) => {
  const inE = (cx: number, cy: number, rx: number, ry: number) => ((px - cx) / rx) ** 2 + ((py - cy) / ry) ** 2 <= 1;
  const { head: h } = a;
  if (inE(0, h.cy, h.rx + 5, h.ry + 5)) return true;
  // Ohren
  if (py < h.cy - h.ry * 0.4 && py > h.cy - h.ry - 62 && Math.abs(px) < h.rx * 1.25 + 8) return true;
  // Rumpf
  const top = Math.min(a.shoulder.y, h.cy + h.ry * 0.6);
  const wide = Math.max(a.shoulder.x + a.shoulder.r, a.bellyRx, a.chest.rx) + 4;
  if (inE(0, (top + 0) / 2, wide, (0 - top) / 2 + 8)) return true;
  // Arme (Kapsel) und Fäuste
  for (const p of a.armPts) {
    const dx = p.ex - p.sx, dy = p.ey - p.sy;
    const u = Math.max(0, Math.min(1, ((px - p.sx) * dx + (py - p.sy) * dy) / (dx * dx + dy * dy || 1)));
    if (Math.hypot(px - (p.sx + u * dx), py - (p.sy + u * dy)) < a.armW * 0.6 + 6) return true;
    if (Math.hypot(px - p.hx, py - p.hy) < a.armW * 1.1 + 6) return true;
  }
  for (const s of [-1, 1]) {
    if (inE(s * a.thigh.x, a.thigh.y, a.thigh.rx + 4, a.thigh.ry + 4)) return true;
    const f = a.feet[s < 0 ? 0 : 1] ?? a.feet[0];
    if (inE(s * Math.abs(f.x), f.y, f.rx + 4, f.ry + 4)) return true;
  }
  return false;
};

const spotCache = new WeakMap<Anchors, Map<string, PetSpot[]>>();
/** Plätze für alle Haustiere: die ersten zwei direkt neben Blitzi, weitere mit Abstand am Boden –
 *  ist dort kein Platz mehr, schweben sie höher rund um Blitzi (ohne sich oder Blitzi zu überdecken). */
const petSpots = (a: Anchors, t: Ctx["t"], m: number): PetSpot[] => {
  const key = `${t}/${m}`;
  let byKey = spotCache.get(a);
  if (!byKey) spotCache.set(a, (byKey = new Map()));
  const hit = byKey.get(key);
  if (hit) return hit;
  const base = 34 + t * 5;
  const ext = Math.max(a.bellyRx, a.thigh.x + a.thigh.rx, Math.abs(a.feet[0].x) + a.feet[0].rx);
  const first: PetSpot[] = [];
  for (let n = 0; n < Math.min(2, m); n++) {
    const half = 18 * (base / 34);
    const x = Math.min(ext + half + 2, 142 - half) * (n === 0 ? -1 : 1);
    first.push({ x, y: 0, size: base, flip: x < 0 ? 1 : -1, air: false });
  }
  let out = first;
  // Größe der weiteren Tiere: so groß wie möglich, bis alle passen
  for (let size = base * (m <= 4 ? 0.8 : m <= 8 ? 0.68 : 0.58); size >= 12; size *= 0.9) {
    const W = size * 0.95, H = size * 0.95, gap = 3;
    const boxes = first.map((p) => ({ x: p.x, y: p.y, w: base * 1.05, h: base }));
    const free = (x: number, y: number) => {
      if (Math.abs(x) + W / 2 > 139 || y - H < -254) return false;
      for (const b of boxes) if (Math.abs(b.x - x) < (b.w + W) / 2 + gap && Math.abs(b.y - b.h / 2 - (y - H / 2)) < (b.h + H) / 2 + gap) return false;
      for (const fx of [-0.45, 0, 0.45]) for (const fy of [0.05, 0.5, 0.95]) if (onBody(a, x + fx * W, y - fy * H)) return false;
      return true;
    };
    const spots: PetSpot[] = [];
    for (let k = 2; k < m; k++) {
      const side = k % 2 === 0 ? -1 : 1;
      let best: PetSpot | null = null;
      // zuerst am Boden, dann immer höher; je Höhe möglichst nah an Blitzi
      for (let y = 2; y - H >= -254 && !best; y -= 4) {
        for (let d = 0; d <= 140 && !best; d += 3) {
          for (const s of [side, -side]) {
            const x = s * (140 - W / 2 - d);
            if (free(x, y)) {
              best = { x, y, size, flip: x < 0 ? 1 : -1, air: y < -6 };
              break;
            }
          }
        }
      }
      if (!best) break;
      spots.push(best);
      boxes.push({ x: best.x, y: best.y, w: W, h: H });
    }
    if (spots.length === m - 2 || size * 0.9 < 12) {
      out = [...first, ...spots];
      break;
    }
  }
  byKey.set(key, out);
  return out;
};

const petPos = (c: Ctx, scale = 1, w = 14) => {
  if (c.n < 2) {
    const a = c.a;
    const base = 34 + c.t * 5;
    const half = (w + 4) * (base / 34) * scale;
    const ext = Math.max(a.bellyRx, a.thigh.x + a.thigh.rx, Math.abs(a.feet[0].x) + a.feet[0].rx);
    const x = Math.min(ext + half + 2, 142 - half) * (c.n === 0 ? -1 : 1);
    return { x, y: 0, size: base, flip: x < 0 ? 1 : -1, air: false };
  }
  const p = petSpots(c.a, c.t, c.m)[c.n];
  return p ?? { x: 0, y: 0, size: 14, flip: 1 as const, air: false };
};

/** Halsband: ab Stufe 8 rot, ab 20 mit Marke, Stufe 30 in Gold */
const collar = (t: Ctx["t"], x: number, y: number, h: number, rot = 0): ReactNode =>
  t === 0 ? null : (
    <g transform={`translate(${x} ${y}) rotate(${rot})`}>
      <rect x="-1.6" y={-h / 2} width="3.2" height={h} rx="1.5" fill={t === 3 ? GOLD : "#e53935"} stroke={O} strokeWidth="1" />
      {t >= 2 && <circle cx="1.8" cy={h / 2 - 0.5} r="1.7" fill={t === 3 ? GOLD_L : GOLD} stroke={O} strokeWidth="0.8" />}
    </g>
  );

/** Rauchschwaden (steigen auf und verblassen) */
const smoke = (x: number, y: number, big = false): ReactNode => (
  <g stroke="none">
    {[0, 1, 2].map((i) => (
      <g key={i} className="bp-smoke" style={{ ["--bps" as string]: `${i * -0.8}s` }}>
        <circle cx={x + i * 1.2} cy={y - i * 0.5} r={(big ? 2.6 : 1.5) + i * (big ? 0.9 : 0.4)} fill={big ? "#eef3ff" : "#d9d9de"} opacity="0.85" stroke={big ? "#b9c3dd" : "none"} strokeWidth="0.6" />
      </g>
    ))}
  </g>
);

const drawParrot = (t: Ctx["t"], vape = false): ReactNode => (
    <>
      <path d="M-3 -12 L-16 -1 L-12 0 L-1 -9Z" fill="#2b6cb0" />
      <path d="M-4 -11 L-12 -3 L-10 -2.5 L-2 -9Z" fill="#e63b2e" stroke="none" />
      <path d="M-1 -6 v6 M-1 0 l-2 0.5 M-1 0 l2 0.5 M3 -6 v6 M3 0 l-2 0.5 M3 0 l2 0.5" stroke="#6b6b6b" strokeWidth="1.4" />
      <ellipse cx="1" cy="-15" rx="7" ry="10" fill="#e63b2e" transform="rotate(18 1 -15)" />
      <g className="bp-flap"><path d="M-5 -20 q-4 9 1 15 q6 -6 4 -15z" fill="#f2c12e" /><path d="M-6 -12 q-1 4 2 7 q2 -3 1 -6z" fill="#2b6cb0" stroke="none" /></g>
      <g className="bp-head">
        <circle cx="4" cy="-27" r="5.8" fill="#e63b2e" />
        <ellipse cx="6" cy="-27" rx="2.8" ry="2.4" fill="#fff" />
        <g className="bp-blink"><circle cx="6.3" cy="-27.4" r="1" fill={O} stroke="none" /></g>
        <path d="M8.5 -29.5 q5.5 0 5 5.5 q-1.2 -2 -4.5 -1.6z" fill="#efe9dc" />
        <path d="M9 -25.4 q2 0.4 3 1.6" fill="none" strokeWidth="1" />
          {vape && (
            <>
          {/* Vape steckt im Schnabel; gedampft wird erst beim Antippen */}
          <rect x="10.2" y="-26.4" width="8.4" height="2.4" rx="1.1" fill="#6c5ce7" strokeWidth="0.8" />
          <rect x="10.2" y="-26.4" width="2" height="2.4" rx="0.7" fill="#2d2d36" strokeWidth="0.8" />
          {ember("M16.4 -25.8 a0.6 0.6 0 1 0 0.01 0z")}
          {exhale(12, -31, false, true)}
            </>
          )}
      </g>
      {collar(t, 4.5, -21, 6, 80)}
    </>
);
const drawTurtle = (t: Ctx["t"], joint = false): ReactNode => (
    <>
      <ellipse cx="-8" cy="-2.5" rx="3.6" ry="2.6" fill="#7cb342" />
      <ellipse cx="8" cy="-2.5" rx="3.6" ry="2.6" fill="#7cb342" />
      <path d="M-13 -5 l-4 1.5 l4 1z" fill="#7cb342" />
      <g className={joint ? undefined : "bp-peek"} transform={joint ? "translate(4 0)" : undefined}>
        <ellipse cx="13" cy="-8" rx="5" ry="4" fill="#8bc34a" />
        <circle cx="14.8" cy="-9.2" r="1.1" fill={O} stroke="none" />
        <path d="M15.5 -6.8 q1.5 1 2.6 -0.2" fill="none" strokeWidth="0.9" />
      </g>
      <path d="M-14 -4 Q-14 -21 0 -21 Q14 -21 14 -4Z" fill={t === 3 ? GOLD : "#8d6e3f"} />
      <path d="M-6 -4.5 v-6 l6 -4 l6 4 v6 M-6 -10.5 l-6 -2 M6 -10.5 l6 -2 M0 -14.5 v-6" fill="none" stroke={t === 3 ? GOLD_D : "#5d4524"} strokeWidth="1.3" />
      <rect x="-15" y="-5.5" width="30" height="3.4" rx="1.7" fill="#c5e1a5" />
      {t >= 1 && <circle cx="-3" cy="-16" r="1.4" fill="#fff" opacity="0.5" stroke="none" />}
      {t >= 2 && <path d="M8 -15 l1 -2 l1 2 l2 0.4 l-1.6 1.2 l0.6 2 l-2 -1.2 l-2 1.2 l0.6 -2 l-1.6 -1.2z" fill={GOLD} strokeWidth="0.6" />}
    {joint && (
        <>
      {/* Joint + entspannte Augen */}
      <g transform="translate(4 0)">
        <path d="M13.6 -10 q1.2 -0.9 2.3 0" fill="#8bc34a" strokeWidth="0.9" />
        <path d="M16.6 -7.2 L23.5 -8.6 L23.8 -6.6 L16.8 -6.2Z" fill="#fbf7ee" strokeWidth="0.7" />
        {ember("M23.5 -8.6 L24.6 -8.9 L24.9 -6.4 L23.8 -6.6Z", true)}
        {smoke(25.5, -10)}
        {exhale(19, -11, true)}
      </g>
        </>
      )}
    </>
);

const drawBeagle = (t: Ctx["t"]): ReactNode => (
  <>
    <g className="bp-wag"><path d="M-10 -12 Q-16 -16 -15 -23 Q-12 -17 -8.6 -15Z" fill="#fff" /><path d="M-10 -12 Q-14 -14.5 -14.6 -18" fill="none" stroke="#7a4a1e" strokeWidth="2.2" /></g>
    <rect x="-9" y="-8" width="3.6" height="8" rx="1.8" fill="#fff" />
    <rect x="2.4" y="-8" width="3.6" height="8" rx="1.8" fill="#fff" />
    <ellipse cx="-1.5" cy="-11" rx="9.5" ry="6.6" fill="#c98b4a" />
    <path d="M-8.6 -13 Q-3 -19 3 -15.4 Q-1 -12 -8 -10.4Z" fill="#2b2118" stroke="none" />
    <ellipse cx="1" cy="-8.4" rx="6" ry="3.4" fill="#fff" stroke="none" />
    <rect x="-5.6" y="-7.4" width="3.6" height="7.4" rx="1.8" fill="#fff" />
    <rect x="5" y="-7.4" width="3.6" height="7.4" rx="1.8" fill="#fff" />
    <g className="bp-head">
      <circle cx="8" cy="-20" r="6.4" fill="#c98b4a" />
      <path d="M7.6 -26.2 q1 3 0.4 9" fill="none" stroke="#fff" strokeWidth="2.4" />
      <ellipse cx="12.4" cy="-17" rx="3.6" ry="2.8" fill="#fff" />
      <ellipse cx="15.2" cy="-17.8" rx="1.3" ry="1" fill={O} stroke="none" />
      <g className="bp-blink"><circle cx="10.4" cy="-21" r="1.25" fill={O} stroke="none" /></g>
      <path d="M12.6 -15 q1.2 1.2 2.4 0" fill="none" strokeWidth="0.9" />
      <g className="bp-ear"><path d="M4.4 -24 q-5 1 -4 9 q3 2.6 5 -2z" fill="#7a4a1e" /></g>
      {t >= 1 && <path d="M2.6 -14.6 q5 2.6 9.6 0" fill="none" stroke={t === 3 ? GOLD : "#3a6ee8"} strokeWidth="1.8" />}
    </g>
    {/* jedes zweite Antippen: grün kotzen, Fliegen schwirren um die Pfütze */}
    <g className="bp-alt-has">
      <path className="bp-puddle" d="M13 -0.4 q2 -3.2 6 -2.4 q3 -2.6 6.4 -0.4 q3.6 0.2 3 2.4 q-6 1.6 -15.4 0.4z" fill="#7cc219" stroke="#4d7a0c" strokeWidth="0.9" />
      <g className="bp-puddle" stroke="none">
        <circle cx="17" cy="-1.6" r="0.9" fill="#b6e34f" />
        <circle cx="22.4" cy="-2.2" r="1.1" fill="#5c8f0e" />
        <circle cx="25.6" cy="-1" r="0.7" fill="#b6e34f" />
      </g>
      <path className="bp-puke" d="M14.6 -15.4 q4 1 4.6 6 q0.6 4 1.6 8.4 l-3 0 q-0.4 -4 -2 -7.4 q-1.6 -3 -2.6 -4.6z" fill="#8fd41e" stroke="#4d7a0c" strokeWidth="0.9" />
      {[[17, -8], [24, -7], [21, -11]].map(([x, y], i) => (
        <g key={i} className="bp-fly" style={{ animationDelay: `${i * -0.37}s, 0s` }}>
          <ellipse cx={x - 0.9} cy={y - 1} rx="1" ry="0.6" fill="#dff3ff" stroke="#8aa" strokeWidth="0.3" />
          <ellipse cx={x + 0.9} cy={y - 1} rx="1" ry="0.6" fill="#dff3ff" stroke="#8aa" strokeWidth="0.3" />
          <circle cx={x} cy={y} r="0.8" fill="#1d1d22" stroke="none" />
        </g>
      ))}
    </g>
    {/* Antippen: kleiner Freudensprung mit Herz, Schwanz wedelt wild */}
    <path className="bp-heart" d="M10 -31 c-2.4 -2.6 -5 0 -2.6 2.4 l2.6 2.4 l2.6 -2.4 c2.4 -2.4 -0.2 -5 -2.6 -2.4z" fill="#ff5c8a" strokeWidth="0.8" />
  </>
);

const drawPig = (t: Ctx["t"]): ReactNode => (
  <>
    <g className="bp-sway"><path d="M-14.5 -15 q-5 -1 -3.4 -4.4 q2 -2.4 3 0.6 q0.6 2.4 -2.4 2.2" fill="none" stroke="#e07aa0" strokeWidth="1.4" /></g>
    <rect x="-11" y="-6" width="4.6" height="6" rx="2" fill="#f39ab9" />
    <rect x="2" y="-6" width="4.6" height="6" rx="2" fill="#f39ab9" />
    <ellipse cx="-2" cy="-12.5" rx="13.5" ry="11.5" fill="#f7a8c4" />
    <ellipse cx="0" cy="-9" rx="8" ry="6.5" fill="#fcd0df" stroke="none" />
    <rect x="-6" y="-5" width="4.6" height="5" rx="2" fill="#f7a8c4" />
    <rect x="6" y="-5" width="4.6" height="5" rx="2" fill="#f7a8c4" />
    <g className="bp-head">
      <path d="M3 -30 l-1.5 -6 l5 3.4z M11 -31.5 l2.5 -5.6 l1.4 6z" fill="#f39ab9" />
      <circle cx="9" cy="-23" r="8.4" fill="#f7a8c4" />
      <ellipse cx="16" cy="-21.5" rx="3.4" ry="2.8" fill="#f39ab9" />
      <circle cx="15.2" cy="-21.6" r="0.7" fill={O} stroke="none" />
      <circle cx="17" cy="-21.4" r="0.7" fill={O} stroke="none" />
      <g className="bp-blink"><path d="M9.6 -26.4 q1.4 -1.4 2.8 0" fill="none" strokeWidth="1.2" /></g>
      <ellipse cx="6.5" cy="-20" rx="2.3" ry="1.3" fill="#ff6f9a" opacity="0.5" stroke="none" />
      <path d="M12.6 -17.6 q1.6 1 3 -0.2" fill="none" strokeWidth="1" />
    </g>
    {/* Arm mit Bierkrug – beim Antippen ein Schluck */}
    <g className="bp-beer">
      <path d="M6 -15 Q11 -12.5 13 -10.6" fill="none" stroke="#f39ab9" strokeWidth="4.4" />
      <path d="M6 -15 Q11 -12.5 13 -10.6" fill="none" stroke="#f7a8c4" strokeWidth="2.6" />
      <path d="M20.2 -14.4 q3.4 0 3.4 3 q0 3 -3.4 3" fill="none" strokeWidth="1.6" stroke={O} />
      <rect x="13" y="-17" width="7.6" height="10.6" rx="1.2" fill={t === 3 ? GOLD : "#f5b324"} fillOpacity="0.92" />
      <path d="M14.6 -14 v6 M16.8 -14 v6 M19 -14 v6" stroke="#fff" strokeWidth="0.8" opacity="0.55" />
      <path d="M12.6 -16.4 q0.6 -2.6 2.8 -1.8 q1.4 -2 3.4 -0.6 q2 -1 2.4 1.4 q0.4 1.6 -1.4 1.6 h-5.6 q-1.8 0 -1.6 -0.6z" fill="#fffaf0" strokeWidth="1" />
      <circle cx="12.4" cy="-10.6" r="2" fill="#f39ab9" />
    </g>
  </>
);
const drawMouse = (t: Ctx["t"]): ReactNode => (
  <>
    {/* weiße Energy-Dose (generisch, ohne Marke) */}
    <g className="bp-can">
      <rect x="-6" y="-22" width="12" height="21.4" rx="1.6" fill="#fbfbfd" />
      <ellipse cx="0" cy="-22" rx="6" ry="1.4" fill="#d9dbe2" />
      <path d="M-6 -3 h12" stroke="#c9ccd6" strokeWidth="1" />
      <path d="M0.8 -17.4 l-3 5.4 h2.6 l-1.4 5 l4.4 -6.6 h-2.8 l1.8 -3.8z" fill={t === 3 ? GOLD : "#9fd8ff"} strokeWidth="0.8" />
      <path d="M-3.6 -19.6 v15" stroke="#fff" strokeWidth="1.2" opacity="0.9" />
      <g className="bp-drip"><path d="M-2 -24 q0 4 1 6 M1.4 -24 q0 3.4 -0.6 5.4" fill="none" stroke="#c8ecff" strokeWidth="1.4" /></g>
    </g>
    <g className="bp-mouse">
      <g>
        <path d="M-6 -27 q-6 2 -5 10 q1 6 -3 9" fill="none" stroke="#f3a6b8" strokeWidth="1.3" />
        <ellipse cx="0" cy="-28.5" rx="7" ry="5.8" fill="#ffffff" />
        <path className="bp-flex" d="M4 -28 l4 -2.6 M-2 -27 l-3.6 -3" fill="none" stroke="#f3a6b8" strokeWidth="1.6" />
        <circle cx="2" cy="-40" r="3.4" fill="#fff" />
        <circle cx="2" cy="-40" r="1.8" fill="#ffc2d0" stroke="none" />
        <circle cx="8.4" cy="-40.6" r="3.4" fill="#fff" />
        <circle cx="8.4" cy="-40.6" r="1.8" fill="#ffc2d0" stroke="none" />
        <circle cx="5.6" cy="-35" r="5.2" fill="#fff" />
        <path d="M10.4 -34.4 l2.6 1 l-2.6 0.8" fill="#fff" />
        <circle cx="13.2" cy="-33.6" r="0.9" fill="#ff7b8a" strokeWidth="0.6" />
        {/* überdrehte Augen */}
        <circle cx="5" cy="-36" r="2.1" fill="#fff" strokeWidth="1" />
        <circle cx="9" cy="-36.3" r="2" fill="#fff" strokeWidth="1" />
        <g className="bp-jitter">
          <circle cx="5.4" cy="-36.2" r="0.7" fill={O} stroke="none" />
          <circle cx="8.6" cy="-36.6" r="0.7" fill={O} stroke="none" />
        </g>
        <path d="M6.6 -32.2 q2.2 1.8 4.4 0" fill="#fff" strokeWidth="0.9" />
        <path d="M11 -35 l3.4 -1 M11 -34.2 l3.6 0.4" stroke="#bbb" strokeWidth="0.5" />
      </g>
    </g>
  </>
);

/** Glut: glüht beim Antippen auf (long = langer Zug) */
const ember = (d: string, long = false): ReactNode => <path className={long ? "bp-ember bp-ember-long" : "bp-ember"} d={d} fill="#ff5a1f" stroke="none" />;
/** Ausatmen: Rauchwolken aus dem Mund, nur nach dem Antippen (late = verzögert nach langem Zug) */
const exhale = (x: number, y: number, late = false, vapor = false): ReactNode => (
  <g stroke="none" pointerEvents="none">
    {[0, 1, 2, 3].map((i) => (
      <circle
        key={i}
        className={late ? "bp-exhale bp-exhale-late" : "bp-exhale"}
        style={{ animationDelay: `${i * 0.18}s` }}
        cx={x + i * 1.6}
        cy={y - i * 1.2}
        r={(vapor ? 3.2 : 2.4) + i * (vapor ? 1.1 : 0.7)}
        fill={vapor ? "#eef3ff" : "#dcdce2"}
        stroke={vapor ? "#b9c3dd" : "none"}
        strokeWidth="0.6"
      />
    ))}
  </g>
);
/** Namensschild über einem Tier (nicht gespiegelt) */
const petLabel = (name: string, x: number, y: number, s: number): ReactNode => (
  <text x={x} y={y} textAnchor="middle" fontSize={Math.max(6, 7 * s)} fontWeight="800" fill={O} stroke="#fff" strokeWidth={2.4} paintOrder="stroke" style={{ fontFamily: "inherit" }}>
    {name}
  </text>
);
/** Tier-Animation von außen starten (z. B. Abspiel-Knopf in der Prestige-Auswahl) */
export const playPet = (root: Element | null) => {
  const g = root?.querySelector(".bp-tap");
  if (g) g.dispatchEvent(new MouseEvent("click", { bubbles: true }));
};
/** Antippen: Tier wird groß (um seinen Fußpunkt) und spielt seine Aktion ab (CSS-Klasse bp-act) */
const zoomPet = (z: SVGGElement | null, to: number) => {
  if (!z) return;
  const x = Number(z.dataset.x), y = Number(z.dataset.y);
  const from = Number(z.dataset.k ?? 1);
  const t0 = performance.now();
  const step = (now: number) => {
    const f = Math.min(1, (now - t0) / 280);
    const k = from + (to - from) * (1 - (1 - f) * (1 - f));
    z.dataset.k = String(k);
    z.setAttribute("transform", k === 1 ? "" : `translate(${x} ${y}) scale(${k}) translate(${-x} ${-y})`);
    if (f < 1) requestAnimationFrame(step);
  };
  requestAnimationFrame(step);
};
const actTap = (e: React.MouseEvent<SVGGElement>) => {
  e.stopPropagation();
  e.preventDefault();
  const g = e.currentTarget;
  // nach vorne holen, damit das große Tier über den anderen liegt (gleiches Elternelement → React bleibt stabil)
  const host = g.parentNode as SVGGElement | null;
  const parent = host?.parentNode;
  if (host && parent && parent.lastChild !== host) parent.appendChild(host);
  g.classList.remove("bp-act", "bp-alt");
  void g.getBoundingClientRect();
  g.classList.add("bp-act");
  // jedes zweite Antippen: Zweit-Animation (falls das Tier eine hat)
  const n = Number(g.dataset.n ?? 0) + 1;
  g.dataset.n = String(n);
  if (n % 2 === 0 && g.querySelector(".bp-alt-has")) g.classList.add("bp-alt");
  const z = g.querySelector<SVGGElement>(".bp-zoom");
  zoomPet(z, 1.8);
  const old = Number(g.dataset.t);
  if (old) window.clearTimeout(old);
  g.dataset.t = String(
    window.setTimeout(() => {
      g.classList.remove("bp-act", "bp-alt");
      zoomPet(z, 1);
    }, 5200),
  );
};

/** Haustier zeichnen: Grafik in eigenen Koordinaten (schaut nach rechts, Boden bei y = 0, ca. 34 hoch) */
const petItem =
  (draw: (t: Ctx["t"]) => ReactNode, anim: string, scale = 1, w = 14, act = false, label?: string): Item["render"] =>
  (c) => {
    const p = petPos(c, scale, w);
    const s = (p.size / 34) * scale;
    const body = (
      <g transform={`translate(${p.x} ${p.y}) scale(${s * p.flip} ${s})`}>
        <g className={`bp ${anim}`} style={{ ["--bpd" as string]: `${-c.n * 0.37}s` }}>
          <g stroke={O} strokeWidth="1.5" strokeLinejoin="round" strokeLinecap="round">
            {draw(c.t)}
          </g>
        </g>
      </g>
    );
    return {
      front: (
        <g className={p.air ? "bp-float" : undefined} style={p.air ? { ["--bpf" as string]: `${-c.n * 0.53}s` } : undefined}>
          {p.air ? (
            <ellipse cx={p.x} cy={p.y + 2} rx={w * s * 0.8} ry={1.6 + s * 0.6} fill="#9fd3ff" opacity="0.35" />
          ) : (
            <ellipse cx={p.x} cy={p.y + 1} rx={w * s} ry={2.5 + s} fill="#000" opacity="0.1" />
          )}
          {act ? (
            <g className="bp-tap" onClick={actTap} style={{ cursor: "pointer" }}>
              <g className="bp-zoom" data-x={p.x} data-y={p.y}>
                {body}
                {label && petLabel(label, p.x, p.y - (c.t === 3 ? 46 : 36) * s, s)}
              </g>
            </g>
          ) : (
            <>
              {body}
              {label && petLabel(label, p.x, p.y - (c.t === 3 ? 46 : 36) * s, s)}
            </>
          )}
          {c.t === 3 && star(p.x, p.y - 38 * s, 3.5 + s, GOLD, GOLD_D, 0.8)}
        </g>
      ),
    };
  };

// ---------------------------------------------------------------------------------------------
// Frisuren: gezeichnet in Kopf-Einheiten (Kopfmitte = 0, Kopfrand = ±1), dadurch wachsen sie mit jeder Stufe mit.
// Ab Stufe 8 Glanzsträhne, ab 20 farbige Strähne, Stufe 30 mit goldener Haarspange und Glitzer.
// ---------------------------------------------------------------------------------------------
/** Pfad mit gleich dicker Kontur trotz Skalierung */
const P = (d: string, fill: string, stroke: string = O, sw = 2.4, extra: Record<string, unknown> = {}) => (
  <path d={d} fill={fill} stroke={stroke} strokeWidth={sw} strokeLinejoin="round" strokeLinecap="round" vectorEffect="non-scaling-stroke" {...extra} />
);
/** Haarkappe über dem Kopf bis zur Höhe h; edge zeichnet den Haaransatz von rechts nach links zurück */
const skullD = (h: number, R = 1.06, edge?: (x: number) => string) => {
  const x = R * Math.sqrt(Math.max(0, 1 - (h / R) ** 2));
  return `M${-x} ${h} A${R} ${R} 0 0 1 ${x} ${h} ${edge ? edge(x) : "Z"}`;
};
/** Zackiger Pony von rechts nach links */
const zig = (n: number, h: number, depth: number) => (x: number) => {
  let d = "";
  for (let i = 1; i <= n; i++) {
    const xi = x - (2 * x * i) / n;
    const xm = x - (2 * x * (i - 0.5)) / n;
    d += ` L${xm.toFixed(3)} ${(h + depth).toFixed(3)} L${xi.toFixed(3)} ${h}`;
  }
  return d + "Z";
};
/** Gerundeter Haaransatz mit Scheitel bei px */
const part = (h: number, px: number, py: number) => (x: number) => ` Q${(x + px) / 2} ${h - 0.05} ${px} ${py} Q${(-x + px) / 2} ${h - 0.05} ${-x} ${h}Z`;
/** Seil (Dreads, Zöpfe): Kontur + Farbe */
const rope = (d: string, color: string, w: number) => (
  <>
    {P(d, "none", O, w + 2.6)}
    {P(d, "none", color, w)}
  </>
);
const shade = (hex: string, f: number) => {
  const n = parseInt(hex.slice(1), 16);
  const ch = (v: number) => Math.round(Math.min(255, Math.max(0, f > 0 ? v + (255 - v) * f : v * (1 + f))));
  return `rgb(${ch(n >> 16)},${ch((n >> 8) & 255)},${ch(n & 255)})`;
};

type HairDraw = { back?: ReactNode; front: ReactNode };
const hairItem =
  (color: string, streak: string, draw: (c: string, t: Ctx["t"]) => HairDraw, opts: { shine?: boolean; mid?: boolean } = {}): Item["render"] =>
  ({ a, t }) => {
    const g = (n: ReactNode) => <g transform={`translate(0 ${a.head.cy}) scale(${a.head.rx} ${a.head.ry})`}>{n}</g>;
    const h = draw(color, t);
    const top = a.head.cy - a.head.ry;
    // „mid“: Haare am Kopf (Afro, Bob, Zöpfe …) liegen vor dem Rumpf, aber hinter dem Kopf – sonst verdecken
    // die breiten Schultern der späten Stufen sie
    return {
      [opts.mid ? "legs" : "back"]: h.back ? g(h.back) : undefined,
      front: (
        <g>
          {g(
            <>
              {h.front}
              {opts.shine !== false && t >= 1 && P("M-0.62 -0.66 Q-0.42 -0.95 -0.05 -1.02", "none", "#fff", 2.2, { opacity: 0.45 })}
              {opts.shine !== false && t >= 2 && P("M0.12 -1.0 Q0.45 -0.9 0.6 -0.62", "none", streak, 3)}
            </>,
          )}
          {t === 3 && (
            <>
              {star(a.head.rx * 0.72, a.head.cy - a.head.ry * 0.72, 4.2, GOLD, GOLD_D, 0.9)}
              {sparkle(-a.head.rx * 0.95, top + 2, 3.2, GOLD_L)}
              {sparkle(a.head.rx * 1.05, top + 10, 2.4, GOLD_L)}
            </>
          )}
        </g>
      ),
    };
  };
const H = (id: string, name: string, color: string, streak: string, draw: (c: string, t: Ctx["t"]) => HairDraw, opts?: { shine?: boolean; mid?: boolean }): Item => ({
  id: `hair-${id}`,
  name,
  cat: "hair",
  slot: "hair",
  hat: true,
  fem: FEM_HAIR.has(id),
  render: hairItem(color, streak, draw, { mid: MID_HAIR.has(id), ...opts }),
});
/** Langhaar-/Frauenfrisuren */
const FEM_HAIR = new Set(["long", "ponytail", "braids", "bob", "bun", "spacebuns", "boxbraids", "blondwaves", "sidebraid"]);

/** Blitzi-Frau: Wimpern, Rouge und – wenn kein Oberteil getragen wird – ein Sport-BH */
function femLayers(a: Anchors, t: Ctx["t"], k: string, hasTop: boolean, hasGlasses: boolean): Layers & { over?: ReactNode } {
  // Gym-Girl-Look: geschwungene Wimpern + Lidstrich, rosiges Rouge, goldene Creolen, Crop-Sport-BH
  const eyeRy = 7.6;
  const lashes = hasGlasses ? null : (
    <g stroke={O} strokeLinecap="round" fill="none">
      {[-1, 1].map((s) => (
        <g key={s}>
          {/* Lidstrich mit kleinem Flügel nach außen */}
          <path d={`M${s * (a.eye.x - 5.5)} ${a.eye.y - eyeRy * 0.55} Q${s * a.eye.x} ${a.eye.y - eyeRy * 1.12} ${s * (a.eye.x + 6.4)} ${a.eye.y - eyeRy * 0.45} L${s * (a.eye.x + 10)} ${a.eye.y - eyeRy * 0.95}`} strokeWidth="2.4" strokeLinejoin="round" />
          {[-62, -32, -8].map((deg, i) => {
            const r = (deg * Math.PI) / 180;
            const x = s * (a.eye.x + Math.cos(r) * 6.2);
            const y = a.eye.y + Math.sin(r) * eyeRy;
            const len = 4.2 + i * 1.4;
            const ex = s * Math.cos(r - 0.35) * len;
            const ey = Math.sin(r - 0.35) * len;
            return <path key={i} d={`M${x} ${y} q${ex * 0.3 + s * 1.2} ${ey * 0.7} ${ex} ${ey}`} strokeWidth="2" />;
          })}
        </g>
      ))}
    </g>
  );
  const blush = [-1, 1].map((s) => (
    <g key={s}>
      <ellipse cx={s * a.head.rx * 0.62} cy={a.eye.y + 11} rx="7" ry="3.8" fill="#ff5c93" opacity="0.42" />
      <circle cx={s * a.head.rx * 0.62 - 2} cy={a.eye.y + 9.6} r="1.1" fill="#fff" opacity="0.8" />
    </g>
  ));
  // goldene Creolen an den Kopfseiten
  const hoops = [-1, 1].map((s) => {
    const x = s * a.head.rx * 0.96;
    const y = a.head.cy + a.head.ry * 0.6;
    return (
      <g key={`o${s}`}>
        <circle cx={x} cy={y + 4.6} r="4.4" fill="none" stroke={GOLD_D} strokeWidth="2.8" />
        <circle cx={x} cy={y + 4.6} r="4.4" fill="none" stroke={GOLD} strokeWidth="1.5" />
      </g>
    );
  });
  const face = <g>{blush}{lashes}{hoops}</g>;
  const y1 = Math.min(a.shoulder.y, a.chest.cy) - 2;
  const lc1 = t === 3 ? "#26262c" : "#b77dff";
  const lc2 = t === 3 ? "#121215" : "#ff6fb1";
  // High-Waist-Leggings passend zum Sport-BH: über Hüfte und Oberschenkel
  const th = a.thigh;
  const hp = a.hips;
  const wb = hp ? hp.cy - hp.ry * 0.62 : th.y - th.ry;
  const lg = `url(#${k}-legg)`;
  const legs = (
    <g>
      <defs>
        <linearGradient id={`${k}-legg`} gradientUnits="userSpaceOnUse" x1="0" y1={wb} x2="0" y2={th.y + th.ry}>
          <stop offset="0" stopColor={lc1} />
          <stop offset="1" stopColor={lc2} />
        </linearGradient>
        <clipPath id={`${k}-legc`}>
          <rect x="-200" y={wb} width="400" height="300" />
        </clipPath>
      </defs>
      {hp && (
        <g clipPath={`url(#${k}-legc)`}>
          <ellipse cx="0" cy={hp.cy} rx={hp.rx} ry={hp.ry} fill={lg} stroke={O} strokeWidth="3" />
        </g>
      )}
      {[-1, 1].map((s) => (
        <ellipse key={s} cx={s * th.x} cy={th.y} rx={th.rx} ry={th.ry} fill={lg} stroke={O} strokeWidth="3" />
      ))}
      {hp && (
        <g clipPath={`url(#${k}-legc)`}>
          {/* Hüfte über die Innenkonturen der Beine legen – ein durchgehendes Stück Stoff */}
          <ellipse cx="0" cy={hp.cy} rx={hp.rx - 1.5} ry={hp.ry - 1.5} fill={lg} />
          <path d={`M${-hp.rx * 0.98} ${wb} H${hp.rx * 0.98}`} stroke={t === 3 ? GOLD : "#fff"} strokeWidth="4" />
          <path d={`M${-hp.rx} ${wb - 2} H${hp.rx}`} stroke={O} strokeWidth="2.4" />
          {/* Po-Rundung angedeutet */}
          {[-1, 1].map((s) => (
            <path key={s} d={`M${s * hp.rx * 0.12} ${hp.cy + hp.ry * 0.85} Q${s * hp.rx * 0.55} ${hp.cy + hp.ry * 0.25} ${s * hp.rx * 0.9} ${hp.cy + hp.ry * 0.3}`} fill="none" stroke={O} strokeWidth="1.8" opacity="0.4" />
          ))}
        </g>
      )}
      {[-1, 1].map((s) => (
        <path key={`st${s}`} d={`M${s * (th.x + th.rx * 0.55)} ${th.y - th.ry * 0.78} Q${s * (th.x + th.rx * 0.98)} ${th.y} ${s * (th.x + th.rx * 0.6)} ${th.y + th.ry * 0.75}`} fill="none" stroke={t === 3 ? GOLD : "#fff"} strokeWidth="2" opacity="0.8" />
      ))}
    </g>
  );
  const y2 = a.chest.cy + Math.max(8, (a.belly.cy - a.chest.cy) * 0.36) + 3;
  const neck = lerp(y1, y2, 0.45);
  const w = Math.max(a.chest.rx, a.bellyRx * 0.7) * 0.55;
  const bust = { x: w * 0.48, y: lerp(neck, y2, 0.5), rx: Math.max(6, w * 0.42), ry: Math.max(4, (y2 - neck) * 0.4) };
  const bustLines = (color: string, op: number) => (
    <g clipPath={`url(#${a.torsoClip})`} fill="none" stroke={color} strokeWidth="2" strokeLinecap="round" opacity={op}>
      {[-1, 1].map((s) => (
        <path key={s} d={`M${s * (bust.x + bust.rx)} ${bust.y} Q${s * bust.x} ${bust.y + bust.ry * 1.4} ${s * (bust.x - bust.rx * 0.85)} ${bust.y + bust.ry * 0.3}`} />
      ))}
    </g>
  );
  if (hasTop) return { front: face, legs, over: <g>{bustLines(O, 0.35)}</g> };
  const gold = t === 3;
  const c1 = gold ? "#26262c" : "#c58cff";
  const c2 = gold ? "#121215" : "#ff6fb1";
  const trim = gold ? GOLD : "#ffffff";
  const clip = `${k}-bra`;
  const grad = `${k}-brag`;
  // tiefer, runder Ausschnitt; schmaler Crop-Top, der den Bauch frei lässt
  const edge = `M-200 ${y1} H${-w} Q0 ${neck + 10} ${w} ${y1} H200`;
  return {
    body: (
      <g clipPath={`url(#${a.torsoClip})`}>
        <defs>
          <linearGradient id={grad} x1="0" y1="0" x2="1" y2="1">
            <stop offset="0" stopColor={c1} />
            <stop offset="1" stopColor={c2} />
          </linearGradient>
          <clipPath id={clip}>
            <path d={`${edge} V${y2} H-200Z`} />
          </clipPath>
        </defs>
        <g clipPath={`url(#${clip})`}>
          <rect x="-200" y={y1 - 10} width="400" height={y2 - y1 + 16} fill={`url(#${grad})`} />
          {[-1, 1].map((s) => <ellipse key={s} cx={s * a.shoulder.x} cy={a.shoulder.y} rx={a.shoulder.r * 1.2} ry={a.shoulder.r * 1.2} fill={a.skin} />)}
          {[-1, 1].map((sd) => (
            <ellipse key={`h${sd}`} cx={sd * bust.x - bust.rx * 0.25} cy={bust.y - bust.ry * 0.3} rx={bust.rx * 0.45} ry={bust.ry * 0.3} fill="#fff" opacity="0.18" />
          ))}
          <rect x="-200" y={y2 - 5} width="400" height="5" fill={trim} />
        </g>
        {bustLines(gold ? GOLD : O, gold ? 0.8 : 0.4)}
        <path d={`M${-w} ${y1} Q0 ${neck + 10} ${w} ${y1}`} stroke={O} strokeWidth="2.4" fill="none" />
        <path d={`M-200 ${y2} H200`} stroke={O} strokeWidth="2.4" />
        {/* dünne Träger, kreuzen im Rücken */}
        {[-1, 1].map((s) => (
          <path key={s} d={`M${s * w} ${y1} L${s * (a.shoulder.x - a.shoulder.r * 0.3)} ${a.shoulder.y - a.shoulder.r * 0.9}`} stroke={c1} strokeWidth="4" strokeLinecap="round" />
        ))}
        {/* kleines Herz-Logo */}
        <path d={heartD(w * 0.62, lerp(neck, y2, 0.62) - 1, gold ? 3.4 : 3)} fill={trim} opacity="0.9" />
        {gold && star(0, lerp(neck + 6, y2 - 6, 0.5), 3.4, GOLD, GOLD_D, 0.8)}
      </g>
    ),
    legs,
    front: face,
  };
}
/** kleines Herz (Mitte oben bei x/y, Größe r) */
const heartD = (x: number, y: number, r: number) =>
  `M${x} ${y + r} C${x - r * 1.7} ${y - r * 0.1} ${x - r * 0.7} ${y - r * 1.3} ${x} ${y - r * 0.35} C${x + r * 0.7} ${y - r * 1.3} ${x + r * 1.7} ${y - r * 0.1} ${x} ${y + r}Z`;
const MID_HAIR = new Set(["afro", "ponytail", "braids", "bob", "mullet"]);

// ---------------------------------------------------------------------------------------------
// Blitzi-Farben: statt eines Items kann man sich eine neue Fellfarbe holen. Muster liegen über dem ganzen Körper
// (Kopf, Arme, Beine) und wachsen mit; auf Stufe 30 glitzert jede Farbe zusätzlich.
// ---------------------------------------------------------------------------------------------
export type Skin = {
  /** Farbverlauf von oben nach unten (oder diagonal) */
  stops: string[];
  diag?: boolean;
  cream: string;
  muscle: string;
  vein: string;
  /** Ohrspitzen */
  tip: string;
  /** Bauchmuskel-Füllung (Stufe 2 / 3) */
  abs: [string, string];
  /** Muster in Körper-Koordinaten (Boden y = 0, Kopf oben bei ca. -270) */
  spots?: (t: Ctx["t"]) => ReactNode;
};
/** Fester Zufall, damit das Muster immer gleich aussieht */
const rng = (seed: number) => () => {
  seed = (seed * 16807) % 2147483647;
  return (seed - 1) / 2147483646;
};
const scatter = (seed: number, n: number, draw: (x: number, y: number, r: () => number, i: number) => ReactNode) => {
  const r = rng(seed);
  return Array.from({ length: n }, (_, i) => draw(-150 + r() * 300, -280 + r() * 290, r, i));
};
const blobD = (x: number, y: number, s: number, r: () => number) => {
  const pts = Array.from({ length: 7 }, (_, i) => {
    const ang = (i / 7) * Math.PI * 2;
    const rad = s * (0.7 + r() * 0.5);
    return [x + Math.cos(ang) * rad, y + Math.sin(ang) * rad * 0.8];
  });
  const m = (p: number[], q: number[]) => [(p[0] + q[0]) / 2, (p[1] + q[1]) / 2];
  const start = m(pts[6], pts[0]);
  let d = `M${start[0].toFixed(1)} ${start[1].toFixed(1)}`;
  pts.forEach((p, i) => {
    const e = m(p, pts[(i + 1) % 7]);
    d += ` Q${p[0].toFixed(1)} ${p[1].toFixed(1)} ${e[0].toFixed(1)} ${e[1].toFixed(1)}`;
  });
  return d + "Z";
};
/** Glitzer auf Stufe 30 */
export const skinGlitter = () => (
  <g fill="#fff">
    {scatter(99, 60, (x, y, r, i) => (
      <path key={i} d={`M${x} ${y - 2.6} L${x + 0.8} ${y - 0.8} L${x + 2.6} ${y} L${x + 0.8} ${y + 0.8} L${x} ${y + 2.6} L${x - 0.8} ${y + 0.8} L${x - 2.6} ${y} L${x - 0.8} ${y - 0.8}Z`} opacity={0.5 + r() * 0.5} />
    ))}
  </g>
);

const C = (id: string, name: string, skin: Skin): Item => ({ id: `color-${id}`, name, cat: "color", slot: "color", skin, render: () => ({}) });
const dark = "rgba(58,41,20,0.4)";

const COLORS: Item[] = [
  C("bubblegum", "Bubblegum-Pink", { stops: ["#ffc2e6", "#ff5cb8"], cream: "#ffe6f5", muscle: "#d63c94", vein: "#b02473", tip: "#8b5cf6", abs: ["#ff9fd4", "#ffc9e8"] }),
  C("mintchoc", "Minz-Schoko", {
    stops: ["#cffff0", "#4fdcac"], cream: "#f0fff9", muscle: "#22a57a", vein: "#178462", tip: "#5b3a22", abs: ["#9cf0d2", "#c4f7e4"],
    spots: () => <g fill="#5b3a22">{scatter(7, 150, (x, y, r, i) => <path key={i} d={`M${x} ${y} l${3 + r() * 3} ${-2 - r() * 3} l${2 + r() * 3} ${3 + r() * 2} z`} />)}</g>,
  }),
  C("ice", "Eisblau", {
    stops: ["#d7f0ff", "#4aa3ff"], cream: "#f0f9ff", muscle: "#2f7fd6", vein: "#1f5fae", tip: "#ffffff", abs: ["#9fd0ff", "#c6e5ff"],
    spots: (t) => <g fill="none" stroke="#fff" strokeWidth="1.2" opacity="0.7">{scatter(11, 14 + t * 6, (x, y, _r, i) => <path key={i} d={`M${x - 4} ${y} h8 M${x} ${y - 4} v8 M${x - 3} ${y - 3} l6 6 M${x + 3} ${y - 3} l-6 6`} />)}</g>,
  }),
  C("grape", "Traube", { stops: ["#dcb8ff", "#8a3ff0"], cream: "#f2e6ff", muscle: "#6a26c4", vein: "#551ca3", tip: "#ffd84a", abs: ["#b98af7", "#d6bcfb"] }),
  C("neon", "Neon-Grün", { stops: ["#f2ff8a", "#6dff2b"], cream: "#fbffd6", muscle: "#3fae00", vein: "#2f8a00", tip: "#ff2bd6", abs: ["#b8ff6a", "#dcff9e"] }),
  C("lava", "Lava", {
    stops: ["#ffd34d", "#ff6a1f", "#b3120a"], cream: "#ffe08a", muscle: "#8a0f08", vein: "#ffd23f", tip: "#2b1a14", abs: ["#ff8a3d", "#ffb24d"],
    spots: (t) => <g fill="none" stroke="#ffe066" strokeWidth={1.4 + t * 0.3} opacity="0.8">{scatter(13, 16, (x, y, r, i) => <path key={i} d={`M${x} ${y} l${6 + r() * 6} ${3 - r() * 6} l${5 + r() * 5} ${4 - r() * 8}`} />)}</g>,
  }),
  C("pickle", "Gewürzgurke", {
    stops: ["#c3e27a", "#5f9a24"], cream: "#e2f3b5", muscle: "#4a7a18", vein: "#3c6514", tip: "#2f5410", abs: ["#9cc94e", "#b9dc72"],
    spots: () => <g>{scatter(17, 80, (x, y, _r, i) => <g key={i}><circle cx={x} cy={y} r="2.2" fill="#4a7a18" /><circle cx={x - 0.6} cy={y - 0.6} r="0.8" fill="#e2f3b5" /></g>)}</g>,
  }),
  C("strawberry", "Erdbeere", {
    stops: ["#ff7b7b", "#d61f3c"], cream: "#ffd0d6", muscle: "#a0122a", vein: "#7d0d20", tip: "#3fa34d", abs: ["#ff5a6e", "#ff8a98"],
    spots: () => <g fill="#ffe066" stroke="#c99a00" strokeWidth="0.5">{scatter(19, 90, (x, y, _r, i) => <ellipse key={i} cx={x} cy={y} rx="1.4" ry="2.2" />)}</g>,
  }),
  C("cow", "Kuh-Muster", {
    stops: ["#ffffff", "#e9e6df"], cream: "#ffffff", muscle: "#b5afa2", vein: "#9a948a", tip: "#ff9fb2", abs: ["#f1eee8", "#f7f5f1"],
    spots: () => <g fill="#2a2a2a">{scatter(23, 90, (x, y, r, i) => <path key={i} d={blobD(x, y, 6 + r() * 8, r)} />)}</g>,
  }),
  C("leopard", "Leopard", {
    stops: ["#f8cd78", "#d9932f"], cream: "#fff1d6", muscle: "#a8661c", vein: "#8a5316", tip: "#2b1a10", abs: ["#efb35a", "#f6c97f"],
    spots: () => (
      <g>
        {scatter(29, 75, (x, y, r, i) => (
          <g key={i}>
            <path d={blobD(x, y, 4 + r() * 2, r)} fill="#b8741f" />
            <path d={`M${x - 6} ${y + 1} q1 -6 6 -6 M${x + 5} ${y - 3} q2 4 -1 7`} fill="none" stroke="#2b1a10" strokeWidth="2.2" strokeLinecap="round" />
          </g>
        ))}
      </g>
    ),
  }),
  C("tiger", "Tiger", {
    stops: ["#ffb347", "#e8730c"], cream: "#fff3e0", muscle: "#a84f05", vein: "#8a3f04", tip: "#1a1a1a", abs: ["#ffa53a", "#ffc070"],
    spots: () => (
      <g fill="#1f1a17">
        {Array.from({ length: 16 }, (_, i) => {
          const y = -270 + i * 18;
          return [-1, 1].map((s) => <path key={`${i}${s}`} d={`M${s * 150} ${y} Q${s * 90} ${y + 4} ${s * (40 + (i % 3) * 14)} ${y + 6} Q${s * 95} ${y + 9} ${s * 150} ${y + 8}Z`} />);
        })}
      </g>
    ),
  }),
  C("camo", "Camouflage", {
    stops: ["#8f9f5e", "#6b7a3f"], cream: "#c2b280", muscle: "#3e4a1c", vein: "#2f3815", tip: "#4b5320", abs: ["#7d8c4c", "#93a35f"],
    spots: () => (
      <g>
        {scatter(31, 40, (x, y, r, i) => <path key={i} d={blobD(x, y, 10 + r() * 8, r)} fill={i % 2 ? "#4b5320" : "#c2b280"} />)}
      </g>
    ),
  }),
  C("galaxy", "Galaxie", {
    stops: ["#5a3bb5", "#1b1150"], cream: "#7a5fd6", muscle: "#a996ff", vein: "#d3b4ff", tip: "#ff6ad5", abs: ["#4a2fa0", "#5f44b8"],
    spots: (t) => (
      <g>
        {scatter(37, 4, (x, y, r, i) => <ellipse key={`n${i}`} cx={x} cy={y} rx={30 + r() * 20} ry={14 + r() * 8} fill={i % 2 ? "#ff6ad5" : "#4fd1ff"} opacity="0.25" />)}
        {scatter(41, 70 + t * 20, (x, y, r, i) => <circle key={i} cx={x} cy={y} r={0.6 + r() * 1.3} fill="#fff" opacity={0.6 + r() * 0.4} />)}
      </g>
    ),
  }),
  C("rainbow", "Regenbogen", { stops: ["#ff5a5a", "#ffa53a", "#ffe14d", "#5ad16b", "#4aa3ff", "#a86bff"], cream: "#ffffffcc", muscle: dark, vein: dark, tip: "#ffffff", abs: ["#ffffff33", "#ffffff55"] }),
  C("holo", "Hologramm", { stops: ["#ffb3f0", "#b3f0ff", "#fff7b3", "#c8b3ff"], diag: true, cream: "#ffffff", muscle: "#9a7bd6", vein: "#7a5bc6", tip: "#5ee7ff", abs: ["#ffffff55", "#ffffff88"] }),
  C("chrome", "Chrom", { stops: ["#f5f7fa", "#aab3c0", "#ffffff", "#7f8999"], diag: true, cream: "#ffffff", muscle: "#5b6575", vein: "#454e5c", tip: "#2f3640", abs: ["#d5dbe3", "#e8ecf1"] }),
  C("bosnia", "Bosnien-Flagge", {
    stops: ["#1d3fc4", "#002395"], cream: "#e8edff", muscle: "#7f9bff", vein: "#a9bcff", tip: "#fecb00", abs: ["#13309f", "#1d3fc4"],
    // Gelbes Dreieck wie auf der Flagge, Sterne entlang der Diagonale – Stufe 8 mehr Sterne, 20 größer, 30 goldener Glanz
    spots: (t) => {
      // Flagge pro Stufe auf die Körperbreite zentriert: Dreieck links oben (0.27) bis rechts (0.77) wie im Original
      const w = [230, 150, 240, 270][t];
      const top = [-215, -235, -275, -295][t];
      const cx = [-35, -30, -10, 0][t];
      const [ax, ay, bx, by] = [cx - 0.2 * w, top, cx + 0.3 * w, 5];
      const n = [7, 8, 9, 11][t];
      const r = [7, 6, 8.5, 9][t];
      return (
        <g>
          <path d={`M${ax} ${ay} H${bx} V${by}Z`} fill="#fecb00" />
          {t === 3 && <path d={`M${ax} ${ay} L${bx} ${by}`} stroke={GOLD_D} strokeWidth="3" opacity="0.7" />}
          {Array.from({ length: n }, (_, i) => {
            const u = (i + 0.5) / n;
            return <g key={i}>{star(ax + u * (bx - ax) - 13, ay + u * (by - ay) + 10, r, t === 3 ? "#fff8d6" : "#fff", t === 3 ? GOLD : "#fff", t === 3 ? 1.2 : 0)}</g>;
          })}
          {t === 3 && scatter(53, 10, (x, y, _r, i) => <g key={`s${i}`}>{sparkle(x, y, 3)}</g>)}
        </g>
      );
    },
  }),
  C("shadow", "Schattenblitz", { stops: ["#4a4a58", "#15151c"], cream: "#33333f", muscle: "#7a7a90", vein: "#9a9ab2", tip: "#ffe14d", abs: ["#3c3c4a", "#4a4a5a"] }),
];

// ---------------------------------------------------------------------------------------------
// Katalog
// ---------------------------------------------------------------------------------------------
const I = (id: string, name: string, cat: ItemCat, slot: Slot, render: Item["render"], hat = false): Item => ({ id, name, cat, slot, render, hat });

const ACT_PETS = new Set(["pet-cat", "pet-parrot-vape", "pet-turtle-joint", "pet-pig-beer", "pet-mouse-energy", "pet-beagle"]);
const ITEMS_RAW: Item[] = [
  // ------------------------------------------------------------- Haustiere (15) – gezeichnet, mit Animation, beliebig viele
  I("pet-dog", "Hund", "pet", "pet", petItem((t) => (
    <>
      <g className="bp-wag"><path d="M-12 -15 Q-20 -19 -18 -29 Q-15 -21 -10 -18Z" fill="#c98b4a" /></g>
      <rect x="-11" y="-11" width="4" height="11" rx="2" fill="#b07636" />
      <rect x="6" y="-11" width="4" height="11" rx="2" fill="#b07636" />
      <ellipse cx="-1" cy="-14" rx="13" ry="7.5" fill="#c98b4a" />
      <path d="M-8 -20 q5 -3 9 0 q-2 4 -9 0z" fill="#8a5a2b" stroke="none" />
      <rect x="-6" y="-11" width="4" height="11" rx="2" fill="#c98b4a" />
      <rect x="10" y="-11" width="4" height="11" rx="2" fill="#c98b4a" />
      <ellipse cx="8" cy="-12" rx="4" ry="4.5" fill="#fff3e0" stroke="none" />
      <g className="bp-head">
        <circle cx="11" cy="-23" r="7.5" fill="#c98b4a" />
        <ellipse cx="17" cy="-20" rx="4.8" ry="3.4" fill="#fff3e0" />
        <ellipse cx="21.3" cy="-21.3" rx="1.7" ry="1.3" fill={O} />
        <path d="M17.5 -17.6 q1.2 3.2 2.8 0" fill="#ff7b8a" strokeWidth="1" />
        <g className="bp-blink"><circle cx="13.5" cy="-25" r="1.4" fill={O} stroke="none" /></g>
        <g className="bp-ear"><path d="M7 -29 q-6 1 -5 9 q3 2 5 -2z" fill="#8a5a2b" /></g>
      </g>
      {collar(t, 6.5, -18, 8, 25)}
    </>
  ), "", 1.1)),
  I("pet-cat", "Katze", "pet", "pet", petItem(() => (
    <>
      <g className="bp-sway"><path d="M-7 -3 Q-20 -2 -19 -15 Q-18 -23 -13 -23 Q-16 -15 -13 -9 Q-11 -6 -6 -6Z" fill="#f4a259" /></g>
      <ellipse cx="-1" cy="-10" rx="9.5" ry="10" fill="#f4a259" />
      <path d="M-9 -14 q3 1.5 5 -1 M-9.5 -9 q3 1.5 5 -1 M-8 -4 q3 1 4 -1" fill="none" stroke="#c66d1e" />
      <rect x="2" y="-9" width="3.6" height="9" rx="1.8" fill="#f4a259" />
      <rect x="6" y="-9" width="3.6" height="9" rx="1.8" fill="#f4a259" />
      <g className="bp-head">
        <path d="M-1 -27 L-2 -37 L4 -31Z M7 -31 L12 -36.5 L11.5 -27Z" fill="#f4a259" />
        <path d="M-0.6 -29 L-1.2 -34 L2 -31Z M8.5 -31 L11 -34 L10.6 -29Z" fill="#ffb3c1" stroke="none" />
        <circle cx="5" cy="-25" r="7.6" fill="#f4a259" />
        <path d="M3 -31 l1 2.4 l1 -2.4" fill="none" stroke="#c66d1e" />
        <g className="bp-blink">
          <ellipse cx="2.3" cy="-25.5" rx="1.2" ry="1.9" fill="#3a7d2c" />
          <ellipse cx="8" cy="-25.5" rx="1.2" ry="1.9" fill="#3a7d2c" />
        </g>
        <path d="M4.4 -22.6 h1.8 l-0.9 1.1z" fill="#ff7b8a" strokeWidth="0.8" />
        <path d="M5.3 -21.5 q-1 1.4 -2.2 0.6 M5.3 -21.5 q1 1.4 2.2 0.6" fill="none" strokeWidth="1" />
        <path d="M-1 -22 l-5 -1 M-1 -21 l-5 1 M11 -22 l5 -1 M11 -21 l5 1" stroke="#7a5a3a" strokeWidth="0.7" />
        {/* Zigarette: Filter steckt mittig im Mund */}
        <g transform="rotate(8 5.3 -20.6)">
          <rect x="5.3" y="-21.4" width="9" height="1.7" rx="0.4" fill="#fff" strokeWidth="0.7" />
          <rect x="5.3" y="-21.4" width="2.6" height="1.7" rx="0.4" fill="#e8a25a" strokeWidth="0.7" />
          {ember("M13.5 -21.4 h1.4 v1.7 h-1.4z")}
        </g>
        {smoke(16, -20.6)}
        {exhale(7, -24)}
      </g>
    </>
  ), "", 1, 14, true)),
  I("pet-fish", "Fisch im Glas", "pet", "pet", petItem((t) => (
    <>
      <path d="M-9.5 -33 A17 17 0 1 0 9.5 -33" fill="#cfeeff" fillOpacity="0.6" stroke="#7fb6d6" strokeWidth="2" />
      <path d="M-15.3 -19.5 Q0 -22.5 15.3 -19.5 A17 17 0 0 1 -15.3 -19.5Z" fill="#5ab3e8" opacity="0.45" stroke="none" />
      <ellipse cx="0" cy="-33" rx="10" ry="2" fill="none" stroke="#7fb6d6" strokeWidth="2" />
      <g className="bp-weed"><path d="M8 -2 q-3 -6 -1 -10 q2 -4 0 -8 M-6 -2 q2 -5 0 -8" stroke="#3f9e4a" strokeWidth="2" fill="none" /></g>
      <ellipse cx="0" cy="-2.5" rx="11" ry="2" fill="#e0c48a" stroke="none" />
      <g className="bp-swim">
        <path d="M-6 -15 C-3 -21 5 -21 7 -15 C5 -9 -3 -9 -6 -15Z" fill={t === 3 ? GOLD : "#ff8a3d"} strokeWidth="1.2" />
        <path d="M-5.5 -15 L-11 -19 L-10 -15 L-11 -11Z" fill={t === 3 ? GOLD_D : "#ff6a1d"} strokeWidth="1.2" />
        <path d="M-1 -19.5 v9" stroke="#fff" strokeWidth="1.6" />
        <circle cx="3.6" cy="-16.2" r="1.2" fill={O} stroke="none" />
      </g>
      <g className="bp-bubble" fill="none" stroke="#fff" strokeWidth="1">
        <circle cx="5" cy="-24" r="1.6" />
        <circle cx="6.5" cy="-28" r="1" />
      </g>
      <path d="M-11 -22 q-3 6 0 12" stroke="#fff" strokeWidth="2" fill="none" opacity="0.7" />
      {t >= 1 && <rect x="-9" y="-36" width="18" height="3" rx="1.5" fill={t === 3 ? GOLD : "#7fb6d6"} strokeWidth="1" />}
    </>
  ), "", 1, 12)),
  I("pet-hamster", "Hamster", "pet", "pet", petItem((t) => (
    <>
      <circle cx="-2" cy="-17" r="3" fill="#e8b06a" />
      <circle cx="5" cy="-17.6" r="3" fill="#e8b06a" />
      <circle cx="5" cy="-17.6" r="1.4" fill="#ffb3c1" stroke="none" />
      <ellipse cx="0" cy="-9" rx="12" ry="9.5" fill="#e8b06a" />
      <ellipse cx="3.5" cy="-5.5" rx="7" ry="5" fill="#fff3e0" stroke="none" />
      <g className="bp-blink"><circle cx="7" cy="-12" r="1.5" fill={O} stroke="none" /></g>
      <circle cx="7.5" cy="-12.5" r="0.5" fill="#fff" stroke="none" />
      <ellipse cx="8.4" cy="-8.4" rx="2.3" ry="1.4" fill="#ff9aa8" opacity="0.7" stroke="none" />
      <circle cx="11.6" cy="-10.2" r="1" fill="#ff7b8a" strokeWidth="0.7" />
      <g className="bp-chew">
        <ellipse cx="9" cy="-5" rx="2" ry="3" fill="#5b5b5b" transform="rotate(25 9 -5)" strokeWidth="1" />
        <path d="M8.6 -7 l0.8 3.8" stroke="#ddd" strokeWidth="0.7" />
        <ellipse cx="7" cy="-3.5" rx="1.8" ry="1.3" fill="#f7c9a0" strokeWidth="1" />
        <ellipse cx="11" cy="-3.5" rx="1.8" ry="1.3" fill="#f7c9a0" strokeWidth="1" />
      </g>
      <ellipse cx="-5" cy="-0.8" rx="3" ry="1.4" fill="#f7c9a0" strokeWidth="1" />
      {collar(t, 1, -14, 7, 80)}
    </>
  ), "bp-breathe", 0.95, 11)),
  I("pet-rabbit", "Kaninchen", "pet", "pet", petItem((t) => (
    <>
      <g className="bp-ear">
        <ellipse cx="4" cy="-30" rx="2.8" ry="8.5" fill="#f1ede6" transform="rotate(-14 4 -30)" />
        <ellipse cx="4" cy="-30" rx="1.2" ry="6" fill="#ffb3c1" stroke="none" transform="rotate(-14 4 -30)" />
      </g>
      <ellipse cx="9" cy="-29" rx="2.8" ry="8.5" fill="#e4ded3" transform="rotate(10 9 -29)" />
      <circle cx="-11" cy="-10" r="3.6" fill="#fff" />
      <ellipse cx="-1" cy="-9" rx="11" ry="9" fill="#f1ede6" />
      <ellipse cx="-4" cy="-1.6" rx="6.5" ry="2.3" fill="#e4ded3" />
      <circle cx="7" cy="-19" r="6.8" fill="#f1ede6" />
      <g className="bp-blink"><circle cx="9.3" cy="-20.5" r="1.4" fill={O} stroke="none" /></g>
      <g className="bp-sniff"><circle cx="13.4" cy="-18.4" r="1" fill="#ff7b8a" strokeWidth="0.8" /></g>
      <path d="M12.5 -17 q-0.5 1.5 -2 1.2" fill="none" strokeWidth="0.9" />
      <ellipse cx="7" cy="-1.6" rx="3" ry="1.8" fill="#f1ede6" />
      {collar(t, 3, -13.5, 7, 75)}
    </>
  ), "bp-hop", 1)),
  I("pet-parrot", "Papagei", "pet", "pet", petItem((t) => drawParrot(t), "", 1.05, 11)),
  I("pet-parrot-vape", "Vape-Papagei", "pet", "pet", petItem((t) => drawParrot(t, true), "", 1.05, 11, true)),
  I("pet-turtle", "Schildkröte", "pet", "pet", petItem((t) => drawTurtle(t), "", 1, 15)),
  I("pet-beagle", "Baby-Beagle Peter", "pet", "pet", petItem((t) => drawBeagle(t), "bp-hop", 0.85, 11, true, "Peter")),
  I("pet-pig-beer", "Bier-Schweinchen", "pet", "pet", petItem((t) => drawPig(t), "", 1.1, 15, true)),
  I("pet-mouse-energy", "Energy-Maus", "pet", "pet", petItem((t) => drawMouse(t), "", 1.05, 9, true)),
  I("pet-turtle-joint", "Chill-Schildkröte", "pet", "pet", petItem((t) => drawTurtle(t, true), "", 1, 15, true)),
  I("pet-frog", "Frosch", "pet", "pet", petItem((t) => (
    <>
      <ellipse cx="-6" cy="-4.5" rx="7.5" ry="5" fill="#4fa84f" />
      <ellipse cx="0" cy="-9" rx="10.5" ry="8" fill="#6fcf6f" />
      <g className="bp-throat"><ellipse cx="5" cy="-5.6" rx="5" ry="3" fill="#eaf7cf" /></g>
      <circle cx="2" cy="-16" r="4" fill="#6fcf6f" />
      <circle cx="8.5" cy="-15.5" r="4" fill="#6fcf6f" />
      <g className="bp-blink">
        <circle cx="2.8" cy="-16.4" r="2" fill={O} stroke="none" />
        <circle cx="9.3" cy="-15.9" r="2" fill={O} stroke="none" />
      </g>
      <circle cx="3.4" cy="-17" r="0.7" fill="#fff" stroke="none" />
      <circle cx="9.9" cy="-16.5" r="0.7" fill="#fff" stroke="none" />
      <path d="M2 -10.5 q6 3.5 11 -1" fill="none" />
      <circle cx="-4" cy="-12" r="1.3" fill="#3f8f3f" stroke="none" />
      <circle cx="-7" cy="-8" r="1" fill="#3f8f3f" stroke="none" />
      <path d="M6 -1 q3 -1 6 0.5 l-1 1 h-5z" fill="#4fa84f" />
      {t >= 1 && <path d="M3 -20 l1.5 -3 l1.5 2 l1.5 -2.5 l1.5 2 l1.5 -3 l1 4 h-8z" fill={t === 3 ? GOLD : "#ffd54f"} strokeWidth="1" />}
    </>
  ), "bp-hop", 1)),
  I("pet-snake", "Schlange", "pet", "pet", petItem((t) => (
    <>
      <ellipse cx="-3" cy="-4.5" rx="13" ry="4.8" fill="#4caf50" />
      <ellipse cx="-3" cy="-9" rx="9.5" ry="4" fill="#5cbf60" />
      <path d="M-12 -5 h3 M-6 -3 h3 M1 -3 h3 M-9 -9.5 h3 M-2 -10 h3" stroke="#ffd54f" strokeWidth="1.6" />
      <g className="bp-sway">
        <path d="M-5 -11 C-6 -19 6 -17 6 -25" stroke={O} strokeWidth="7.5" fill="none" />
        <path d="M-5 -11 C-6 -19 6 -17 6 -25" stroke="#5cbf60" strokeWidth="4.6" fill="none" />
        <ellipse cx="8.5" cy="-26.5" rx="5.5" ry="3.8" fill="#5cbf60" />
        <g className="bp-blink"><circle cx="10" cy="-27.6" r="1.1" fill={O} stroke="none" /></g>
        <g className="bp-tongue"><path d="M13.8 -25.8 h3.6 l1.6 -1.2 M17.4 -25.8 l1.6 1.2" stroke="#e53935" strokeWidth="0.9" fill="none" /></g>
        {t >= 1 && <path d="M5 -29.5 l1.2 -2.5 l1.2 1.6 l1.2 -2.2 l1.2 1.6 l1.2 -2.5 l0.6 3.6z" fill={t === 3 ? GOLD : "#ffd54f"} strokeWidth="0.8" />}
      </g>
    </>
  ), "", 1, 14)),
  I("pet-gecko", "Gecko", "pet", "pet", petItem((t) => (
    <>
      <g className="bp-sway"><path d="M-7 -5 Q-19 -6 -21 -13 Q-17 -9 -7 -2.5Z" fill="#8bc34a" /></g>
      <path d="M-5 -3 l-3 3 M-5 -3 l-1 3 M6 -3 l3 3 M6 -3 l1 3" stroke="#6a9a2a" strokeWidth="1.6" />
      <ellipse cx="0" cy="-5.5" rx="9" ry="4" fill="#9ccc65" />
      <ellipse cx="11" cy="-7" rx="5.5" ry="3.6" fill="#9ccc65" />
      <circle cx="-3" cy="-6" r="1" fill="#ff9800" stroke="none" />
      <circle cx="2" cy="-4.5" r="1" fill="#ff9800" stroke="none" />
      <circle cx="-7" cy="-4" r="0.8" fill="#ff9800" stroke="none" />
      <g className="bp-blink"><circle cx="12" cy="-8.4" r="1.8" fill="#ffd54f" strokeWidth="0.8" /><path d="M12 -9.6 v2.4" stroke={O} strokeWidth="0.8" /></g>
      <path d="M14 -5.6 q1.5 0.6 2.4 -0.6" fill="none" strokeWidth="0.8" />
      {collar(t, 7, -7, 6, 90)}
    </>
  ), "bp-scurry", 1.25, 13)),
  I("pet-budgie", "Wellensittich", "pet", "pet", petItem((t) => (
    <>
      <path d="M-4 -8 L-13 -1 L-11 0 L-3 -6Z" fill="#1e88e5" />
      <path d="M-1 -5 v5 M2 -5 v5" stroke="#8a8a8a" strokeWidth="1.3" />
      <ellipse cx="0" cy="-11" rx="6.2" ry="7.8" fill="#7cd65a" transform="rotate(15 0 -11)" />
      <g className="bp-flap"><path d="M-4 -15 q-3.5 7 2.5 11 q3.5 -4 1.5 -11z" fill="#64b84a" /><path d="M-3.5 -12 q1 0.8 2 0 M-3 -9 q1 0.8 2 0" fill="none" stroke={O} strokeWidth="0.7" /></g>
      <g className="bp-head">
        <circle cx="2.5" cy="-19" r="4.8" fill="#fff176" />
        <path d="M-0.5 -21.5 q1 0.6 2 0 M-0.8 -19.5 q1 0.6 2 0" fill="none" strokeWidth="0.6" />
        <g className="bp-blink"><circle cx="3.8" cy="-19.6" r="1" fill={O} stroke="none" /></g>
        <path d="M5.8 -18.8 q2.3 0 1.8 2.8 q-1.1 -1 -2.3 -1z" fill="#ffb74d" strokeWidth="1" />
        <circle cx="4" cy="-16" r="0.7" fill="#1e88e5" stroke="none" />
      </g>
      {collar(t, 2, -14.5, 5, 80)}
    </>
  ), "bp-hop", 1, 9)),
  I("pet-axolotl", "Axolotl", "pet", "pet", petItem((t) => (
    <g transform="translate(-2 -9)">
      <g className="bp-sway"><path d="M-6 2 C-14 2 -22 -2 -24 -8 C-18 -4 -12 -4 -8 -4Z" fill="#ffb3c7" /></g>
      <ellipse cx="0" cy="2" rx="11" ry="7" fill="#ffc4d4" />
      <path d="M-6 8 l-2 4 M4 8 l2 4" strokeWidth="2.2" />
      <g className="bp-gill"><path d="M3 -6 q-2 -8 -7 -9 q3 5 3 9z M15 -6 q0 -9 5 -12 q-1 6 -2 12z" fill={t === 3 ? GOLD : "#ff7aa2"} /></g>
      <ellipse cx="9" cy="-2" rx="9" ry="7.5" fill="#ffc4d4" />
      <g className="bp-gill"><path d="M19 -9 q4 -3 6 0 M19 -5 q5 -1 6 2 M18 -1 q4 1 4 4" fill="none" stroke={t === 3 ? GOLD : "#ff7aa2"} strokeWidth="2.4" /></g>
      <g className="bp-blink"><circle cx="12" cy="-4" r="1.6" fill={O} stroke="none" /><circle cx="6" cy="-4" r="1.6" fill={O} stroke="none" /></g>
      <path d="M7 1 q2 2 4 0" fill="none" strokeWidth="1.2" />
      {t >= 1 && <circle cx="2" cy="1" r="1.2" fill="#ff9bb7" stroke="none" />}
    </g>
  ), "bp-bob", 1)),
  I("pet-dragon", "Mini-Drache", "pet", "pet", petItem((t) => {
    const body = t === 3 ? GOLD : "#7e57c2";
    return (
      <>
        <g className="bp-flap"><path d="M-2 -21 L-13 -36 L-11 -28 L-18 -30 L-12 -21 L-16 -20 L-4 -15Z" fill={t === 3 ? GOLD_L : "#b39ddb"} /></g>
        <g className="bp-sway"><path d="M-7 -8 Q-18 -6 -19 -14 L-23 -12 L-20 -18.5 L-16.5 -15 Q-15 -10 -6 -12Z" fill={body} /></g>
        <ellipse cx="-4" cy="-2" rx="3.2" ry="2.6" fill={body} />
        <ellipse cx="5" cy="-2" rx="3.2" ry="2.6" fill={body} />
        <ellipse cx="0" cy="-11" rx="8.5" ry="8.5" fill={body} />
        <ellipse cx="3.5" cy="-9.5" rx="4.5" ry="6" fill="#ffd180" />
        <path d="M0.5 -12 h6 M0 -9 h7 M0.5 -6 h6" stroke="#e0a85a" strokeWidth="0.9" />
        <g className="bp-head">
          <path d="M2 -28 l-2.6 -5.6 l3.8 3z M6.5 -29 l0.2 -5.6 l2.4 4.4z" fill="#ffd180" />
          <ellipse cx="6" cy="-23.5" rx="6.8" ry="5.6" fill={body} />
          <ellipse cx="11.5" cy="-21.5" rx="3.8" ry="3.2" fill={body} />
          <circle cx="13.4" cy="-22.6" r="0.6" fill={O} stroke="none" />
          <g className="bp-blink"><circle cx="8" cy="-25" r="1.5" fill={O} stroke="none" /></g>
          <circle cx="8.5" cy="-25.5" r="0.5" fill="#fff" stroke="none" />
          {t >= 2 && <g className="bp-fire"><path d="M15.5 -21 q5 -2 7 0.5 q-3 0.5 -2 2 q-3 -1 -5 -1.2z" fill="#ff7043" stroke="none" /><path d="M16 -21 q3 -1 4.5 0.4 q-2 0.4 -1.4 1.2z" fill="#ffd54f" stroke="none" /></g>}
        </g>
      </>
    );
  }, "bp-hover", 1.1)),
  I("pet-chick", "Küken", "pet", "pet", petItem((t) => (
    <>
      <path d="M-1 -4 v4 M-1 0 l-1.5 0.6 M-1 0 l1.5 0.6 M3 -4 v4 M3 0 l-1.5 0.6 M3 0 l1.5 0.6" stroke="#ff922b" strokeWidth="1.4" />
      <ellipse cx="0" cy="-9.5" rx="8" ry="7.5" fill="#ffe066" />
      <g className="bp-flap"><ellipse cx="-2.5" cy="-9" rx="3.8" ry="2.6" fill="#ffd43b" /></g>
      <g className="bp-peck">
        <circle cx="3.5" cy="-17" r="5.6" fill="#ffe066" />
        <path d="M2.4 -22.2 q-0.5 -3 1.6 -4.2 M3.8 -22.4 q1 -3 3.2 -2.8" fill="none" strokeWidth="1.2" />
        <g className="bp-blink"><circle cx="5.4" cy="-18" r="1.1" fill={O} stroke="none" /></g>
        <path d="M8.4 -17.6 l3.8 1.2 l-3.8 1.2z" fill="#ff922b" strokeWidth="1" />
        <ellipse cx="5" cy="-15" rx="1.4" ry="0.8" fill="#ff9aa8" opacity="0.6" stroke="none" />
        {t >= 1 && <path d="M-0.5 -21.4 a4 4 0 0 1 7 -1.2" fill="none" stroke={t === 3 ? GOLD : "#ff6b6b"} strokeWidth="1.8" />}
      </g>
    </>
  ), "bp-hop", 0.95, 9)),
  I("pet-hedgehog", "Igel", "pet", "pet", petItem((t) => (
    <>
      <ellipse cx="-6" cy="-1" rx="2.6" ry="1.6" fill="#c9a27a" />
      <ellipse cx="6" cy="-1" rx="2.6" ry="1.6" fill="#c9a27a" />
      <path d="M-13 -3 L-15.5 -7.5 L-12 -9 L-14 -13.5 L-9.5 -14 L-10 -18.5 L-5.5 -17 L-3.5 -21.5 L-0.5 -17.5 L3 -20.5 L4.5 -16 L8.5 -17 L8 -12.5 L11 -11.5 L9.5 -6.5 L9 -3Z" fill={t === 3 ? "#a88f4a" : "#7b5a3a"} />
      <path d="M-9 -8 l-3 -2 M-5 -12 l-2 -3 M0 -13 l0 -3.5 M-4 -6 l-3 -1.5 M3 -9 l2 -2.5" fill="none" stroke="#4a3320" strokeWidth="1" />
      <path d="M6 -10.5 Q13 -10 17.5 -5 Q12 -2 5 -3.5Z" fill="#f3d9b1" />
      <g className="bp-sniff"><circle cx="17.5" cy="-5.3" r="1.3" fill={O} stroke="none" /></g>
      <g className="bp-blink"><circle cx="10.5" cy="-7.8" r="1.1" fill={O} stroke="none" /></g>
      <ellipse cx="11" cy="-5" rx="1.4" ry="0.8" fill="#ff9aa8" opacity="0.6" stroke="none" />
      {t >= 1 && <circle cx="-2" cy="-18" r="2" fill={t === 3 ? GOLD : "#e53935"} strokeWidth="1" />}
      {t >= 2 && <path d="M-2 -20 q0.5 -2 2 -2.2" fill="none" stroke="#3f9e4a" strokeWidth="1.2" />}
    </>
  ), "bp-breathe", 1.05, 13)),

  // ------------------------------------------------------------- Brillen (13)
  I("glasses-sun", "Klassische Sonnenbrille", "glasses", "eyes", ({ a, t }) => ({
    front: (
      <g>
        {lenses(a, (cx, cy) => rr(cx, cy + 1, 17, 13, 4), "#1d1d22", "#111", t === 3 ? 3 : 2.4)}
        {t === 3 && [-1, 1].map((s) => <circle key={s} cx={s * (a.eye.x + 9)} cy={a.eye.y - 4} r="2" fill={GOLD} stroke={O} strokeWidth="0.8" />)}
        {t === 3 && sparkle(a.eye.x + 4, a.eye.y - 2, 3, GOLD_L)}
      </g>
    ),
  })),
  I("glasses-sport", "Sportbrille", "glasses", "eyes", ({ a, k, t }) => {
    const { x, y } = a.eye;
    return {
      front: (
        <g>
          <defs>
            <linearGradient id={`${k}-mir`} x1="0" y1="0" x2="1" y2="1">
              <stop offset="0" stopColor={t === 3 ? "#ffe27a" : "#7fd3ff"} />
              <stop offset="0.5" stopColor={t === 3 ? GOLD : "#a855f7"} />
              <stop offset="1" stopColor={t === 3 ? GOLD_D : "#ff5a3c"} />
            </linearGradient>
          </defs>
          {temples(a, "#1d1d22", 2.4)}
          <path
            d={`M${-x - 11} ${y - 7} Q0 ${y - 12} ${x + 11} ${y - 7} L${x + 9} ${y + 6} Q${x} ${y + 9} 3 ${y + 3} Q0 ${y + 1} -3 ${y + 3} Q${-x} ${y + 9} ${-x - 9} ${y + 6}Z`}
            fill={`url(#${k}-mir)`}
            stroke="#1d1d22"
            strokeWidth="2.4"
            strokeLinejoin="round"
          />
          <path d={`M${-x - 5} ${y - 5} l6 -1.5 M${x - 2} ${y - 6} l5 -0.5`} stroke="#fff" strokeWidth="1.6" strokeLinecap="round" opacity="0.8" />
        </g>
      ),
    };
  }),
  I("glasses-run-pink", "Läuferbrille Pink", "glasses", "eyes", ({ a, k, t }) => ({
    front: runShield(a, k, t, "#f4f4f6", ["#e9b3d9", "#d98ad0", "#c9a36a"], "#d98ad0"),
  })),
  I("glasses-run-rainbow", "Läuferbrille Regenbogen", "glasses", "eyes", ({ a, k, t }) => ({
    front: runShield(a, k, t, "#1d1d22", ["#ff5a3c", "#ffd43b", "#4cd964", "#3b8bff", "#a855f7"], "#ff5a3c"),
  })),
  I("glasses-run-rose", "Läuferbrille Rosé", "glasses", "eyes", ({ a, k, t }) => ({
    front: runShield(a, k, t, "#f2b8c6", ["#d9a08f", "#b9766b", "#8a5a52"], "#1d1d22"),
  })),
  I("glasses-heart", "Herzbrille", "glasses", "eyes", ({ a, t }) => ({
    front: lenses(a, (cx, cy) => heart(cx, cy - 0.5, 1.25), "#ff5c93", t === 3 ? GOLD : "#d61f69", 2.2),
  })),
  I("glasses-pixel", "Pixelbrille", "glasses", "eyes", ({ a }) => {
    const { x, y } = a.eye;
    const px = 3;
    const row = (yy: number, x0: number, n: number) => <rect x={x0} y={yy} width={n * px} height={px} fill="#111" />;
    return {
      front: (
        <g shapeRendering="crispEdges">
          {row(y - 6, -x - 10, Math.ceil((2 * x + 20) / px))}
          {[-1, 1].map((s) => (
            <g key={s}>
              {row(y - 3, s * x - 8, 6)}
              {row(y, s * x - 7, 5)}
              {row(y + 3, s * x - 5, 3)}
              <rect x={s * x - 5} y={y - 3} width={px} height={px} fill="#fff" />
              <rect x={s * x - 2} y={y} width={px} height={px} fill="#fff" />
            </g>
          ))}
          {row(y - 6, -a.head.rx * 0.92, 3)}
          {row(y - 6, a.head.rx * 0.92 - 9, 3)}
        </g>
      ),
    };
  }),
  I("glasses-rimless", "Randlose Brille", "glasses", "eyes", ({ a, t }) => ({
    front: lenses(a, (cx, cy) => rr(cx, cy, 17, 13, 6), "rgba(223,243,255,0.35)", t === 3 ? GOLD : "#9aa4b2", 1.2),
  })),
  I("glasses-swim", "Schwimmbrille", "glasses", "eyes", ({ a }) => {
    const { x, y } = a.eye;
    return {
      front: (
        <g>
          <path d={`M${-a.head.rx * 0.98} ${y - 2} L${-x - 8} ${y - 1} M${x + 8} ${y - 1} L${a.head.rx * 0.98} ${y - 2}`} stroke="#2f80ed" strokeWidth="4" strokeLinecap="round" />
          {[-1, 1].map((s) => (
            <g key={s}>
              <ellipse cx={s * x} cy={y} rx="9.5" ry="8.5" fill="#2f80ed" stroke={O} strokeWidth="1.8" />
              <ellipse cx={s * x} cy={y} rx="7" ry="6.2" fill="#9fe0ff" fillOpacity="0.55" />
              <path d={`M${s * x - 4} ${y - 3} l3 -1.5`} stroke="#fff" strokeWidth="1.6" strokeLinecap="round" />
            </g>
          ))}
          <path d={`M${-x + 9} ${y} Q0 ${y - 4} ${x - 9} ${y}`} stroke="#1d4ed8" strokeWidth="2.4" fill="none" />
        </g>
      ),
    };
  }),
  I("glasses-aviator", "Aviator", "glasses", "eyes", ({ a, k }) => {
    const { x, y } = a.eye;
    return {
      front: (
        <g>
          <defs>
            <linearGradient id={`${k}-av`} x1="0" y1="0" x2="0" y2="1">
              <stop offset="0" stopColor="#3b2a1a" />
              <stop offset="1" stopColor="#c08a4a" />
            </linearGradient>
          </defs>
          {lenses(a, (cx, cy) => `M${cx - 9} ${cy - 5} Q${cx} ${cy - 8} ${cx + 9} ${cy - 5} Q${cx + 10} ${cy + 6} ${cx + 1} ${cy + 8} Q${cx - 9} ${cy + 7} ${cx - 9} ${cy - 5}Z`, `url(#${k}-av)`, GOLD_D, 1.6)}
          <path d={`M${-x + 8} ${y - 5.5} H${x - 8}`} stroke={GOLD_D} strokeWidth="1.6" />
        </g>
      ),
    };
  }),
  I("glasses-night", "Nachtsichtbrille", "glasses", "eyes", ({ a, k }) => {
    const { x, y } = a.eye;
    return {
      front: (
        <g>
          <defs>
            <radialGradient id={`${k}-nv`}>
              <stop offset="0" stopColor="#d6ffb0" />
              <stop offset="0.5" stopColor="#4ade80" />
              <stop offset="1" stopColor="#14532d" />
            </radialGradient>
          </defs>
          <path d={`M${-a.head.rx} ${y - 4} Q0 ${y - 12} ${a.head.rx} ${y - 4}`} stroke="#2b2f36" strokeWidth="5" fill="none" />
          <rect x={-x - 10} y={y - 9} width={2 * x + 20} height="14" rx="5" fill="#3a3f47" stroke={O} strokeWidth="1.8" />
          {[-1, 1].map((s) => (
            <g key={s}>
              <ellipse cx={s * x} cy={y} rx="8.5" ry="8.5" fill="#2b2f36" stroke={O} strokeWidth="1.8" />
              <circle cx={s * x} cy={y} r="5.6" fill={`url(#${k}-nv)`} />
              <circle cx={s * x - 1.5} cy={y - 2} r="1.4" fill="#fff" />
            </g>
          ))}
          <rect x="-3" y={y - 12} width="6" height="6" rx="1.5" fill="#2b2f36" />
          <circle cx="0" cy={y - 9} r="1.3" fill="#ef4444" />
        </g>
      ),
    };
  }),
  I("glasses-monocle", "Monokel", "glasses", "eyes", ({ a, t }) => {
    const { x, y } = a.eye;
    const g = t === 3 ? "#ffe27a" : GOLD;
    return {
      front: (
        <g>
          <circle cx={x} cy={y} r="9.5" fill="#e8f6ff" fillOpacity="0.3" stroke={GOLD_D} strokeWidth="3.6" />
          <circle cx={x} cy={y} r="9.5" fill="none" stroke={g} strokeWidth="2" />
          <path d={`M${x - 4} ${y - 5} l3 -1.5`} stroke="#fff" strokeWidth="1.6" strokeLinecap="round" />
          <path d={`M${x + 6} ${y + 7} Q${x + 14} ${y + 26} ${x + 4} ${a.neckY + 8}`} fill="none" stroke={g} strokeWidth="1.4" strokeDasharray="2 1.4" />
          <path d={`M${x - 8} ${y - 13} q8 -5 16 0`} stroke={O} strokeWidth="2.6" fill="none" strokeLinecap="round" />
        </g>
      ),
    };
  }),
  I("glasses-3d", "3D-Brille", "glasses", "eyes", ({ a }) => {
    const { x, y } = a.eye;
    return {
      front: (
        <g>
          {temples(a, "#f4f4f4", 3)}
          <path
            d={`M${-x - 11} ${y - 8} H${x + 11} V${y + 6} H${x + 9} Q${x} ${y + 8} 4 ${y + 4} L0 ${y + 1} L-4 ${y + 4} Q${-x} ${y + 8} ${-x - 9} ${y + 6} H${-x - 11}Z`}
            fill="#f9f9f7"
            stroke="#9aa4b2"
            strokeWidth="1.4"
            strokeLinejoin="round"
          />
          <rect x={-x - 7} y={y - 5} width="14" height="9" rx="2" fill="#ef4444" fillOpacity="0.85" />
          <rect x={x - 7} y={y - 5} width="14" height="9" rx="2" fill="#22d3ee" fillOpacity="0.85" />
        </g>
      ),
    };
  }),

  // ------------------------------------------------------------- Kopfbedeckung (14)
  I(
    "hat-cap",
    "Cap vorwärts",
    "hat",
    "head",
    ({ a, t }) => {
      const g = capGeo(a);
      const col = ["#2f80ed", "#e5484d", "#16a34a", "#f4f4f4"][t];
      return {
        front: (
          <g>
            <path d={`M${-g.half} ${g.base} A${g.rx} ${g.ry} 0 0 1 ${g.half} ${g.base} Z`} fill={col} stroke={O} strokeWidth="2.8" strokeLinejoin="round" />
            <path d={`M0 ${g.top + 1} V${g.base}`} stroke="#000" strokeOpacity="0.25" strokeWidth="1.4" />
            <circle cx="0" cy={g.top + 1.5} r="2.4" fill={col} stroke={O} strokeWidth="1.4" />
            <path d={`M${-g.half - 5} ${g.base} Q0 ${g.base + 20} ${g.half + 5} ${g.base} Q0 ${g.base + 6} ${-g.half - 5} ${g.base} Z`} fill={t === 3 ? GOLD : "#1d1d22"} stroke={O} strokeWidth="2.4" strokeLinejoin="round" />
            {t >= 1 && (
              <g>
                <circle cx="0" cy={lerp(g.top, g.base, 0.55)} r={a.head.rx * 0.22} fill="#fff" stroke={O} strokeWidth="1.2" />
                {bolt(0, lerp(g.top, g.base, 0.55), a.head.rx / 30, t === 3 ? GOLD : "#ffcf33", O, 1)}
              </g>
            )}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-cap-back",
    "Cap rückwärts",
    "hat",
    "head",
    ({ a, t }) => {
      const g = capGeo(a);
      const col = ["#e5484d", "#7c3aed", "#0f766e", "#f4f4f4"][t];
      const by = g.base + 1;
      return {
        back: (
          // Schirm zeigt nach hinten oben
          <path d={`M${-g.half * 0.8} ${g.top + 10} Q0 ${g.top - 20} ${g.half * 0.8} ${g.top + 10} Q0 ${g.top - 2} ${-g.half * 0.8} ${g.top + 10}Z`} fill={t === 3 ? GOLD : "#1d1d22"} stroke={O} strokeWidth="2.4" />
        ),
        front: (
          <g>
            <path d={`M${-g.half} ${by} A${g.rx} ${g.ry} 0 0 1 ${g.half} ${by} Z`} fill={col} stroke={O} strokeWidth="2.8" strokeLinejoin="round" />
            {/* Verschluss-Öffnung hinten */}
            <path d={`M${-a.head.rx * 0.32} ${by} Q0 ${by - a.head.ry * 0.42} ${a.head.rx * 0.32} ${by}Z`} fill={a.skin} stroke={O} strokeWidth="1.8" />
            <rect x={-a.head.rx * 0.36} y={by - a.head.ry * 0.14} width={a.head.rx * 0.72} height="4" rx="2" fill="#1d1d22" />
            <rect x="-3" y={by - a.head.ry * 0.14 - 1} width="6" height="6" rx="1" fill={t === 3 ? GOLD : "#cfd4dc"} stroke={O} strokeWidth="1" />
            <circle cx="0" cy={g.top + 1.5} r="2.4" fill={col} stroke={O} strokeWidth="1.4" />
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-beanie",
    "Beanie",
    "hat",
    "head",
    ({ a, t }) => {
      const g = capGeo(a);
      const col = ["#f97316", "#e5484d", "#2563eb", "#7f1d1d"][t];
      const cuff = g.base - a.head.ry * 0.05;
      const pom = 7 + t * 1.5;
      return {
        front: (
          <g>
            <path d={`M${-g.half - 1} ${cuff} C${-g.half} ${g.top - 6} ${g.half} ${g.top - 6} ${g.half + 1} ${cuff} Z`} fill={col} stroke={O} strokeWidth="2.8" strokeLinejoin="round" />
            {Array.from({ length: 7 }, (_, i) => {
              const xx = (i - 3) * g.half * 0.26;
              return <path key={i} d={`M${xx} ${cuff - 3} Q${xx * 0.8} ${lerp(cuff, g.top, 0.5)} ${xx * 0.4} ${g.top + 2}`} stroke="#000" strokeOpacity="0.15" strokeWidth="1.4" fill="none" />;
            })}
            <rect x={-g.half - 3} y={cuff - 9} width={g.half * 2 + 6} height="12" rx="5" fill={col} stroke={O} strokeWidth="2.4" />
            {Array.from({ length: Math.floor((g.half * 2) / 6.4) }, (_, i) => (
              <path key={i} d={`M${-g.half + 2 + i * 6.4} ${cuff - 7} v8`} stroke="#000" strokeOpacity="0.2" strokeWidth="1.6" />
            ))}
            {t === 3 && bolt(0, cuff - 3, 1, GOLD, O, 0.8)}
            <circle cx="0" cy={g.top - pom * 0.5} r={pom} fill={t === 3 ? GOLD : "#fff"} stroke={O} strokeWidth="2.2" />
          </g>
        ),
      };
    },
    true,
  ),
  I("hat-headband", "Stirnband", "hat", "forehead", ({ a, k, t }) => {
    const y = a.head.cy - a.head.ry * 0.36;
    const col = t === 3 ? GOLD : "#e5484d";
    return {
      front: (
        <g>
          <clipPath id={`${k}-hd`}>
            <ellipse cx="0" cy={a.head.cy} rx={a.head.rx + 1.5} ry={a.head.ry + 1.5} />
          </clipPath>
          <g clipPath={`url(#${k}-hd)`}>
            <path d={`M-60 ${y + 2} Q0 ${y - 6} 60 ${y + 2} V${y + 12} Q0 ${y + 4} -60 ${y + 12}Z`} fill={col} stroke={O} strokeWidth="2" />
            <path d={`M-60 ${y + 4.5} Q0 ${y - 3.5} 60 ${y + 4.5}`} stroke="#fff" strokeWidth="1.4" fill="none" />
            <path d={`M-60 ${y + 9.5} Q0 ${y + 1.5} 60 ${y + 9.5}`} stroke="#fff" strokeWidth="1.4" fill="none" />
          </g>
          {/* Bänder am Hinterkopf */}
          <path d={`M${a.head.rx * 0.92} ${y + 4} q12 2 16 10 q-9 -3 -14 -4 q8 6 9 14 q-8 -8 -12 -14z`} fill={col} stroke={O} strokeWidth="1.6" strokeLinejoin="round" />
        </g>
      ),
    };
  }),
  I(
    "hat-crown",
    "Krone",
    "hat",
    "head",
    ({ a, t, k }) => {
      const w = a.head.rx * (0.78 + t * 0.06);
      const base = a.head.cy - a.head.ry * 0.62;
      const h = a.head.ry * (0.7 + t * 0.1);
      const d = `M${-w} ${base} L${-w * 1.08} ${base - h} L${-w * 0.55} ${base - h * 0.55} L0 ${base - h * 1.15} L${w * 0.55} ${base - h * 0.55} L${w * 1.08} ${base - h} L${w} ${base} Z`;
      return {
        front: (
          <g>
            <defs>
              <linearGradient id={`${k}-g`} x1="0" y1="0" x2="1" y2="1">
                <stop offset="0" stopColor="#fff3b0" />
                <stop offset="0.5" stopColor={GOLD} />
                <stop offset="1" stopColor={GOLD_D} />
              </linearGradient>
            </defs>
            {t >= 1 && <ellipse cx="0" cy={base - 2} rx={w * 0.95} ry={h * 0.35} fill="#b4232a" stroke={O} strokeWidth="1.4" />}
            <path d={d} fill={`url(#${k}-g)`} stroke={O} strokeWidth="2.4" strokeLinejoin="round" />
            <rect x={-w - 1} y={base - 6} width={2 * w + 2} height="8" rx="2" fill={GOLD} stroke={O} strokeWidth="2" />
            {[-1, -0.5, 0, 0.5, 1].map((p, i) => (
              <circle key={i} cx={p * w * 0.8} cy={base - 2} r={i === 2 ? 2.8 : 2} fill={i === 2 ? "#e5484d" : t >= 1 ? "#22c55e" : "#2f80ed"} stroke={O} strokeWidth="0.9" />
            ))}
            {[-1.08, 0, 1.08].map((p, i) => (
              <circle key={`b${i}`} cx={p * w} cy={base - (i === 1 ? h * 1.15 : h)} r="2.6" fill={t >= 2 ? "#fff" : GOLD} stroke={O} strokeWidth="1.2" />
            ))}
            {t === 3 && (
              <g>
                {sparkle(-w * 0.9, base - h * 1.25, 4.5)}
                {sparkle(w * 0.6, base - h * 1.4, 3.5)}
              </g>
            )}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-cowboy",
    "Cowboyhut",
    "hat",
    "head",
    ({ a, t }) => {
      const base = a.head.cy - a.head.ry * 0.5;
      const brim = a.head.rx * 1.7;
      const col = t === 3 ? "#f1e6c8" : "#8b5a2b";
      const dark = t === 3 ? "#cdb98a" : "#6b4220";
      const ch = a.head.ry * 0.95;
      const cw = a.head.rx * 0.82;
      return {
        front: (
          <g stroke={O} strokeWidth="2.4" strokeLinejoin="round">
            <path d={`M${-brim} ${base - 8} Q${-brim * 0.7} ${base + 8} 0 ${base + 7} Q${brim * 0.7} ${base + 8} ${brim} ${base - 8} Q${brim * 0.6} ${base - 1} 0 ${base - 2} Q${-brim * 0.6} ${base - 1} ${-brim} ${base - 8}Z`} fill={dark} />
            <path d={`M${-cw} ${base} C${-cw * 1.05} ${base - ch} ${-cw * 0.4} ${base - ch * 1.1} 0 ${base - ch * 0.85} C${cw * 0.4} ${base - ch * 1.1} ${cw * 1.05} ${base - ch} ${cw} ${base}Z`} fill={col} />
            <path d={`M0 ${base - ch * 0.85} v${ch * 0.25}`} strokeWidth="1.4" opacity="0.5" />
            <path d={`M${-cw * 0.99} ${base - 7} Q0 ${base - 11} ${cw * 0.99} ${base - 7} V${base - 1} Q0 ${base - 4} ${-cw * 0.99} ${base - 1}Z`} fill={t >= 1 ? "#1d1d22" : "#c08a4a"} strokeWidth="1.6" />
            {t >= 2 && star(0, base - 5, 4, GOLD, O, 0.8)}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-chef",
    "Kochmütze",
    "hat",
    "head",
    ({ a, t }) => {
      const base = a.head.cy - a.head.ry * 0.42;
      const w = a.head.rx * 0.82;
      const h = a.head.ry * (1.25 + t * 0.12);
      return {
        front: (
          <g stroke={O} strokeWidth="2.4" strokeLinejoin="round">
            <path
              d={`M${-w} ${base - 6} C${-w * 1.6} ${base - h * 0.8} ${-w * 0.7} ${base - h * 1.15} ${-w * 0.25} ${base - h * 0.95} C${-w * 0.2} ${base - h * 1.3} ${w * 0.5} ${base - h * 1.3} ${w * 0.35} ${base - h * 0.92} C${w * 0.9} ${base - h * 1.15} ${w * 1.55} ${base - h * 0.75} ${w} ${base - 6}Z`}
              fill="#fff"
            />
            <path d={`M${-w * 0.35} ${base - 8} q-2 -12 2 -${h * 0.5} M${w * 0.3} ${base - 8} q3 -12 -1 -${h * 0.5}`} stroke="#d9dde3" strokeWidth="1.4" fill="none" />
            <rect x={-w - 1} y={base - 10} width={2 * w + 2} height="12" rx="3" fill="#fff" />
            {t >= 1 && <path d={`M${-w} ${base - 4} H${w}`} stroke={t === 3 ? GOLD : "#e5484d"} strokeWidth="2.4" />}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-santa",
    "Weihnachtsmütze",
    "hat",
    "head",
    ({ a, t }) => {
      const g = capGeo(a);
      const base = g.base - 2;
      return {
        front: (
          <g stroke={O} strokeWidth="2.4" strokeLinejoin="round">
            <path d={`M${-g.half} ${base} C${-g.half * 0.9} ${g.top - 10} ${g.half * 0.6} ${g.top - 16} ${g.half * 1.55} ${g.top + 10} C${g.half * 1.2} ${g.top + 2} ${g.half * 0.7} ${g.top + 4} ${g.half} ${base}Z`} fill={t === 3 ? GOLD : "#d6262f"} />
            <rect x={-g.half - 4} y={base - 8} width={g.half * 2 + 8} height="12" rx="6" fill="#fff" />
            <circle cx={g.half * 1.58} cy={g.top + 14} r={6 + t} fill="#fff" />
          </g>
        ),
      };
    },
    true,
  ),
  I("hat-mask", "Superheldenmaske", "hat", "eyes", ({ a, t }) => {
    const { x, y } = a.eye;
    const col = t === 3 ? GOLD : "#e5484d";
    const w = x + 14;
    return {
      front: (
        <g>
          <path d={`M${a.head.rx * 0.85} ${y - 2} q14 4 18 16 q-9 -6 -16 -7 q6 6 6 14 q-7 -9 -10 -12z`} fill={col} stroke={O} strokeWidth="1.6" strokeLinejoin="round" />
          <path
            d={`M${-w} ${y - 4} Q${-w + 2} ${y - 12} ${-x} ${y - 11} Q0 ${y - 8} ${x} ${y - 11} Q${w - 2} ${y - 12} ${w} ${y - 4} Q${w} ${y + 9} ${x} ${y + 9} Q4 ${y + 9} 0 ${y + 3} Q-4 ${y + 9} ${-x} ${y + 9} Q${-w} ${y + 9} ${-w} ${y - 4}Z ${circ(-x, y, 6.6)} ${circ(x, y, 6.6)}`}
            fillRule="evenodd"
            fill={col}
            stroke={O}
            strokeWidth="2"
            strokeLinejoin="round"
          />
        </g>
      ),
    };
  }),
  I("hat-lamp", "Stirnlampe", "hat", "forehead", ({ a, k, t }) => {
    const y = a.head.cy - a.head.ry * 0.42;
    return {
      back: (
        <g>
          <defs>
            <linearGradient id={`${k}-beam`} x1="0" y1="1" x2="0" y2="0">
              <stop offset="0" stopColor="#fff6c9" stopOpacity="0.9" />
              <stop offset="1" stopColor="#fff6c9" stopOpacity="0" />
            </linearGradient>
          </defs>
          <path d={`M-5 ${y - 2} L${-30 - t * 6} ${y - 70} L${30 + t * 6} ${y - 70} L5 ${y - 2}Z`} fill={`url(#${k}-beam)`} />
        </g>
      ),
      front: (
        <g>
          <clipPath id={`${k}-hd`}>
            <ellipse cx="0" cy={a.head.cy} rx={a.head.rx + 1.5} ry={a.head.ry + 1.5} />
          </clipPath>
          <g clipPath={`url(#${k}-hd)`}>
            <path d={`M-60 ${y + 3} Q0 ${y - 4} 60 ${y + 3} V${y + 9} Q0 ${y + 2} -60 ${y + 9}Z`} fill="#2b2f36" stroke={O} strokeWidth="1.6" />
          </g>
          <rect x="-9" y={y - 8} width="18" height="12" rx="3.5" fill={t === 3 ? GOLD : "#4b5563"} stroke={O} strokeWidth="2" />
          <circle cx="0" cy={y - 2} r="4.4" fill="#fff6c9" stroke={O} strokeWidth="1.4" />
          <circle cx="-1.2" cy={y - 3.2} r="1.3" fill="#fff" />
        </g>
      ),
    };
  }),
  I(
    "hat-bolt",
    "Blitz-Haarreif",
    "hat",
    "head",
    ({ a, t }) => {
      const top = a.head.cy - a.head.ry;
      const col = t === 3 ? GOLD : "#ffcf33";
      const d = `M${-a.head.rx * 0.92} ${a.head.cy - 2} C${-a.head.rx * 0.95} ${top - 8} ${a.head.rx * 0.95} ${top - 8} ${a.head.rx * 0.92} ${a.head.cy - 2}`;
      return {
        front: (
          <g>
            <path d={d} fill="none" stroke={O} strokeWidth="7" strokeLinecap="round" />
            <path d={d} fill="none" stroke="#ff5a9e" strokeWidth="3.6" strokeLinecap="round" />
            {[-1, 1].map((s) => (
              <g key={s}>
                <path d={`M${s * a.head.rx * 0.35} ${top - 3} q${s * 3} -6 0 -10 q${-s * 3} -4 ${s * 1} -9`} stroke="#4b5563" strokeWidth="1.6" fill="none" />
                {bolt(s * a.head.rx * 0.38, top - 27, 2.2, col, O, 1.4)}
              </g>
            ))}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-bucket",
    "Bucket Hat",
    "hat",
    "head",
    ({ a, k, t }) => {
      const base = a.head.cy - a.head.ry * 0.28;
      const w = a.head.rx * 0.95;
      const col = ["#c9b27c", "#93a36b", "#f4f1ea", "#1d1d22"][t];
      return {
        front: (
          <g stroke={O} strokeWidth="2.4" strokeLinejoin="round">
            <defs>
              <pattern id={`${k}-chk`} width="8" height="8" patternUnits="userSpaceOnUse">
                <rect width="8" height="8" fill={col} />
                <rect width="4" height="4" fill="#000" opacity="0.08" />
                <rect x="4" y="4" width="4" height="4" fill="#000" opacity="0.08" />
              </pattern>
            </defs>
            <path d={`M${-w} ${base - 2} C${-w * 0.95} ${a.head.cy - a.head.ry * 1.2} ${w * 0.95} ${a.head.cy - a.head.ry * 1.2} ${w} ${base - 2}Z`} fill={`url(#${k}-chk)`} />
            <path d={`M${-w - 12} ${base + 9} Q0 ${base + 16} ${w + 12} ${base + 9} L${w} ${base - 3} Q0 ${base + 2} ${-w} ${base - 3}Z`} fill={`url(#${k}-chk)`} />
            <path d={`M${-w - 8} ${base + 6} Q0 ${base + 12} ${w + 8} ${base + 6}`} fill="none" strokeWidth="1" strokeDasharray="2 2" opacity="0.5" />
            {t === 3 && bolt(0, lerp(base, a.head.cy - a.head.ry, 0.5), 1.4, GOLD, O, 1)}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-beret",
    "Barett",
    "hat",
    "head",
    ({ a, t }) => {
      const y = a.head.cy - a.head.ry * 0.72;
      const col = ["#d6262f", "#1d1d22", "#1e3a8a", "#1d1d22"][t];
      return {
        front: (
          <g stroke={O} strokeWidth="2.4" strokeLinejoin="round">
            <path d={`M${-a.head.rx * 0.95} ${y + 4} C${-a.head.rx * 1.25} ${y - 18} ${a.head.rx * 0.9} ${y - 22} ${a.head.rx * 1.18} ${y - 2} C${a.head.rx} ${y + 8} ${-a.head.rx * 0.6} ${y + 10} ${-a.head.rx * 0.95} ${y + 4}Z`} fill={col} />
            <path d={`M${-a.head.rx * 0.8} ${y + 5} Q0 ${y + 11} ${a.head.rx * 0.95} ${y + 2}`} fill="none" strokeWidth="1.4" opacity="0.6" />
            <path d={`M-2 ${y - 15} q1 -6 4 -7`} strokeWidth="2.4" fill="none" strokeLinecap="round" />
            {t >= 1 && <circle cx={a.head.rx * 0.55} cy={y - 4} r="3.4" fill={t === 3 ? GOLD : "#ffcf33"} strokeWidth="1.2" />}
          </g>
        ),
      };
    },
    true,
  ),
  I(
    "hat-helmet",
    "Fahrradhelm",
    "hat",
    "head",
    ({ a, t }) => {
      const g = capGeo(a);
      const base = g.base + 2;
      const col = ["#ef4444", "#2563eb", "#16a34a", GOLD][t];
      return {
        front: (
          <g stroke={O} strokeLinejoin="round">
            <path d={`M${-g.half - 4} ${base} C${-g.half - 4} ${g.top - 14} ${g.half + 8} ${g.top - 14} ${g.half + 8} ${base - 2} Q${g.half} ${base + 4} 0 ${base + 2} Q${-g.half} ${base + 4} ${-g.half - 4} ${base}Z`} fill={col} strokeWidth="2.6" />
            {[-0.5, 0, 0.5].map((p, i) => (
              <path key={i} d={`M${p * g.half - 3} ${g.top + 4} q3 -2 6 0 l-1 ${a.head.ry * 0.35} q-2 1 -4 0z`} fill="#1d1d22" strokeWidth="1.2" />
            ))}
            <path d={`M${-g.half - 2} ${base - 1} Q0 ${base + 4} ${g.half + 6} ${base - 3}`} fill="none" stroke="#fff" strokeOpacity="0.6" strokeWidth="2" />
          </g>
        ),
      };
    },
    true,
  ),

  {
    id: "hat-none",
    name: "Keine Kappe",
    cat: "hat",
    slot: "head",
    hat: true,
    icon: (
      <svg viewBox="0 0 64 64" width="56" height="56" aria-hidden="true">
        <path d="M12 38 A20 19 0 0 1 52 38 Z" fill="#1d1d22" stroke={O} strokeWidth="2.6" strokeLinejoin="round" />
        <path d="M8 38 Q32 50 56 38 Q32 43 8 38Z" fill="#2c2c34" stroke={O} strokeWidth="2.2" strokeLinejoin="round" />
        <circle cx="32" cy="27" r="5" fill="#fff" />
        <circle cx="32" cy="32" r="25" fill="none" stroke="#e53935" strokeWidth="5" />
        <path d="M14.5 14.5 L49.5 49.5" stroke="#e53935" strokeWidth="5" strokeLinecap="round" />
      </svg>
    ),
    render: () => ({}),
  },

  // ------------------------------------------------------------- Frisuren (23)
  H("short", "Kurzhaarschnitt", "#5b3a1e", "#c98b4a", (c) => ({ front: P(skullD(-0.42, 1.05, zig(8, -0.42, 0.13)), c) })),
  H("short-blond", "Blonde Igelfrisur", "#f2d36a", "#fff6cf", (c) => {
    // wenige, kräftige Gel-Spitzen, lässig nach oben rechts geschwungen, unterschiedlich hoch
    const sp: [number, number, number, number][] = [
      // Basis links, Basis rechts, Spitze x, Spitze y
      [-0.98, -0.5, -0.52, -1.34],
      [-0.62, -0.12, 0.02, -1.74],
      [-0.2, 0.32, 0.52, -1.6],
      [0.18, 0.7, 0.96, -1.28],
      [0.5, 0.98, 1.14, -0.86],
    ];
    const by = (x: number) => -Math.sqrt(Math.max(0, 1 - (x / 1.06) ** 2)) * 1.0 + 0.12;
    const dark = shade("#f2d36a", -0.35);
    return {
      // Kopf bleibt eine runde Kugel: die Spitzen kommen nur hinter dem Kopf hervor, keine Haarkante auf der Stirn
      front: null,
      back: (
        <>
          {sp.map(([l, r, tx, ty], i) =>
            P(`M${l} ${by(l).toFixed(3)} Q${((l + tx) / 2 - 0.06).toFixed(3)} ${((by(l) + ty) / 2).toFixed(3)} ${tx} ${ty} Q${((r + tx) / 2 + 0.04).toFixed(3)} ${((by(r) + ty) / 2 + 0.08).toFixed(3)} ${r} ${by(r).toFixed(3)}Z`, c, O, 2.4, { key: `s${i}` }),
          )}
          {sp.slice(0, 4).map(([l, r, tx, ty], i) =>
            P(`M${((l + r) / 2).toFixed(3)} ${(by((l + r) / 2) - 0.05).toFixed(3)} Q${((l + r) / 2 + (tx - (l + r) / 2) * 0.35).toFixed(3)} ${((by((l + r) / 2) + ty) / 2).toFixed(3)} ${(tx - 0.06).toFixed(3)} ${(ty + 0.22).toFixed(3)}`, "none", dark, 1.3, { key: `d${i}` }),
          )}
          {P("M-0.56 -0.8 Q-0.48 -1.0 -0.34 -1.2 M-0.2 -0.9 Q-0.12 -1.2 -0.02 -1.42", "none", "#fffbe8", 2, { opacity: 0.9 })}
        </>
      ),
    };
  }, { shine: false, mid: true }),
  H("undercut", "Undercut", "#2b1d14", "#8a6a4a", (c) => ({
    front: (
      <>
        {P(skullD(-0.42, 1.02), shade(c, 0.2), "none", 0, { opacity: 0.3 })}
        {P("M-0.78 -0.5 Q-0.85 -1.28 0.1 -1.26 Q0.95 -1.24 1.04 -0.56 Q0.62 -0.98 0.08 -0.84 Q-0.42 -0.72 -0.78 -0.5Z", c)}
        {P("M-0.4 -1.0 Q0.1 -1.15 0.6 -0.95", "none", shade(c, 0.3), 1.6)}
      </>
    ),
  })),
  H("mohawk", "Irokese", "#ec4899", "#7c3aed", (c) => ({
    front: (
      <>
        {P(skullD(-0.42, 1.02), "#3a2a20", "none", 0, { opacity: 0.22 })}
        {P("M-0.5 -0.86 L-0.6 -1.35 L-0.3 -1.02 L-0.28 -1.62 L-0.06 -1.06 L0.06 -1.8 L0.2 -1.06 L0.36 -1.62 L0.4 -1.0 L0.64 -1.34 L0.55 -0.84 Q0 -1.08 -0.5 -0.86Z", c)}
      </>
    ),
  })),
  H("afro", "Afro", "#2a1a10", "#6b4a2a", (c) => {
    const bumps = 18;
    let d = "";
    for (let i = 0; i <= bumps; i++) {
      const ang = Math.PI * 0.92 + (Math.PI * 1.16 * i) / bumps;
      const x = Math.cos(ang) * 1.42;
      const y = -0.5 + Math.sin(ang) * 1.32;
      d += i === 0 ? `M${x.toFixed(3)} ${y.toFixed(3)}` : ` A0.16 0.16 0 0 1 ${x.toFixed(3)} ${y.toFixed(3)}`;
    }
    return {
      back: P(d + " Q0 0.55 " + (Math.cos(Math.PI * 0.92) * 1.42).toFixed(3) + " " + (-0.5 + Math.sin(Math.PI * 0.92) * 1.32).toFixed(3) + "Z", c),
      front: P(skullD(-0.5, 1.04, zig(7, -0.5, 0.1)), c),
    };
  }),
  H("curls", "Locken", "#8b4513", "#e09a5a", (c) => ({
    front: (
      <>
        {[-0.9, -0.62, -0.3, 0, 0.3, 0.62, 0.9].map((x, i) => (
          <ellipse key={i} cx={x} cy={-Math.sqrt(Math.max(0, 1.1 - x * x)) - 0.02} rx="0.26" ry="0.24" fill={c} stroke={O} strokeWidth="2.2" vectorEffect="non-scaling-stroke" />
        ))}
        {[-0.78, -0.4, 0, 0.4, 0.78].map((x, i) => (
          <ellipse key={`l${i}`} cx={x} cy={-0.5 - (1 - Math.abs(x)) * 0.12} rx="0.2" ry="0.2" fill={c} stroke={O} strokeWidth="2.2" vectorEffect="non-scaling-stroke" />
        ))}
        {P(skullD(-0.55, 1.02), c, "none")}
        {P("M-0.5 -0.8 q0.1 -0.12 0.2 0 M0.1 -0.95 q0.1 -0.12 0.2 0 M0.5 -0.72 q0.1 -0.12 0.2 0", "none", shade(c, 0.35), 1.5)}
      </>
    ),
  })),
  H("ponytail", "Pferdeschwanz", "#d9a441", "#f6e27a", (c) => ({
    back: P("M0.5 -0.98 Q1.55 -1.15 1.48 -0.1 Q1.44 0.65 1.12 1.1 Q1.1 0.35 0.94 -0.28 Q0.82 -0.7 0.5 -0.78Z", c),
    front: (
      <>
        {P(skullD(-0.45, 1.05, part(-0.45, -0.3, -0.92)), c)}
        {P("M0.74 -0.98 l0.2 0.2 l-0.1 0.12 l-0.22 -0.18z", "#e11d48", O, 1.8)}
      </>
    ),
  })),
  H("bun", "Dutt", "#6b3e26", "#b07a52", (c) => ({
    front: (
      <>
        {P("M0 -1.5 m-0.34 0 a0.34 0.3 0 1 0 0.68 0 a0.34 0.3 0 1 0 -0.68 0", c)}
        {P("M-0.18 -1.55 q0.18 -0.16 0.32 0.02", "none", shade(c, 0.35), 1.5)}
        {P(skullD(-0.42, 1.04, part(-0.42, 0, -0.95)), c)}
        {P("M-0.3 -1.2 q0.3 0.08 0.6 0", "none", "#e11d48", 3)}
      </>
    ),
  })),
  H("manbun", "Man-Bun", "#3b2a1a", "#8a6a4a", (c) => ({
    front: (
      <>
        {P(skullD(-0.42, 1.02), shade(c, 0.2), "none", 0, { opacity: 0.3 })}
        {P("M-0.36 -1.42 a0.26 0.22 0 1 0 0.5 0 a0.26 0.22 0 1 0 -0.5 0", c)}
        {P(skullD(-0.62, 1.05, part(-0.62, 0.2, -0.85)), c)}
        {P("M-0.62 -0.82 Q-0.1 -1.12 0.62 -0.82", "none", shade(c, 0.3), 1.4)}
      </>
    ),
  })),
  H("braids", "Zöpfe", "#c0392b", "#f39c7a", (c) => ({
    back: (
      <>
        {[-1, 1].map((s) => (
          <g key={s}>
            {[0, 1, 2, 3, 4, 5].map((i) => (
              <ellipse key={i} cx={s * (1.0 + (i % 2) * 0.04)} cy={-0.05 + i * 0.27} rx="0.17" ry="0.2" fill={c} stroke={O} strokeWidth="2" vectorEffect="non-scaling-stroke" />
            ))}
            {P(`M${s * 0.88} 1.58 l${s * 0.14} -0.1 l${s * 0.14} 0.1 l${-s * 0.14} 0.12z`, "#2563eb", O, 1.6)}
          </g>
        ))}
      </>
    ),
    front: P(skullD(-0.3, 1.05, part(-0.3, 0, -0.98)), c),
  })),
  H("bob", "Bob", "#1f1f1f", "#7c3aed", (c) => ({
    back: P("M-1.13 -0.2 Q-1.28 -1.32 0 -1.2 Q1.28 -1.32 1.13 -0.2 L1.13 0.58 Q0.98 0.66 0.84 0.56 L-0.84 0.56 Q-0.98 0.66 -1.13 0.58Z", c),
    front: (
      <>
        {P(skullD(-0.3, 1.07, (x) => ` L${x - 0.02} -0.36 L${-x + 0.02} -0.36Z`), c)}
        {[-1, 1].map((s) => (
          <g key={s}>{P(`M${s * 0.84} -0.4 Q${s * 0.95} 0.15 ${s * 0.86} 0.57 L${s * 1.13} 0.58 Q${s * 1.16} 0 ${s * 1.06} -0.5Z`, c)}</g>
        ))}
      </>
    ),
  })),
  H("long", "Lange Haare", "#7b4a2a", "#d9a441", (c) => ({
    back: P("M-1.1 -0.3 Q-1.3 -1.32 0 -1.22 Q1.3 -1.32 1.1 -0.3 Q1.25 1.3 1.4 2.4 Q0.98 2.62 0.62 2.32 L-0.62 2.32 Q-0.98 2.62 -1.4 2.4 Q-1.25 1.3 -1.1 -0.3Z", c),
    front: (
      <>
        {P(skullD(-0.4, 1.06, part(-0.4, 0, -0.92)), c)}
        {[-1, 1].map((s) => (
          <g key={s}>{P(`M${s * 0.86} -0.45 Q${s * 0.98} 0.4 ${s * 0.9} 1.05 L${s * 1.16} 1.0 Q${s * 1.18} 0.1 ${s * 1.06} -0.55Z`, c)}</g>
        ))}
      </>
    ),
  })),
  H("bald", "Glatze mit Glanz", "#ffffff", "#ffffff", (_c, t) => ({
    front: (
      <>
        <ellipse cx="-0.38" cy="-0.7" rx="0.34" ry="0.13" transform="rotate(-28 -0.38 -0.7)" fill="#fff" opacity="0.9" />
        <ellipse cx="-0.05" cy="-0.9" rx="0.07" ry="0.04" fill="#fff" opacity="0.75" />
        {t >= 1 && P("M0.32 -0.98 l0.05 -0.14 l0.05 0.14 l0.14 0.04 l-0.14 0.04 l-0.05 0.14 l-0.05 -0.14 l-0.14 -0.04z", "#fff", "none")}
      </>
    ),
  }), { shine: false }),
  H("sidepart", "Seitenscheitel", "#4a2f1b", "#b07a52", (c) => ({
    front: (
      <>
        {P(skullD(-0.4, 1.05, (x) => ` Q0.3 -0.52 -0.34 -0.86 Q-0.7 -0.62 ${-x} -0.4Z`), c)}
        {P("M-0.36 -0.88 Q-0.32 -1.0 -0.34 -1.06", "none", shade(c, -0.4), 1.6)}
        {P("M-0.1 -0.92 Q0.4 -0.9 0.75 -0.6 M0.0 -0.8 Q0.4 -0.75 0.7 -0.5", "none", shade(c, 0.3), 1.4)}
      </>
    ),
  })),
  H("quiff", "Tolle", "#1c1c1c", "#6b7280", (c) => ({
    front: (
      <>
        {P(skullD(-0.45, 1.03, zig(6, -0.45, 0.08)), c)}
        {P("M-0.72 -0.76 Q-0.82 -1.48 0.2 -1.58 Q0.98 -1.62 1.08 -1.15 Q0.72 -1.3 0.46 -1.1 Q0.92 -0.96 0.96 -0.6 Q0.3 -0.96 -0.72 -0.76Z", c)}
        {P("M-0.4 -1.2 Q0.1 -1.45 0.7 -1.32 M-0.3 -0.95 Q0.2 -1.12 0.7 -0.9", "none", shade(c, 0.35), 1.4)}
      </>
    ),
  })),
  H("spikes", "Blitz-Spikes", "#2563eb", "#7fd3ff", (c) => {
    const n = 10;
    let d = "";
    for (let i = 0; i <= n; i++) {
      const ang = Math.PI * 1.08 + (Math.PI * 0.84 * i) / n;
      const r = i % 2 ? 1.62 : 1.0;
      const x = Math.cos(ang) * r * (i % 2 ? 1 : 1.04);
      const y = Math.sin(ang) * r - 0.05;
      d += `${i === 0 ? "M" : " L"}${x.toFixed(3)} ${y.toFixed(3)}`;
    }
    const x0 = (Math.cos(Math.PI * 1.08) * 1.04).toFixed(3);
    const y0 = (Math.sin(Math.PI * 1.08) - 0.05).toFixed(3);
    return {
      front: (
        <>
          {P(`${d} Q0 -0.6 ${x0} ${y0}Z`, c)}
          {P(skullD(-0.4, 1.05, zig(6, -0.4, 0.14)), c)}
        </>
      ),
    };
  }),
  H("dreads", "Dreads", "#3d2817", "#b8860b", (c) => ({
    back: (
      <>
        {[-1.04, -0.86, -0.64, 0.64, 0.86, 1.04].map((x, i) => (
          <g key={i}>{rope(`M${x * 0.92} -0.6 Q${x * 1.08} 0.4 ${x * 1.02} ${1.3 + (i % 2) * 0.25}`, c, 4.5)}</g>
        ))}
      </>
    ),
    front: (
      <>
        {P(skullD(-0.4, 1.06, zig(9, -0.4, 0.1)), c)}
        {[-1, 1].map((s) => (
          <g key={s}>
            {rope(`M${s * 0.88} -0.5 Q${s * 1.0} 0.2 ${s * 0.94} 0.9`, c, 4.5)}
            {P(`M${s * 0.92} 0.3 h${s * 0.12}`, "none", "#d4a017", 3)}
          </g>
        ))}
      </>
    ),
  })),
  H("boxbraids", "Box Braids", "#1a1a1a", "#d4a017", (c) => ({
    back: (
      <>
        {[-1.1, -0.98, -0.86, -0.74, 0.74, 0.86, 0.98, 1.1].map((x, i) => (
          <g key={i}>
            {rope(`M${x * 0.9} -0.7 Q${x * 1.06} 0.6 ${x * 1.0} ${1.8 + (i % 3) * 0.15}`, c, 2.6)}
            <ellipse cx={x * 1.0} cy={1.84 + (i % 3) * 0.15} rx="0.06" ry="0.08" fill={GOLD} stroke={O} strokeWidth="1.2" vectorEffect="non-scaling-stroke" />
          </g>
        ))}
      </>
    ),
    front: (
      <>
        {P(skullD(-0.4, 1.05, part(-0.4, 0, -0.94)), c)}
        {P("M-0.6 -0.78 Q-0.3 -0.98 0 -0.95 M0.6 -0.78 Q0.3 -0.98 0 -0.95", "none", shade(c, 0.3), 1.2)}
      </>
    ),
  })),
  H("emo", "Emo-Pony", "#3b1f5e", "#a855f7", (c) => ({
    front: (
      <>
        {P(skullD(-0.45, 1.06), c)}
        {P("M0.8 -0.72 Q0.15 -0.62 -0.22 -0.22 Q-0.5 0.0 -0.98 -0.06 Q-1.06 -0.42 -0.9 -0.66Z", c)}
        {P("M0.4 -0.62 Q-0.1 -0.45 -0.5 -0.1", "none", shade(c, 0.35), 1.4)}
      </>
    ),
  })),
  H("mullet", "Vokuhila", "#a0522d", "#e8b06a", (c) => ({
    back: P("M-1.02 -0.3 Q-1.16 0.6 -1.3 1.25 Q-0.95 1.08 -0.72 1.32 L0.72 1.32 Q0.95 1.08 1.3 1.25 Q1.16 0.6 1.02 -0.3Z", c),
    front: P(skullD(-0.45, 1.05, zig(7, -0.45, 0.1)), c),
  })),
  H("spacebuns", "Space Buns", "#f472b6", "#a5f3fc", (c) => ({
    front: (
      <>
        {[-1, 1].map((s) => (
          <g key={s}>
            {P(`M${s * 0.26 - 0.27} -1.2 a0.27 0.25 0 1 0 0.54 0 a0.27 0.25 0 1 0 -0.54 0`, c)}
            {P(`M${s * 0.26 - 0.12} -1.24 q0.12 -0.12 0.22 0.02 q-0.06 0.1 -0.14 0.02`, "none", shade(c, 0.4), 1.4)}
          </g>
        ))}
        {P(skullD(-0.4, 1.05, part(-0.4, 0, -0.95)), c)}
      </>
    ),
  })),

  H("blondwaves", "Blonde Wellen", "#f3d98a", "#fff6cf", (c) => {
    // lange, gewellte Mähne: Wellenkante an beiden Seiten (Kontrollpunkt, Endpunkt je Welle)
    const pts = [0, 1, 2, 3, 4].map((i) => {
      const y = -0.2 + i * 0.5;
      return { cx: 1.42 + (i % 2) * 0.08, cy: y + 0.25, x: 1.2 + (i % 2) * 0.12, y: y + 0.5 };
    });
    const down = pts.map((p) => ` Q${p.cx} ${p.cy} ${p.x} ${p.y}`).join("");
    const startY = [-0.3, ...pts.map((p) => p.y)];
    const startX = [1.1, ...pts.map((p) => p.x)];
    const up = pts
      .map((p, i) => ` Q${-p.cx} ${p.cy} ${-startX[i]} ${startY[i]}`)
      .reverse()
      .join("");
    const last = pts[pts.length - 1];
    return {
      back: P(`M-1.1 -0.3 Q-1.3 -1.34 0 -1.24 Q1.3 -1.34 1.1 -0.3${down} Q0.9 ${last.y + 0.25} 0.55 ${last.y - 0.05} L-0.55 ${last.y - 0.05} Q-0.9 ${last.y + 0.25} ${-last.x} ${last.y}${up}Z`, c),
      front: (
        <>
          {P(skullD(-0.4, 1.07, part(-0.4, -0.35, -0.96)), c)}
          {[-1, 1].map((sd) => (
            <g key={sd}>
              {P(`M${sd * 0.86} -0.45 Q${sd * 1.06} 0.05 ${sd * 0.9} 0.45 Q${sd * 0.8} 0.8 ${sd * 0.98} 1.2 L${sd * 1.22} 1.12 Q${sd * 1.08} 0.8 ${sd * 1.2} 0.45 Q${sd * 1.3} 0 ${sd * 1.06} -0.55Z`, c)}
              {P(`M${sd * 1.0} -0.2 Q${sd * 1.12} 0.2 ${sd * 1.02} 0.6`, "none", shade("#f3d98a", -0.25), 1.4)}
            </g>
          ))}
          {P("M-0.25 -0.98 Q-0.7 -0.85 -0.85 -0.5 M0.1 -1.02 Q0.6 -0.95 0.8 -0.6", "none", "#fff6cf", 2)}
        </>
      ),
    };
  }),
  H("sidebraid", "Blonder Seitenzopf", "#e9b949", "#fff1b0", (c) => ({
    front: (
      <>
        {P(skullD(-0.4, 1.06, part(-0.4, 0.35, -0.95)), c)}
        {P("M0.55 -0.88 Q1.1 -0.7 1.04 -0.05 L0.86 -0.1 Q0.9 -0.55 0.5 -0.72Z", c)}
        {[0, 1, 2, 3, 4, 5, 6].map((i) => (
          <ellipse key={i} cx={0.98 + (i % 2 ? 0.07 : -0.03) + i * 0.02} cy={0.02 + i * 0.27} rx="0.2" ry="0.19" fill={c} stroke={O} strokeWidth="2" vectorEffect="non-scaling-stroke" />
        ))}
        {P("M1.06 1.86 l-0.1 0.3 l0.08 -0.02 l0.06 0.04 l0.06 -0.04 l0.08 0.02z", c, O, 1.8)}
        {P("M0.96 1.84 l-0.16 -0.1 l0 0.2z M1.16 1.84 l0.16 -0.1 l0 0.2z", "#ec4899", O, 1.6)}
        {P("M-0.4 -0.95 Q-0.1 -1.05 0.25 -0.95", "none", "#fff1b0", 2)}
      </>
    ),
  })),
  // ------------------------------------------------------------- Tattoos (10)
  I("tattoo-bolt", "Blitz am Arm", "tattoo", "tattoo", (c) => armTattoo(c, (s, t) => <g transform={`scale(${s})`}>{bolt(0, 0, 1.6, t >= 2 ? "#ffcf33" : "none", INK, 1.6)}</g>)),
  I("tattoo-heart", "Herz", "tattoo", "tattoo", (c) =>
    armTattoo(c, (s, t) => (
      <g transform={`scale(${s})`}>
        <path d={heart(0, 0, 0.95)} fill={t >= 1 ? "#e5484d" : "none"} stroke={INK} strokeWidth="1.6" />
        {t >= 2 && <path d="M-11 3 Q0 -2 11 3 L9 7 Q0 3 -9 7Z" fill="#fff" stroke={INK} strokeWidth="1.2" />}
      </g>
    )),
  ),
  I("tattoo-star", "Stern", "tattoo", "tattoo", (c) => armTattoo(c, (s, t) => <g transform={`scale(${s})`}>{star(0, 0, 7, t >= 1 ? (t === 3 ? GOLD : "#2f80ed") : "none", INK, 1.6)}</g>)),
  I("tattoo-dragon", "Kleiner Drache", "tattoo", "tattoo", (c) =>
    armTattoo(c, (s, t) => (
      <g transform={`scale(${s})`} fill="none" stroke={INK} strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round">
        <path d="M-8 8 C-12 2 -4 -2 0 2 C4 6 10 2 7 -4 C5 -8 0 -8 -1 -5" fill={t >= 2 ? "#16a34a" : "none"} fillOpacity="0.5" />
        <path d="M-1 -5 l-3 -3 m3 3 l1 -4" />
        <path d="M-8 8 l-3 1 1 -3" />
        <path d="M2 1 l2 -4 2 3 M-4 0 l1 -4 2 3" />
        <circle cx="5.5" cy="-5.5" r="0.6" fill={INK} />
      </g>
    )),
  ),
  I("tattoo-wave", "Welle", "tattoo", "tattoo", (c) =>
    armTattoo(c, (s, t) => (
      <g transform={`scale(${s})`} fill="none" stroke={INK} strokeWidth="1.5" strokeLinecap="round">
        <path d="M-9 4 C-6 -6 4 -8 6 -2 C3 -4 0 -2 1 1 C3 4 7 3 9 1" fill={t >= 1 ? "#5ab3e8" : "none"} fillOpacity="0.6" />
        <path d="M-10 7 H10" />
      </g>
    )),
  ),
  I("tattoo-ems", "EMS-Blitz auf der Brust", "tattoo", "chestTattoo", ({ a, t }) => ({
    body: (
      <g opacity="0.85">
        <circle cx="0" cy={a.chest.cy} r={a.chest.rx * 0.3 + 6} fill="none" stroke={INK} strokeWidth="1.8" />
        {bolt(0, a.chest.cy, (a.chest.rx * 0.3 + 6) / 7, t >= 1 ? (t === 3 ? GOLD : "#ffcf33") : "none", INK, 1.6)}
      </g>
    ),
  })),
  I("tattoo-banner", "Banner", "tattoo", "tattoo", (c) =>
    armTattoo(c, (s, t) => (
      <g transform={`scale(${s})`} stroke={INK} strokeWidth="1.2" strokeLinejoin="round">
        <path d="M-12 -2 L-8 -5 L-8 3 L-12 6 L-10 2Z" fill={t >= 1 ? "#e5484d" : "none"} />
        <path d="M12 -2 L8 -5 L8 3 L12 6 L10 2Z" fill={t >= 1 ? "#e5484d" : "none"} />
        <path d="M-9 -5 Q0 -8 9 -5 V3 Q0 0 -9 3Z" fill={t >= 1 ? "#fff" : "none"} />
        <path d="M-5 -2 h10" strokeWidth="1.4" />
      </g>
    )),
  ),
  I("tattoo-tribal", "Tribal-Armband", "tattoo", "tattoo", (c) =>
    armTattoo(c, () => (
      <g transform={`scale(${c.a.armW / 18})`} fill={INK}>
        <path d="M-10 -2 l4 -3 l2 3 l3 -4 l2 4 l3 -4 l2 4 l3 -3 l1 3 v3 l-3 3 l-2 -3 l-3 4 l-2 -4 l-3 4 l-2 -4 l-3 3 l-2 -3z" />
      </g>
    )),
  ),
  I("tattoo-kiss", "Kussmund", "tattoo", "cheek", ({ a }) => ({
    front: (
      <g transform={`translate(${-a.head.rx * 0.62} ${a.head.cy - 4}) rotate(-18)`} opacity="0.9">
        <path d="M-7 0 Q-4 -4 0 -1.5 Q4 -4 7 0 Q3 1 0 0.6 Q-3 1 -7 0Z" fill="#e11d48" />
        <path d="M-7 0.6 Q0 6 7 0.6 Q3 2 0 1.6 Q-3 2 -7 0.6Z" fill="#be123c" />
      </g>
    ),
  })),
  I("tattoo-dumbbell", "Hantel-Tattoo", "tattoo", "tattoo", (c) =>
    armTattoo(c, (s, t) => (
      <g transform={`scale(${s})`} stroke={INK} strokeWidth="1.3" fill={t >= 1 ? (t === 3 ? GOLD : "#9aa4b2") : "none"}>
        <rect x="-6" y="-1" width="12" height="2" />
        <rect x="-10" y="-5" width="4" height="10" rx="1" />
        <rect x="6" y="-5" width="4" height="10" rx="1" />
      </g>
    )),
  ),

  // ------------------------------------------------------------- Props (13)
  I("prop-dumbbell", "Kurzhantel", "prop", "hand", ({ a, t }) => {
    const col = ["#ff5c93", "#2b2f36", "#2b2f36", GOLD][t];
    const pl = Array.from({ length: t + 1 }, (_, i) => i);
    return held(
      a,
      <g stroke={O} strokeWidth="1.6" strokeLinejoin="round">
        <rect x="-20" y="-2.5" width="40" height="5" rx="2" fill="#cfd4dc" />
        {[-1, 1].map((s) => pl.map((i) => <rect key={`${s}${i}`} x={s * (11 + i * 4.5) - 2.5} y={-9 + i * 0.5} width="5.5" height={18 - i} rx="1.6" fill={col} />))}
      </g>,
    );
  }),
  I("prop-kettlebell", "Kettlebell", "prop", "hand", ({ a, t }) => {
    const col = ["#2b2f36", "#2b2f36", "#e5484d", GOLD][t];
    const r = 11 + t;
    return held(
      a,
      <g stroke={O} strokeWidth="2" strokeLinejoin="round">
        <path d={`M-8 ${r * 0.3} C-10 -9 10 -9 8 ${r * 0.3}`} fill="none" stroke={O} strokeWidth="6" />
        <path d={`M-8 ${r * 0.3} C-10 -9 10 -9 8 ${r * 0.3}`} fill="none" stroke={t === 3 ? GOLD_D : "#4b5563"} strokeWidth="3" />
        <circle cx="0" cy={r + 3} r={r} fill={col} />
        <path d={`M-${r * 0.5} ${r - 2} q2 -4 6 -4`} stroke="#fff" strokeOpacity="0.5" strokeWidth="1.8" fill="none" />
        <text x="0" y={r + 7} fontSize="8" fontWeight="800" textAnchor="middle" fill="#fff" stroke="none" fontFamily="system-ui, sans-serif">
          {[8, 16, 24, 32][t]}
        </text>
      </g>,
    );
  }),
  I("prop-rope", "Springseil", "prop", "hand", ({ a, t }) => {
    const [l, r] = a.armPts;
    const col = t === 3 ? GOLD : ["#2f80ed", "#e5484d", "#16a34a"][t];
    const handle = (p: ArmPoints) => (
      <g transform={`translate(${p.hx} ${p.hy}) rotate(${p.side * 10})`}>
        <rect x="-3.5" y="-4" width="7" height="16" rx="3" fill={col} stroke={O} strokeWidth="1.8" />
      </g>
    );
    return {
      back: <path d={`M${l.hx} ${l.hy + 10} C${l.hx - 40} 30 ${r.hx + 40} 30 ${r.hx} ${r.hy + 10}`} fill="none" stroke="#4b5563" strokeWidth="2.2" />,
      front: (
        <g>
          {handle(l)}
          {handle(r)}
          {paw(a, 0)}
          {paw(a, 1)}
        </g>
      ),
    };
  }),
  I("prop-bottle", "Trinkflasche", "prop", "hand", ({ a, t }) => {
    const col = ["#2f80ed", "#16a34a", "#a855f7", GOLD][t];
    return held(
      a,
      <g stroke={O} strokeWidth="1.8" strokeLinejoin="round">
        <rect x="-7" y="-26" width="14" height="36" rx="5" fill={col} />
        <rect x="-5" y="-31" width="10" height="6" rx="2" fill="#1d1d22" />
        <path d="M-2 -31 v-5 h4" fill="none" strokeWidth="2" />
        <rect x="-7" y="-15" width="14" height="8" fill="#fff" opacity="0.9" strokeWidth="1" />
        {bolt(0, -11, 0.7, "#ffcf33", O, 0.8)}
        <path d="M-4 -22 v6" stroke="#fff" strokeOpacity="0.5" strokeWidth="2" />
      </g>,
    );
  }),
  I("prop-shake", "Proteinshake", "prop", "hand", ({ a, t }) =>
    held(
      a,
      <g stroke={O} strokeWidth="1.8" strokeLinejoin="round">
        <path d="M-9 -22 L9 -22 L7 12 Q0 15 -7 12Z" fill="#f6f6f6" fillOpacity="0.9" />
        <path d="M-8.4 -12 L8.4 -12 L7 12 Q0 15 -7 12Z" fill={["#8b5a2b", "#ff8fb8", "#6b4220", "#c58b2b"][t]} stroke="none" />
        <rect x="-10" y="-27" width="20" height="6" rx="2" fill={t === 3 ? GOLD : "#1d1d22"} />
        <rect x="-3" y="-32" width="6" height="5" rx="1.5" fill={t === 3 ? GOLD : "#1d1d22"} />
        <path d="M-5 -19 v6" stroke="#fff" strokeOpacity="0.55" strokeWidth="2" />
      </g>,
    ),
  ),
  I("prop-towel", "Handtuch", "prop", "neck", ({ a, t }) => {
    // Handtuch über der rechten Schulter
    const sx = a.shoulder.x * 0.8;
    const y = a.shoulder.y - a.shoulder.r * 0.7;
    const col = ["#ffffff", "#7fd3ff", "#ff8fb8", GOLD][t];
    const len = Math.max(30, a.chest.cy - y + 34);
    return {
      front: (
        <g stroke={O} strokeWidth="2" strokeLinejoin="round">
          <path d={`M${sx - 20} ${y + 2} Q${sx} ${y - 12} ${sx + 18} ${y + 4} L${sx + 14} ${y + 22} Q${sx + 2} ${y + 10} ${sx - 6} ${y + 9} L${sx - 9} ${y + len} L${sx - 25} ${y + len - 2} Z`} fill={col} />
          <path d={`M${sx - 9.6} ${y + len - 8} L${sx - 25.4} ${y + len - 10}`} stroke={t === 3 ? GOLD_D : "#e5484d"} strokeWidth="2.6" />
          <path d={`M${sx - 9.9} ${y + len - 13} L${sx - 25.6} ${y + len - 15}`} stroke={t === 3 ? GOLD_D : "#e5484d"} strokeWidth="1.4" />
        </g>
      ),
    };
  }),
  I("prop-clipboard", "Klemmbrett", "prop", "hand", ({ a, t }) =>
    held(
      a,
      <g stroke={O} strokeWidth="1.8" strokeLinejoin="round">
        <rect x="-12" y="-30" width="24" height="32" rx="2.5" fill="#b07a45" />
        <rect x="-9" y="-26" width="18" height="25" fill="#fff" strokeWidth="1" />
        <rect x="-5" y="-33" width="10" height="6" rx="1.5" fill={t === 3 ? GOLD : "#9aa4b2"} />
        {[0, 1, 2, 3].map((i) => (
          <g key={i}>
            <path d={`M-6 ${-20 + i * 5} l1.5 1.5 3 -3`} stroke={i < t + 1 ? "#16a34a" : "#cfd4dc"} strokeWidth="1.4" fill="none" />
            <path d={`M-1 ${-20 + i * 5} H6`} stroke="#9aa4b2" strokeWidth="1.2" />
          </g>
        ))}
      </g>,
    ),
  ),
  I("prop-phone", "Handy", "prop", "hand", ({ a, k, t }) =>
    held(
      a,
      <g>
        <defs>
          <linearGradient id={`${k}-scr`} x1="0" y1="0" x2="1" y2="1">
            <stop offset="0" stopColor="#7fd3ff" />
            <stop offset="1" stopColor="#a855f7" />
          </linearGradient>
        </defs>
        <rect x="-8" y="-28" width="16" height="30" rx="3.5" fill={t === 3 ? GOLD : "#1d1d22"} stroke={O} strokeWidth="1.8" />
        <rect x="-6.3" y="-25.5" width="12.6" height="25" rx="2" fill={`url(#${k}-scr)`} />
        <rect x="-2.5" y="-25" width="5" height="1.6" rx="0.8" fill="#1d1d22" />
        {bolt(0, -15, 1, "#ffcf33", O, 0.8)}
      </g>,
    ),
  ),
  I("prop-coffee", "Kaffeebecher", "prop", "hand", ({ a, t }) =>
    held(
      a,
      <g stroke={O} strokeWidth="1.8" strokeLinejoin="round">
        <path d="M-9 -22 L9 -22 L7 6 Q0 8 -7 6Z" fill={t === 3 ? GOLD_L : "#fff"} />
        <path d="M-8.2 -13 L8.2 -13 L7.6 -4 L-7.6 -4Z" fill={t === 3 ? GOLD : "#8b5a2b"} />
        <rect x="-10.5" y="-27" width="21" height="6" rx="2.5" fill={t === 3 ? GOLD : "#3a3f47"} />
        <path d="M-2 -33 q-3 -4 0 -7 q3 -3 0 -6 M4 -32 q-3 -3 0 -6" fill="none" stroke="#9aa4b2" strokeWidth="1.4" strokeLinecap="round" />
      </g>,
    ),
  ),
  I("prop-trophy", "Siegerpokal", "prop", "hand", ({ a, k, t }) =>
    held(
      a,
      <g transform={`scale(${1 + t * 0.1})`} stroke={O} strokeWidth="1.8" strokeLinejoin="round">
        <defs>
          <linearGradient id={`${k}-tg`} x1="0" y1="0" x2="1" y2="0">
            <stop offset="0" stopColor={GOLD_D} />
            <stop offset="0.35" stopColor="#fff1b0" />
            <stop offset="1" stopColor={GOLD} />
          </linearGradient>
        </defs>
        <path d="M-10 -32 q-10 0 -9 8 q1 7 9 7" fill="none" strokeWidth="2.4" />
        <path d="M10 -32 q10 0 9 8 q-1 7 -9 7" fill="none" strokeWidth="2.4" />
        <path d="M-12 -34 H12 Q12 -14 0 -12 Q-12 -14 -12 -34Z" fill={`url(#${k}-tg)`} />
        <rect x="-2.5" y="-13" width="5" height="9" fill={`url(#${k}-tg)`} />
        <rect x="-8" y="-5" width="16" height="9" rx="1.5" fill="#3a2914" />
        {star(0, -25, 4.5, "#fff6c9", GOLD_D, 0.8)}
        {t >= 2 && <circle cx="0" cy="-0.5" r="2" fill="#e5484d" strokeWidth="0.8" />}
      </g>,
      t === 3 ? (
        <g>
          {sparkle(-18, -40, 4)}
          {sparkle(17, -32, 3)}
        </g>
      ) : undefined,
    ),
  ),
  I("prop-gymbag", "Gymbag", "prop", "hand", ({ a, t }) => {
    const col = ["#1d1d22", "#2563eb", "#e5484d", "#1d1d22"][t];
    return held(
      a,
      <g stroke={O} strokeWidth="2" strokeLinejoin="round">
        <path d="M-8 6 C-8 -4 8 -4 8 6" fill="none" strokeWidth="3" />
        <rect x="-20" y="5" width="40" height="20" rx="9" fill={col} />
        <path d="M-20 12 H20" stroke={t === 3 ? GOLD : "#fff"} strokeWidth="2" />
        <circle cx="-20" cy="15" r="4" fill="#3a3f47" strokeWidth="1.4" />
        <circle cx="20" cy="15" r="4" fill="#3a3f47" strokeWidth="1.4" />
        {bolt(0, 19, 0.8, t === 3 ? GOLD : "#ffcf33", O, 0.8)}
      </g>,
    );
  }),
  I("prop-bands", "Widerstandsbänder", "prop", "hand", ({ a, t }) => {
    const [l, r] = a.armPts;
    const cols = ["#22c55e", "#e5484d", "#2563eb", GOLD].slice(0, t + 1);
    return {
      front: (
        <g>
          {cols.map((c, i) => (
            <path key={i} d={`M${l.hx} ${l.hy + 2 + i * 2} Q0 ${Math.max(l.hy, r.hy) + 26 + i * 6} ${r.hx} ${r.hy + 2 + i * 2}`} fill="none" stroke={c} strokeWidth="4" strokeLinecap="round" />
          ))}
          {paw(a, 0)}
          {paw(a, 1)}
        </g>
      ),
    };
  }),
  I("prop-doener", "Döner", "prop", "hand", ({ a, t, k }) => {
    const d = doener(t, k);
    return held(a, <g transform="translate(0 2)">{d.draw}</g>, d.over ? <g transform="translate(0 2)">{d.over}</g> : undefined, 1, 1.3);
  }),
  I("prop-flag-bih", "Bosnien-Fahne", "prop", "hand", ({ a, t, k }) => {
    // Stufe 1 Holzstab, 8 größer, 20 Metallstab mit Kugel, 30 Gold mit Fransen und Glitzer
    // Fahne muss ins Bild passen: rechts und oben begrenzen (bei hochgerissenen Armen kürzerer Stab, kleinere Fahne)
    const hp = a.armPts[1];
    const sc = Math.min(1.4, propScale(a));
    const x0 = 1.5;
    const W = Math.max(26, Math.min([38, 42, 46, 50][t], (137 - hp.hx) / sc - x0 - 6));
    const H = W / 2;
    const top = Math.max(-66 - t * 3, (-252 - hp.hy) / sc + 9);
    const pole = t === 3 ? GOLD : t === 2 ? "#c9ced6" : "#a8743f";
    const P = (fx: number, fy: number) => [x0 + fx * W, top + fy * H] as const;
    const [ax, ay] = P(0.27, 0);
    const [bx] = P(0.77, 0);
    const [, cy] = P(0.77, 1);
    // Sterne links unterhalb der Diagonale, oben und unten vom Fahnenrand angeschnitten
    const stars = Array.from({ length: 9 }, (_, i) => {
      const u = -0.06 + (i / 8) * 1.12;
      const px = ax + u * (bx - ax) - H * 0.11;
      const py = ay + u * (cy - ay) + H * 0.11;
      return star(px, py, H * 0.075, "#fff", "#fff", 0);
    });
    const wave = `M${x0} ${top} C${x0 + W * 0.3} ${top - 3} ${x0 + W * 0.6} ${top + 3} ${x0 + W} ${top} V${top + H} C${x0 + W * 0.6} ${top + H + 3} ${x0 + W * 0.3} ${top + H - 3} ${x0} ${top + H}Z`;
    return held(
      a,
      <g strokeLinejoin="round">
        <defs>
          <clipPath id={`${k}-fl`}>
            <path d={wave} />
          </clipPath>
        </defs>
        <rect x="-2" y={top - 4} width="4" height={-top + 18} rx="1.8" fill={pole} stroke={O} strokeWidth="1.6" />
        {t >= 2 && <circle cx="0" cy={top - 5} r="3.4" fill={t === 3 ? GOLD : "#e3e6ea"} stroke={O} strokeWidth="1.4" />}
        <g className="bi-flag">
          <g clipPath={`url(#${k}-fl)`}>
            <rect x={x0 - 1} y={top - 4} width={W + 2} height={H + 8} fill="#002395" />
            <path d={`M${ax} ${top - 4} H${bx} V${cy + 4}Z`} fill="#fecb00" />
            {stars}
          </g>
          {t === 3 && (
            <path d={`M${x0 + W} ${top} V${top + H}`} stroke={GOLD} strokeWidth="2.6" strokeDasharray="1.2 1.2" />
          )}
          <path d={wave} fill="none" stroke={O} strokeWidth="1.6" />
        </g>
      </g>,
      t === 3 ? (
        <g>
          {sparkle(x0 + W + 5, top - 4, 3.5)}
          {sparkle(-7, top + 6, 2.6)}
        </g>
      ) : undefined,
      1,
      1.4,
    );
  }),

  // ------------------------------------------------------------- Kleidung & Accessoires (18)
  I("outfit-hoodie", "Hoodie", "outfit", "top", ({ a, k, t }) => {
    const col = ["#7d8597", "#4b5563", "#1e3a8a", "#1d1d22"][t];
    const cord = t === 3 ? GOLD : "#f4f4f4";
    return top(a, k, {
      color: col,
      sleeves: "long",
      back: (an) => (
        <path d={`M${-an.head.rx * 0.95} ${an.neckY + 4} C${-an.head.rx * 1.25} ${an.head.cy - 4} ${an.head.rx * 1.25} ${an.head.cy - 4} ${an.head.rx * 0.95} ${an.neckY + 4}Z`} fill={col} stroke={O} strokeWidth="2.6" />
      ),
      body: (an, hem) => (
        <g>
          <path d={`M${-an.belly.rx * 0.5} ${hem} L${-an.belly.rx * 0.38} ${lerp(an.chest.cy, hem, 0.45)} H${an.belly.rx * 0.38} L${an.belly.rx * 0.5} ${hem}`} fill="#000" fillOpacity="0.1" stroke={O} strokeWidth="1.6" />
          <path d={`M-7 ${an.neckY} q-1 14 -3 18 M7 ${an.neckY} q1 14 3 18`} stroke={cord} strokeWidth="2.2" fill="none" strokeLinecap="round" />
          <circle cx="-10" cy={an.neckY + 19} r="1.8" fill={cord} />
          <circle cx="10" cy={an.neckY + 19} r="1.8" fill={cord} />
          {t >= 1 && bolt(an.chest.rx * 0.45, an.chest.cy, 1.1, t === 3 ? GOLD : "#ffcf33", O, 1)}
        </g>
      ),
    });
  }),
  I("outfit-tank", "Tanktop", "outfit", "top", ({ a, k, t }) =>
    top(a, k, {
      color: ["#ffffff", "#ffffff", "#1d1d22", "#1d1d22"][t],
      sleeves: "none",
      bareShoulders: true,
      body: (an) => (
        <g>
          {t >= 1 && bolt(0, an.chest.cy + 4, 1.6, t === 3 ? GOLD : "#ffcf33", O, 1)}
          <path d={`M${-an.shoulder.x * 0.45} ${an.neckY - 2} Q0 ${an.neckY + 14} ${an.shoulder.x * 0.45} ${an.neckY - 2}`} fill={an.skin} stroke={O} strokeWidth="1.6" />
        </g>
      ),
    }),
  ),
  I("outfit-cape", "Cape", "outfit", "back", ({ a, t }) => {
    const w = a.shoulder.x + a.shoulder.r;
    const col = ["#2f80ed", "#1e3a8a", "#4c1d95", "#1d1d22"][t];
    const wb = Math.max(w * 1.25, a.bellyRx + 16);
    return {
      back: (
        <path d={`M${-w * 0.8} ${a.neckY} Q0 ${a.neckY - 10} ${w * 0.8} ${a.neckY} L${wb} -6 Q0 4 ${-wb} -6Z`} fill={col} stroke={O} strokeWidth="2.6" strokeLinejoin="round" />
      ),
      front: (
        <g>
          <path d={`M${-a.shoulder.x * 0.75} ${a.neckY + 2} Q0 ${a.neckY + 12} ${a.shoulder.x * 0.75} ${a.neckY + 2}`} fill="none" stroke={t === 3 ? GOLD : "#ffcf33"} strokeWidth="3" />
          <circle cx="0" cy={a.neckY + 7} r="4" fill={t === 3 ? GOLD : "#ffcf33"} stroke={O} strokeWidth="1.6" />
        </g>
      ),
    };
  }),
  I("outfit-bow", "Fliege", "outfit", "neck", ({ a, t }) => {
    const y = a.neckY + 3;
    const col = ["#e5484d", "#1d1d22", "#7c3aed", GOLD][t];
    return {
      front: (
        <g stroke={O} strokeWidth="1.8" strokeLinejoin="round">
          <path d={`M0 ${y} L-13 ${y - 7} Q-15 ${y} -13 ${y + 7}Z`} fill={col} />
          <path d={`M0 ${y} L13 ${y - 7} Q15 ${y} 13 ${y + 7}Z`} fill={col} />
          <rect x="-3.5" y={y - 4} width="7" height="8" rx="2" fill={col} />
          {t >= 2 && <circle cx="0" cy={y} r="1.6" fill="#fff" stroke="none" />}
        </g>
      ),
    };
  }),
  I("outfit-ems-vest", "EMS-Weste", "outfit", "top", ({ a, k, t }) =>
    top(a, k, {
      color: "#24336b",
      sleeves: "none",
      bareShoulders: true,
      body: (an, hem) => {
        const pads = t + 2;
        return (
          <g>
            <path d={`M0 ${an.neckY} V${hem}`} stroke="#ffd84a" strokeWidth="3" />
            {Array.from({ length: pads }, (_, i) => {
              const yy = lerp(an.chest.cy - 4, hem - 8, i / (pads - 1));
              return [-1, 1].map((s) => (
                <g key={`${i}${s}`}>
                  <rect x={s * an.chest.rx * 0.45 - 7} y={yy - 4.5} width="14" height="9" rx="3" fill="#3b4a8a" stroke="#7fd3ff" strokeWidth="1.2" />
                  <circle cx={s * an.chest.rx * 0.45} cy={yy} r="1.6" fill="#7fd3ff" />
                </g>
              ));
            })}
            {t === 3 && bolt(0, an.chest.cy, 1.4, GOLD, O, 1)}
          </g>
        );
      },
    }),
  ),
  I("outfit-tracksuit", "Trainingsanzug (3 Streifen)", "outfit", "top", ({ a, k, t }) => {
    const col = t === 3 ? "#141418" : "#1e2a5a";
    const stripe = t === 3 ? GOLD : "#ffffff";
    const accent = t === 3 ? GOLD : "#e5484d";
    const sw = Math.max(1.5, a.armW * 0.11);
    const gap = sw + Math.max(1.6, a.armW * 0.09);
    const layers = top(a, k, {
      color: col,
      sleeves: "long",
      body: (an, hem) => (
        <g>
          {/* Reißverschluss */}
          <path d={`M0 ${an.neckY - 2} V${hem}`} stroke="#c9ced6" strokeWidth="2.2" />
          <path d={`M0 ${an.neckY - 2} V${hem}`} stroke="#6b7280" strokeWidth="2.2" strokeDasharray="1 1.3" />
          {t >= 1 && <rect x="-2.5" y={lerp(an.neckY, hem, 0.22)} width="5" height="8" rx="1.5" fill={accent} stroke={O} strokeWidth="1" />}
          {/* Bündchen */}
          <rect x={-200} y={hem - 6} width={400} height={6} fill="#000" opacity="0.28" />
          {/* Kragen */}
          <path d={`M${-an.head.rx * 0.6} ${an.neckY - 4} L-3 ${an.neckY + 8} M${an.head.rx * 0.6} ${an.neckY - 4} L3 ${an.neckY + 8}`} stroke={stripe} strokeWidth="2.4" />
          {t >= 2 && bolt(an.chest.rx * 0.45, an.chest.cy - 2, 0.9, stripe, O, 0.8)}
        </g>
      ),
      sleeve: (p, _an, end) => (
        <g>
          {stripes(p.sx - p.side * a.shoulder.r * 0.2, p.sy - a.shoulder.r * 0.75, p.ex, p.ey, 3, gap, stripe, sw)}
          {stripes(p.ex, p.ey, end.x, end.y, 3, gap, stripe, sw)}
          {t >= 1 && <path d={capsule([lerp(p.ex, end.x, 0.86), lerp(p.ey, end.y, 0.86), end.x, end.y, a.armW * 0.92 + 5])} fill={t >= 2 ? accent : "#0f1736"} stroke={O} strokeWidth="1.4" />}
        </g>
      ),
    });
    return {
      ...layers,
      legs: pants(a, col, (s) => {
        const th = a.thigh;
        return stripes(s * (th.x + th.rx * 0.45), th.y - th.ry * 0.95, s * (th.x + th.rx * 0.92), th.y + th.ry * 0.45, 3, Math.max(2.6, th.rx * 0.14), stripe, Math.max(1.4, th.rx * 0.08));
      }),
    };
  }),
  I("outfit-hero-cape", "Superheldenumhang", "outfit", "back", ({ a, t }) => {
    const w = a.shoulder.x + a.shoulder.r;
    const col = t === 3 ? "#b91c1c" : "#e5484d";
    const wb = Math.max(w * 1.55, a.bellyRx + 24);
    return {
      back: (
        <g>
          <path d={`M${-w * 0.75} ${a.neckY} Q0 ${a.neckY - 8} ${w * 0.75} ${a.neckY} L${wb} -2 Q${wb * 0.55} 6 ${wb * 0.28} -4 Q0 8 ${-wb * 0.28} -4 Q${-wb * 0.55} 6 ${-wb} -2Z`} fill={col} stroke={O} strokeWidth="2.6" strokeLinejoin="round" />
          <path d={`M${w * 0.3} ${a.neckY + 10} L${w * 0.9} -6 M${-w * 0.3} ${a.neckY + 10} L${-w * 0.9} -6`} stroke="#000" strokeOpacity="0.15" strokeWidth="3" />
        </g>
      ),
      front: (
        <g>
          {[-1, 1].map((s) => (
            <g key={s}>
              <circle cx={s * a.shoulder.x * 0.6} cy={a.neckY + 4} r="5" fill={t === 3 ? GOLD : "#ffcf33"} stroke={O} strokeWidth="1.6" />
              {bolt(s * a.shoulder.x * 0.6, a.neckY + 4, 0.6, O, O, 0.4)}
            </g>
          ))}
        </g>
      ),
    };
  }),
  I("outfit-disco", "Discojacke", "outfit", "top", ({ a, k, t }) => {
    const col = ["#a855f7", "#c026d3", "#7c3aed", "#1d1d22"][t];
    return top(a, k, {
      color: col,
      sleeves: "long",
      body: (an, hem) => (
        <g>
          <defs>
            <pattern id={`${k}-seq`} width="6" height="6" patternUnits="userSpaceOnUse">
              <circle cx="3" cy="3" r="1.6" fill={t === 3 ? GOLD : "#fff"} opacity={t === 3 ? 0.8 : 0.45} />
            </pattern>
          </defs>
          <rect x={-200} y={an.head.cy} width={400} height={hem - an.head.cy} fill={`url(#${k}-seq)`} />
          <path d={`M-10 ${an.neckY - 2} L0 ${an.neckY + 22} L10 ${an.neckY - 2}`} fill={an.skin} stroke={O} strokeWidth="1.6" />
          <path d={`M-10 ${an.neckY - 2} L-24 ${an.neckY + 4} L-4 ${an.neckY + 16}Z M10 ${an.neckY - 2} L24 ${an.neckY + 4} L4 ${an.neckY + 16}Z`} fill="#f5d0fe" stroke={O} strokeWidth="1.6" strokeLinejoin="round" />
        </g>
      ),
    });
  }),
  I("outfit-studio", "Studio-Shirt", "outfit", "top", ({ a, k, t }) =>
    top(a, k, {
      color: "#1d1d22",
      sleeves: "short",
      body: (an) => (
        <g>
          <path d={`M-9 ${an.neckY - 1} Q0 ${an.neckY + 8} 9 ${an.neckY - 1}`} fill="none" stroke="#ffd84a" strokeWidth="2" />
          <circle cx="0" cy={an.chest.cy + 2} r={7 + t * 1.5} fill="#fff" stroke="#ffd84a" strokeWidth="1.6" />
          {bolt(0, an.chest.cy + 2, (7 + t * 1.5) / 6.5, t === 3 ? GOLD : "#ffd84a", O, 1)}
        </g>
      ),
    }),
  ),
  I("outfit-chain", "Goldkette", "outfit", "neck", ({ a, t }) => {
    const w = a.head.rx * 0.65 + t * 2;
    const y0 = a.neckY;
    const drop = 16 + t * 5;
    return {
      front: (
        <g>
          <path d={`M${-w} ${y0 - 2} Q0 ${y0 + drop * 1.5} ${w} ${y0 - 2}`} fill="none" stroke={GOLD_D} strokeWidth={4 + t} strokeLinecap="round" />
          <path d={`M${-w} ${y0 - 2} Q0 ${y0 + drop * 1.5} ${w} ${y0 - 2}`} fill="none" stroke={GOLD} strokeWidth={2.6 + t} strokeDasharray="2.6 1.6" strokeLinecap="round" />
          {t >= 1 && (
            <g transform={`translate(0 ${y0 + drop * 0.78 + 5})`}>
              <circle r={5 + t} fill={GOLD} stroke={GOLD_D} strokeWidth="1.6" />
              {bolt(0, 0, (5 + t) / 6.5, t === 3 ? "#fff" : GOLD_D, GOLD_D, 0.6)}
              {t === 3 && sparkle(7, -6, 3.4)}
            </g>
          )}
        </g>
      ),
    };
  }),
  I("outfit-headphones", "Kopfhörer", "outfit", "ears", ({ a, t }) => {
    const col = ["#1d1d22", "#e5484d", "#f4f4f4", GOLD][t];
    const y = a.head.cy - 2;
    const x = a.head.rx * 0.98;
    const d = `M${-x + 2} ${y - 4} C${-x} ${a.head.cy - a.head.ry * 1.55} ${x} ${a.head.cy - a.head.ry * 1.55} ${x - 2} ${y - 4}`;
    return {
      front: (
        <g stroke={O} strokeLinejoin="round">
          <path d={d} fill="none" strokeWidth="7" />
          <path d={d} fill="none" stroke={col} strokeWidth="3.8" />
          {[-1, 1].map((s) => (
            <g key={s}>
              <rect x={s * x - 7} y={y - 11} width="14" height="22" rx="6" fill={col} strokeWidth="2.2" />
              <rect x={s * x - 3.5 - s * 4} y={y - 7} width="7" height="14" rx="3" fill="#3a3f47" strokeWidth="1.2" />
            </g>
          ))}
        </g>
      ),
    };
  }),
  I("outfit-watch", "Smartwatch", "outfit", "wrist", ({ a, k, t }) => {
    const p = a.armPts[0];
    const x = lerp(p.hx, p.ex, 0.3);
    const y = lerp(p.hy, p.ey, 0.3);
    const ang = deg(p.hx - p.ex, p.hy - p.ey);
    const w = a.armW * 0.92 + 3;
    return {
      front: (
        <g transform={`translate(${x} ${y}) rotate(${ang})`}>
          <defs>
            <linearGradient id={`${k}-wf`} x1="0" y1="0" x2="1" y2="1">
              <stop offset="0" stopColor="#22d3ee" />
              <stop offset="1" stopColor="#2563eb" />
            </linearGradient>
          </defs>
          <rect x="-3.5" y={-w / 2} width="7" height={w} rx="2" fill={t === 3 ? GOLD : "#1d1d22"} stroke={O} strokeWidth="1.4" />
          <rect x="-6" y="-6" width="12" height="12" rx="3" fill="#1d1d22" stroke={t === 3 ? GOLD_D : O} strokeWidth="1.8" />
          <rect x="-4.2" y="-4.2" width="8.4" height="8.4" rx="2" fill={`url(#${k}-wf)`} />
          <path d="M-2.5 1 l1.5 -2 1.5 1.5 2 -3" stroke="#fff" strokeWidth="1" fill="none" />
        </g>
      ),
    };
  }),
  I("outfit-designer-bag", "Designer-Handtasche", "outfit", "bag", designerBag),
  I("outfit-goldbelt", "Goldgürtel", "outfit", "belt", ({ a, k, t }) => {
    const y = a.beltY + 2;
    const w = a.bellyRx + 5;
    const pw = 16 + t * 3;
    return {
      body: (
        <g stroke={O} strokeLinejoin="round">
          <defs>
            <linearGradient id={`${k}-bg`} x1="0" y1="0" x2="1" y2="1">
              <stop offset="0" stopColor="#fff1b0" />
              <stop offset="0.5" stopColor={GOLD} />
              <stop offset="1" stopColor={GOLD_D} />
            </linearGradient>
          </defs>
          <g clipPath={`url(#${a.torsoClip})`}>
            <rect x={-w} y={y - 6} width={w * 2} height="12" fill="#1d1d22" strokeWidth="2" />
          </g>
          {[-1, 1].map((s) => (
            <rect key={s} x={s * (pw + 6) - 5} y={y - 6} width="10" height="12" rx="2" fill={`url(#${k}-bg)`} strokeWidth="1.4" />
          ))}
          <path d={`M${-pw} ${y - 10} Q0 ${y - 16} ${pw} ${y - 10} L${pw + 3} ${y + 6} Q0 ${y + 14} ${-pw - 3} ${y + 6}Z`} fill={`url(#${k}-bg)`} strokeWidth="2" />
          <circle cx="0" cy={y} r={pw * 0.42} fill="none" stroke={GOLD_D} strokeWidth="1.4" />
          {bolt(0, y, pw / 16, t >= 2 ? "#e5484d" : GOLD, GOLD_D, 0.8)}
          {t === 3 && (
            <g>
              {sparkle(-pw + 2, y - 10, 3.4)}
              {sparkle(pw - 1, y + 4, 2.6)}
            </g>
          )}
        </g>
      ),
    };
  }),
  I("outfit-scarf", "Schal", "outfit", "neck", ({ a, t }) => {
    const y = a.neckY;
    const w = a.head.rx * 0.85;
    const col = ["#e5484d", "#2563eb", "#16a34a", GOLD][t];
    return {
      front: (
        <g stroke={O} strokeWidth="2" strokeLinejoin="round">
          <path d={`M${-w} ${y - 6} Q0 ${y + 6} ${w} ${y - 6} L${w} ${y + 4} Q0 ${y + 16} ${-w} ${y + 4}Z`} fill={col} />
          <path d={`M${w * 0.3} ${y + 6} L${w * 0.55} ${y + 34} L${w * 0.15} ${y + 36} L${w * 0.05} ${y + 8}Z`} fill={col} />
          {[0.3, 0.55].map((f, i) => (
            <path key={i} d={`M${lerp(w * 0.06, w * 0.16, f)} ${y + 8 + f * 28} L${lerp(w * 0.3, w * 0.55, f)} ${y + 6 + f * 28}`} stroke="#fff" strokeWidth="2.4" opacity="0.9" />
          ))}
          <path d={`M${w * 0.2} ${y + 36} v4 M${w * 0.32} ${y + 35.5} v4 M${w * 0.45} ${y + 35} v4`} strokeWidth="1.4" />
        </g>
      ),
    };
  }),
  I("outfit-raincoat", "Regenmantel", "outfit", "top", ({ a, k, t }) => {
    const col = t === 3 ? "#1d1d22" : "#facc15";
    const det = t === 3 ? GOLD : "#a16207";
    return top(a, k, {
      color: col,
      sleeves: "long",
      hemDown: 6,
      back: (an) => (
        <path d={`M${-an.head.rx * 0.95} ${an.neckY + 4} C${-an.head.rx * 1.25} ${an.head.cy - 4} ${an.head.rx * 1.25} ${an.head.cy - 4} ${an.head.rx * 0.95} ${an.neckY + 4}Z`} fill={col} stroke={O} strokeWidth="2.6" />
      ),
      body: (an, hem) => (
        <g>
          <path d={`M0 ${an.neckY} V${hem}`} stroke={det} strokeWidth="2" />
          {[0.2, 0.45, 0.7].map((f, i) => (
            <rect key={i} x="-5" y={lerp(an.neckY, hem, f) - 1.5} width="10" height="3" rx="1.5" fill={det} />
          ))}
          <path d={`M${-an.chest.rx * 0.5} ${lerp(an.neckY, hem, 0.62)} h${an.chest.rx * 0.35} M${an.chest.rx * 0.15} ${lerp(an.neckY, hem, 0.62)} h${an.chest.rx * 0.35}`} stroke={det} strokeWidth="2" />
        </g>
      ),
    });
  }),
  I("outfit-hawaii", "Hawaii-Hemd", "outfit", "top", ({ a, k, t }) =>
    top(a, k, {
      color: ["#f97316", "#0ea5e9", "#ec4899", "#1d1d22"][t],
      sleeves: "short",
      body: (an, hem) => (
        <g>
          <defs>
            <pattern id={`${k}-fl`} width="18" height="18" patternUnits="userSpaceOnUse">
              {[0, 72, 144, 216, 288].map((r) => (
                <ellipse key={r} cx="6" cy="3" rx="2" ry="3" fill={t === 3 ? GOLD : "#fff7ed"} transform={`rotate(${r} 6 6)`} />
              ))}
              <circle cx="6" cy="6" r="1.5" fill="#facc15" />
              <path d="M12 12 q4 2 5 6 q-4 -1 -5 -6z" fill="#22c55e" />
            </pattern>
          </defs>
          <rect x={-200} y={an.head.cy} width={400} height={hem - an.head.cy} fill={`url(#${k}-fl)`} />
          <path d={`M-9 ${an.neckY - 2} L0 ${an.neckY + 16} L9 ${an.neckY - 2}`} fill={an.skin} stroke={O} strokeWidth="1.6" />
          <path d={`M0 ${an.neckY + 16} V${hem}`} stroke={O} strokeWidth="1.2" />
          {[0.45, 0.7].map((f) => (
            <circle key={f} cx="3" cy={lerp(an.neckY, hem, f)} r="1.4" fill="#fff" />
          ))}
        </g>
      ),
    }),
  ),
  I("outfit-suit", "Anzug", "outfit", "top", ({ a, k, t }) =>
    top(a, k, {
      color: ["#111827", "#1f2a44", "#3f3f46", "#111827"][t],
      sleeves: "long",
      body: (an, hem) => (
        <g>
          <path d={`M-12 ${an.neckY - 4} L0 ${lerp(an.neckY, hem, 0.62)} L12 ${an.neckY - 4}Z`} fill="#fff" />
          <path d={`M-2.5 ${an.neckY + 2} L2.5 ${an.neckY + 2} L3.5 ${lerp(an.neckY, hem, 0.5)} L0 ${lerp(an.neckY, hem, 0.56)} L-3.5 ${lerp(an.neckY, hem, 0.5)}Z`} fill={t === 3 ? GOLD : "#e5484d"} stroke={O} strokeWidth="1" />
          <path
            d={`M-12 ${an.neckY - 4} L-20 ${an.neckY + 8} L-6 ${an.neckY + 14} L0 ${lerp(an.neckY, hem, 0.62)} M12 ${an.neckY - 4} L20 ${an.neckY + 8} L6 ${an.neckY + 14} L0 ${lerp(an.neckY, hem, 0.62)}`}
            fill="none"
            stroke="#000"
            strokeOpacity="0.5"
            strokeWidth="1.6"
          />
          <circle cx="0" cy={lerp(an.neckY, hem, 0.75)} r="1.8" fill="#9aa4b2" />
          {t >= 1 && <path d={`M${an.chest.rx * 0.35} ${an.chest.cy} l3 -5 l3 5z`} fill={t === 3 ? GOLD : "#fff"} />}
        </g>
      ),
      sleeve: (_p, an, end) => <circle cx={end.x} cy={end.y} r={an.armW * 0.25} fill="#fff" opacity="0.9" />,
    }),
  ),

  // ------------------------------------------------------------- Schuhe (6)
  I("shoes-sneaker", "Sneaker", "shoes", "shoes", ({ a, t }) => ({
    legs: shoe(a, { upper: ["#ffffff", "#ffffff", "#1d1d22", "#ffffff"][t], accent: ["#2f80ed", "#e5484d", "#22d3ee", GOLD][t], sole: t === 2 ? "#22d3ee" : "#f4f4f4", laces: true }),
  })),
  I("shoes-sneaker-black", "Schwarze Sneaker", "shoes", "shoes", ({ a, t }) => ({
    legs: shoe(a, { upper: "#1d1d22", accent: ["#ffffff", "#e5484d", "#ffffff", GOLD][t], sole: t === 3 ? GOLD_L : t === 2 ? "#1d1d22" : "#f4f4f4", laces: true, shine: t >= 2 }),
  })),
  I("shoes-boots", "Stiefel", "shoes", "shoes", ({ a, t }) => ({
    legs: shoe(a, { upper: t === 3 ? "#3a2914" : "#8b5a2b", accent: t === 3 ? GOLD : "#6b4220", sole: "#2b2f36", laces: true, high: true }),
  })),
  I("shoes-bolt-socks", "Blitz-Socken", "shoes", "shoes", ({ a }) => ({
    legs: (
      <g>
        {a.feet.map((f, i) => (
          <g key={i}>
            <ellipse cx={f.x} cy={f.y} rx={f.rx + 1} ry={f.ry + 1} fill="#24336b" stroke={O} strokeWidth="2.4" />
            <rect x={f.x - f.rx * 0.7} y={f.y - f.ry - 3} width={f.rx * 1.4} height="6" rx="2" fill="#ffd84a" stroke={O} strokeWidth="1.6" />
            {bolt(f.x, f.y + 1, f.ry / 7, "#ffd84a", O, 0.8)}
          </g>
        ))}
      </g>
    ),
  })),
  I("shoes-gold", "Goldene Schuhe", "shoes", "shoes", ({ a }) => ({
    legs: shoe(a, { upper: GOLD, accent: "#fff1b0", sole: GOLD_D, laces: false, shine: true }),
  })),
  I("shoes-anklets", "Fußbänder", "shoes", "shoes", ({ a, t }) => ({
    legs: (
      <g>
        {a.feet.map((f, i) => {
          const y = f.y - f.ry * 0.75;
          return (
            <g key={i}>
              <path d={`M${f.x - f.rx * 0.6} ${y} Q${f.x} ${y + 5} ${f.x + f.rx * 0.6} ${y}`} fill="none" stroke={t === 3 ? GOLD : "#e5484d"} strokeWidth="3" />
              {[-0.4, 0, 0.4].map((p) => (
                <circle key={p} cx={f.x + p * f.rx} cy={y + 2.6 - Math.abs(p) * 2} r="2.6" fill={t >= 1 ? "#fff" : "#e5484d"} stroke={O} strokeWidth="0.8" />
              ))}
            </g>
          );
        })}
      </g>
    ),
  })),

  // ------------------------------------------------------------- Effekte (8)
  I("fx-sparks", "Funken-Aura", "effect", "aura", ({ a, k, t }) => {
    const cy = (a.head.cy - a.head.ry) / 2;
    const ry = (a.head.ry - a.head.cy) / 2 + 26;
    const n = 4 + t * 2;
    return {
      back: (
        <g>
          <defs>
            <radialGradient id={`${k}-au`}>
              <stop offset="0.55" stopColor="#ffcf33" stopOpacity="0" />
              <stop offset="0.85" stopColor="#ffcf33" stopOpacity="0.35" />
              <stop offset="1" stopColor="#ffcf33" stopOpacity="0" />
            </radialGradient>
          </defs>
          <ellipse cx="0" cy={cy} rx="126" ry={ry} fill={`url(#${k}-au)`} />
          {Array.from({ length: n }, (_, i) => {
            const an = (i / n) * Math.PI * 2 + 0.4;
            return <g key={i}>{bolt(Math.cos(an) * 112, cy + Math.sin(an) * (ry - 8), 1.5, "#ffcf33", O, 1)}</g>;
          })}
        </g>
      ),
    };
  }),
  I("fx-rainbow", "Regenbogen-Glitzer", "effect", "aura", ({ a, t }) => {
    const h = -a.head.cy + a.head.ry + 30;
    const cols = ["#ef4444", "#f97316", "#facc15", "#22c55e", "#3b82f6", "#a855f7"];
    return {
      back: (
        <g>
          <g opacity="0.7">
            {cols.map((c, i) => (
              <path key={c} d={`M${-128 + i * 6} 0 A${128 - i * 6} ${h - i * 6} 0 0 1 ${128 - i * 6} 0`} stroke={c} strokeWidth="6.5" fill="none" />
            ))}
          </g>
          {t >= 1 && sparkle(-110, -h * 0.6, 5)}
          {t >= 1 && sparkle(100, -h * 0.75, 4)}
          {t >= 2 && sparkle(-60, -h - 4, 4)}
        </g>
      ),
    };
  }),
  I("fx-sweat", "Schweißtropfen", "effect", "above", ({ a, t }) => ({
    front: (
      <g>
        {Array.from({ length: 2 + t }, (_, i) => {
          const s = i % 2 ? -1 : 1;
          const x = s * (a.head.rx + 6 + i * 4);
          const y = a.head.cy - a.head.ry * 0.6 + i * 9;
          return (
            <g key={i} transform={`translate(${x} ${y}) rotate(${s * 25})`}>
              <path d="M0 -7 Q5 1 0 5 Q-5 1 0 -7Z" fill="#7fc8ff" stroke="#2f80ed" strokeWidth="1.2" />
              <path d="M-1.5 0 q0 2 1.5 3" stroke="#fff" strokeWidth="1" fill="none" />
            </g>
          );
        })}
      </g>
    ),
  })),
  I("fx-stars", "Sternchen", "effect", "around", ({ a, t }) => {
    const pts: [number, number, number][] = [
      [-a.bellyRx - 16, a.head.cy, 6],
      [a.bellyRx + 14, a.chest.cy, 5],
      [a.head.rx + 20, a.head.cy - a.head.ry, 4.5],
      [-a.head.rx - 26, a.head.cy - a.head.ry - 10, 4],
      [-a.bellyRx - 8, -24, 4],
      [a.bellyRx + 4, -40, 3.5],
    ];
    return {
      front: (
        <g>
          {pts.slice(0, 3 + t).map(([x, y, r], i) => (
            <g key={i}>{star(x, y, r + 1, t === 3 ? GOLD : "#ffe14d", O, 1)}</g>
          ))}
        </g>
      ),
    };
  }),
  I("fx-disco", "Disco-Licht", "effect", "aura", ({ a, k, t }) => {
    const by = a.head.cy - a.head.ry - 46;
    const beams = ["#a855f7", "#22d3ee", "#f472b6", "#facc15"];
    return {
      back: (
        <g>
          {beams.map((c, i) => {
            const x = (i - 1.5) * 70;
            return <path key={c} d={`M0 ${by} L${x - 22} 0 L${x + 22} 0Z`} fill={c} opacity="0.18" />;
          })}
          <path d={`M0 ${by - 30} V${by - 12}`} stroke="#9aa4b2" strokeWidth="1.4" />
          <defs>
            <pattern id={`${k}-mir`} width="5" height="5" patternUnits="userSpaceOnUse">
              <rect width="5" height="5" fill="#cfd4dc" />
              <rect width="2.4" height="2.4" fill="#fff" />
              <rect x="2.5" y="2.5" width="2.4" height="2.4" fill="#9aa4b2" />
            </pattern>
          </defs>
          <circle cx="0" cy={by} r={12 + t * 1.5} fill={`url(#${k}-mir)`} stroke={O} strokeWidth="1.6" />
          {sparkle(6, by - 6, 4)}
        </g>
      ),
    };
  }),
  I("fx-rain", "Kleiner Regen", "effect", "above", ({ a, t }) => {
    const y = a.head.cy - a.head.ry - 40;
    const x = a.head.rx * 0.6;
    return {
      front: (
        <g>
          <path d={`M${x - 22} ${y + 6} q-8 0 -8 -7 q0 -8 9 -7 q2 -10 13 -9 q8 -8 17 1 q10 -1 10 8 q7 1 6 8 q-1 6 -7 6z`} fill="#e5e7eb" stroke="#6b7280" strokeWidth="1.6" />
          {[-14, -4, 6, 16].map((dx, i) => (
            <path key={i} d={`M${x + dx} ${y + 12 + (i % 2) * 4} l-2 6`} stroke="#2f80ed" strokeWidth="2" strokeLinecap="round" />
          ))}
          {t >= 2 && bolt(x + 2, y + 20, 1.2, "#ffcf33", O, 0.8)}
        </g>
      ),
    };
  }),
  I("fx-hearts", "Herzen", "effect", "around", ({ a, t }) => {
    const pts: [number, number, number][] = [
      [-a.bellyRx - 14, a.head.cy + 4, 1],
      [a.head.rx + 20, a.head.cy - a.head.ry - 4, 0.8],
      [a.bellyRx + 12, a.chest.cy + 6, 0.9],
      [-a.head.rx - 22, a.head.cy - a.head.ry - 16, 0.7],
      [a.bellyRx + 22, -30, 0.7],
      [-a.bellyRx - 10, -30, 0.8],
    ];
    return {
      front: (
        <g>
          {pts.slice(0, 3 + t).map(([x, y, s], i) => (
            <path key={i} d={heart(x, y, s * 1.2)} fill={t === 3 && i === 0 ? GOLD : "#ff5c93"} stroke="#be185d" strokeWidth="1.2" />
          ))}
        </g>
      ),
    };
  }),
  I("fx-shield", "Blitzschild", "effect", "aura", ({ a, k, t }) => {
    const cy = (a.head.cy - a.head.ry) / 2;
    const ry = (a.head.ry - a.head.cy) / 2 + 22;
    return {
      front: (
        <g>
          <defs>
            <pattern id={`${k}-hex`} width="14" height="12" patternUnits="userSpaceOnUse">
              <path d="M3.5 0 H10.5 L14 6 L10.5 12 H3.5 L0 6Z" fill="none" stroke="#7fd3ff" strokeWidth="0.8" />
            </pattern>
            <radialGradient id={`${k}-sg`}>
              <stop offset="0.7" stopColor="#7fd3ff" stopOpacity="0.04" />
              <stop offset="1" stopColor="#7fd3ff" stopOpacity="0.3" />
            </radialGradient>
          </defs>
          <ellipse cx="0" cy={cy} rx="120" ry={ry} fill={`url(#${k}-sg)`} />
          <ellipse cx="0" cy={cy} rx="120" ry={ry} fill={`url(#${k}-hex)`} opacity={0.25 + t * 0.1} />
          <ellipse cx="0" cy={cy} rx="120" ry={ry} fill="none" stroke="#7fd3ff" strokeWidth="2.4" />
          <path d={`M-80 ${cy - ry * 0.7} q30 -20 70 -22`} stroke="#fff" strokeWidth="3" fill="none" opacity="0.6" strokeLinecap="round" />
        </g>
      ),
    };
  }),

  // ------------------------------------------------------------- Gesicht & Extras (7)
  I("face-mustache", "Schnurrbart", "face", "stache", ({ a, t }) => {
    const y = a.mouthY - 3.5;
    const col = t === 3 ? GOLD : "#3a2914";
    const curl = 2 + t * 1.5;
    return {
      front: (
        <path
          d={`M0 ${y - 1} C-4 ${y - 5} -12 ${y - 5} -16 ${y} C-18 ${y + 2} -20 ${y - curl} -18 ${y - curl - 2} C-22 ${y - curl} -21 ${y + 4} -16 ${y + 4} C-10 ${y + 4} -4 ${y + 2} 0 ${y + 1} C4 ${y + 2} 10 ${y + 4} 16 ${y + 4} C21 ${y + 4} 22 ${y - curl} 18 ${y - curl - 2} C20 ${y - curl} 18 ${y + 2} 16 ${y} C12 ${y - 5} 4 ${y - 5} 0 ${y - 1}Z`}
          fill={col}
          stroke={O}
          strokeWidth="1"
          strokeLinejoin="round"
        />
      ),
    };
  }),
  I("face-beard", "Vollbart", "face", "beard", ({ a, t }) => {
    const { cy, rx, ry } = a.head;
    const col = t === 3 ? "#e8d9a8" : "#5b3a1a";
    const len = ry * (0.45 + t * 0.12);
    const m = a.mouthY;
    return {
      front: (
        <path
          d={`M${-rx * 0.95} ${cy + 2} C${-rx * 0.9} ${cy + ry + len * 0.6} ${-rx * 0.3} ${cy + ry + len} 0 ${cy + ry + len} C${rx * 0.3} ${cy + ry + len} ${rx * 0.9} ${cy + ry + len * 0.6} ${rx * 0.95} ${cy + 2} C${rx * 0.75} ${cy + 14} ${rx * 0.5} ${m - 4} 12 ${m - 3} C8 ${m + 10} -8 ${m + 10} -12 ${m - 3} C${-rx * 0.5} ${m - 4} ${-rx * 0.75} ${cy + 14} ${-rx * 0.95} ${cy + 2}Z`}
          fill={col}
          stroke={O}
          strokeWidth="2"
          strokeLinejoin="round"
        />
      ),
    };
  }),
  I("face-plaster", "Pflaster", "face", "cheek", ({ a }) => (
    {
      front: (
        <g transform={`translate(${a.head.rx * 0.6} ${a.head.cy - a.head.ry * 0.25}) rotate(-28)`}>
          <rect x="-11" y="-4.5" width="22" height="9" rx="4.5" fill="#f2c79b" stroke="#b07a45" strokeWidth="1.2" />
          <rect x="-4" y="-3.5" width="8" height="7" rx="1.5" fill="#e8b585" />
          {[-8, -6, 6, 8].map((dx) => (
            <circle key={dx} cx={dx} cy="0" r="0.6" fill="#b07a45" />
          ))}
        </g>
      ),
    }
  )),
  I("face-blush", "Rouge", "face", "cheek", ({ a }) => ({
    front: (
      <g fill="#ff7aa2" opacity="0.5">
        <ellipse cx={-a.head.rx * 0.55} cy={a.head.cy + 6} rx="7" ry="4.5" />
        <ellipse cx={a.head.rx * 0.55} cy={a.head.cy + 6} rx="7" ry="4.5" />
      </g>
    ),
  })),
  I(
    "face-wreath",
    "Siegerkranz",
    "face",
    "head",
    ({ a, t }) => {
      const col = t === 3 ? GOLD : "#3f9e4a";
      const dark = t === 3 ? GOLD_D : "#2d7a36";
      const cy = a.head.cy - a.head.ry * 0.2;
      const rx = a.head.rx * 0.98;
      const ry = a.head.ry * 0.85;
      const n = 6 + t;
      return {
        front: (
          <g>
            {[-1, 1].map((s) =>
              Array.from({ length: n }, (_, i) => {
                // Blätter von der Schläfe bis kurz vor die Mitte
                const an = Math.PI * (0.05 + (i / n) * 0.42);
                const x = s * Math.cos(an) * rx;
                const y = cy - Math.sin(an) * ry;
                const r = s * (90 - (an * 180) / Math.PI) + (s > 0 ? -50 : 50);
                return <ellipse key={`${s}${i}`} cx={x} cy={y} rx="7" ry="3.4" transform={`rotate(${r} ${x} ${y})`} fill={i % 2 ? col : dark} stroke={O} strokeWidth="1" />;
              }),
            )}
            {t >= 1 && <circle cx="0" cy={cy - ry - 1} r="3" fill={t === 3 ? "#fff" : "#e5484d"} stroke={O} strokeWidth="1" />}
          </g>
        ),
      };
    },
    true,
  ),
  I("face-wings", "Flügel", "face", "back", ({ a, t }) => {
    const col = t === 3 ? GOLD_L : "#ffffff";
    const edge = t === 3 ? GOLD_D : "#9aa4b2";
    const sc = 0.7 + t * 0.08 + a.shoulder.x / 110;
    return {
      back: (
        <g>
          {[-1, 1].map((s) => (
            <g key={s} transform={`translate(${s * a.chest.rx * 0.5} ${a.chest.cy - 6}) scale(${s * sc} ${sc})`} stroke={edge} strokeWidth="1.8" strokeLinejoin="round">
              <path d="M0 0 C20 -40 70 -60 100 -46 C90 -36 84 -30 86 -24 C76 -20 72 -14 74 -6 C62 -2 56 4 56 12 C40 10 24 12 10 18Z" fill={col} />
              <path d="M18 -14 C40 -30 64 -40 86 -40 M20 -4 C40 -14 56 -18 74 -18 M20 6 C34 2 44 2 58 4" fill="none" strokeWidth="1.2" />
            </g>
          ))}
        </g>
      ),
    };
  }),
  I("face-halo", "Heiligenschein", "face", "halo", ({ a, k, t }) => {
    const y = a.head.cy - a.head.ry - 16;
    const rx = a.head.rx * 0.78;
    return {
      front: (
        <g>
          <defs>
            <radialGradient id={`${k}-hg`}>
              <stop offset="0.6" stopColor="#fff6c9" stopOpacity="0.9" />
              <stop offset="1" stopColor="#fff6c9" stopOpacity="0" />
            </radialGradient>
          </defs>
          <ellipse cx="0" cy={y} rx={rx + 10} ry={rx * 0.3 + 8} fill={`url(#${k}-hg)`} opacity={0.5 + t * 0.15} />
          <ellipse cx="0" cy={y} rx={rx} ry={rx * 0.24} fill="none" stroke={GOLD_D} strokeWidth="6" />
          <ellipse cx="0" cy={y} rx={rx} ry={rx * 0.24} fill="none" stroke="#ffe27a" strokeWidth="3.4" />
        </g>
      ),
    };
  }),
  ...COLORS,
];
export const ITEMS: Item[] = ITEMS_RAW.map((i) => (ACT_PETS.has(i.id) ? { ...i, act: true } : i));

/** Schuh über Blitzis Fuß */
function shoe(a: Anchors, o: { upper: string; accent: string; sole: string; laces: boolean; high?: boolean; shine?: boolean }): ReactNode {
  return (
    <g>
      {a.feet.map((f, i) => {
        const ry = f.ry;
        const s = f.x < 0 ? -1 : 1;
        const top = f.y - ry - (o.high ? ry * 0.9 : 1);
        return (
          <g key={i} stroke={O} strokeLinejoin="round">
            {/* Sohle */}
            <path d={`M${f.x - f.rx - 2} ${f.y + 1} Q${f.x - f.rx - 2} ${f.y + ry + 2} ${f.x} ${f.y + ry + 2} Q${f.x + f.rx + 2} ${f.y + ry + 2} ${f.x + f.rx + 2} ${f.y + 1}Z`} fill={o.sole} strokeWidth="2.2" />
            {/* Obermaterial */}
            <path d={`M${f.x - f.rx - 1} ${f.y + 2} C${f.x - f.rx - 1} ${top} ${f.x + f.rx + 1} ${top} ${f.x + f.rx + 1} ${f.y + 2}Z`} fill={o.upper} strokeWidth="2.4" />
            {/* Akzent-Streifen außen */}
            <path d={`M${f.x + s * f.rx * 0.15} ${f.y - ry * 0.05} Q${f.x + s * f.rx * 0.55} ${f.y - ry * 0.55} ${f.x + s * f.rx * 0.95} ${f.y - ry * 0.2}`} fill="none" stroke={o.accent} strokeWidth={Math.max(2, ry * 0.28)} strokeLinecap="round" />
            {o.laces &&
              [0, 1, 2].map((j) => (
                <path key={j} d={`M${f.x - f.rx * 0.28} ${f.y - ry * 0.3 - j * ry * 0.22} l${f.rx * 0.56} ${-ry * 0.06}`} stroke={o.upper === "#ffffff" ? "#9aa4b2" : "#fff"} strokeWidth="1.6" strokeLinecap="round" />
              ))}
            {o.shine && <path d={`M${f.x - f.rx * 0.6} ${f.y - ry * 0.5} q${f.rx * 0.3} -${ry * 0.4} ${f.rx * 0.6} -${ry * 0.45}`} stroke="#fff" strokeWidth="2" fill="none" strokeLinecap="round" />}
          </g>
        );
      })}
    </g>
  );
}

export const ITEM_BY_ID = new Map(ITEMS.map((i) => [i.id, i]));

/** Welche Items Blitzi wirklich trägt: je Platz höchstens so viele, das zuletzt gewählte gewinnt */
export function wornItems(ids: string[] | undefined): { item: Item; n: number }[] {
  const list = ids ?? [];
  const used = new Map<Slot, number>();
  const out: { item: Item; n: number }[] = [];
  for (let i = list.length - 1; i >= 0; i--) {
    const item = ITEM_BY_ID.get(list[i]);
    if (!item || out.some((w) => w.item === item)) continue;
    const n = used.get(item.slot) ?? 0;
    if (n >= SLOTS[item.slot]) continue;
    used.set(item.slot, n + 1);
    out.push({ item, n });
  }
  return out.sort((x, y) => SLOT_ORDER.indexOf(x.item.slot) - SLOT_ORDER.indexOf(y.item.slot));
}

/** Trägt Blitzi eine Kopfbedeckung statt der eigenen Kappe? */
export const hidesCap = (ids: string[] | undefined) => wornItems(ids).some((w) => w.item.hat);

/** Ebenen: hinter dem Körper, auf dem Rumpf (Oberteile), auf den Beinen (Hosen, Schuhe), vor allem */
export function itemLayer(ids: string[] | undefined, a: Anchors, layer: Layer, uid = "i"): ReactNode[] {
  const t = tierOf(a.stage);
  const worn = wornItems(ids);
  const count = (slot: Slot) => worn.filter((w) => w.item.slot === slot).length;
  // Blitzi-Frau: Sport-BH direkt auf dem Rumpf, Wimpern/Rouge vor Brillen, Bärten und Hüten
  const femAll = worn.some((w) => w.item.fem) ? femLayers(a, t, `${uid}-fem`, count("top") > 0, count("eyes") > 0) : null;
  const fem = femAll?.[layer];
  const femAt = SLOT_ORDER.indexOf(layer === "front" ? "beard" : "color");
  const out: ReactNode[] = [];
  let placed = !fem;
  for (const { item, n } of worn) {
    if (!placed && SLOT_ORDER.indexOf(item.slot) >= femAt) {
      out.push(<g key="fem">{fem}</g>);
      placed = true;
    }
    const part = item.render({ a, t, k: `${uid}-${item.id}-${n}`, n, m: count(item.slot) })[layer];
    if (part) out.push(<g key={`${item.id}-${n}`}>{part}</g>);
  }
  if (!placed) out.push(<g key="fem">{fem}</g>);
  // mit Oberteil: Oberweite als Linien über dem Stoff
  if (layer === "body" && femAll?.over) out.push(<g key="fem-over">{femAll.over}</g>);
  return out;
}

/** Trägt Blitzi eine Frauenfrisur? (dann femininer Körperbau) */
export const isFem = (ids: string[] | undefined) => wornItems(ids).some((w) => w.item.fem);

/** Gewählte Blitzi-Farbe (die zuletzt gewählte) */
export const skinOf = (ids: string[] | undefined): Skin | undefined => wornItems(ids).find((w) => w.item.skin)?.item.skin;

/** Spitzname vor dem Namen: „Stromi (Mia Lang)“ */
export const blitziName = (personName: string, nickname: string | null | undefined) =>
  nickname ? `${nickname} (${personName})` : personName;
