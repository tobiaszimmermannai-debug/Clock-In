// Blitzis Items: 100 Stück, je Prestige (Stufe 30 erreicht) wählt man eines – es bleibt für immer.
// Jedes Item ist eine eigene SVG-Zeichnung (keine Emojis am Körper) und sitzt an Ankerpunkten, die Blitzi je Stufe
// neu berechnet (Kopf, Augen, Hände, Arme, Rumpf, Beine, Füße). Die Items entwickeln sich mit:
// Stufe 1–7 einfach, ab 8 mit mehr Details, ab 20 größer/edler, Stufe 30 in Gold-Edition.
// Pro Platz (Kopf, Augen, Oberteil, Hand …) trägt Blitzi immer nur ein Item – das zuletzt gewählte gewinnt.
import type { ReactNode } from "react";

export type ItemCat = "pet" | "glasses" | "hat" | "tattoo" | "prop" | "outfit" | "shoes" | "effect" | "face";

export const ITEM_CATS: { id: ItemCat; label: string }[] = [
  { id: "pet", label: "Haustiere" },
  { id: "glasses", label: "Brillen" },
  { id: "hat", label: "Kopfbedeckung" },
  { id: "tattoo", label: "Tattoos" },
  { id: "prop", label: "Props" },
  { id: "outfit", label: "Kleidung & Accessoires" },
  { id: "shoes", label: "Schuhe" },
  { id: "effect", label: "Effekte" },
  { id: "face", label: "Gesicht & Extras" },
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
  feet: { x: number; y: number; rx: number; ry: number }[];
  torsoClip: string;
  /** Füllung von Blitzis Haut (Farbverlauf) – zum Nachzeichnen der Pfote über gehaltenen Dingen */
  skin: string;
};

type Layer = "back" | "body" | "legs" | "front";
type Layers = Partial<Record<Layer, ReactNode>>;
type Ctx = { a: Anchors; t: 0 | 1 | 2 | 3; k: string; n: number };

/** Plätze am Körper – je Platz höchstens so viele Items gleichzeitig (Reihenfolge = Zeichenreihenfolge) */
const SLOTS = {
  aura: 1,
  back: 1,
  pet: 2,
  chestTattoo: 1,
  tattoo: 2,
  top: 1,
  shoes: 1,
  belt: 1,
  neck: 1,
  wrist: 1,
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
const petPos = (c: Ctx) => {
  const a = c.a;
  const x = c.n === 0 ? -Math.min(126, a.bellyRx + 34) : Math.min(126, a.bellyRx + 50);
  return { x, size: 34 + c.t * 5 };
};
const pet =
  (glyph: string, scale = 1, faceLeft = true): Item["render"] =>
  (c) => {
    const { x, size } = petPos(c);
    const s = size * scale;
    // Tiere schauen zu Blitzi
    const flip = (c.n === 0) === faceLeft;
    return {
      front: (
        <g>
          <ellipse cx={x} cy={1} rx={s * 0.42} ry="3.5" fill="#000" opacity="0.1" />
          <text x={x} y={-s * 0.42} fontSize={s} textAnchor="middle" dominantBaseline="central" transform={flip ? `translate(${2 * x} 0) scale(-1 1)` : undefined} style={{ userSelect: "none" }}>
            {glyph}
          </text>
          {c.t === 3 && star(x + s * 0.3, -s * 0.95, 4.5, GOLD, GOLD_D, 0.8)}
        </g>
      ),
    };
  };

// ---------------------------------------------------------------------------------------------
// Katalog
// ---------------------------------------------------------------------------------------------
const I = (id: string, name: string, cat: ItemCat, slot: Slot, render: Item["render"], hat = false): Item => ({ id, name, cat, slot, render, hat });

export const ITEMS: Item[] = [
  // ------------------------------------------------------------- Haustiere (15)
  I("pet-dog", "Hund", "pet", "pet", pet("🐕", 1.1)),
  I("pet-cat", "Katze", "pet", "pet", pet("🐈", 1)),
  I("pet-fish", "Fisch im Glas", "pet", "pet", (c) => {
    const { x, size } = petPos(c);
    const r = size * 0.5;
    const cy = -r - 1;
    return {
      front: (
        <g>
          <ellipse cx={x} cy={1} rx={r * 0.8} ry="3.5" fill="#000" opacity="0.1" />
          <path d={`M${x - r * 0.55} ${cy - r * 0.82} A${r} ${r} 0 1 0 ${x + r * 0.55} ${cy - r * 0.82}`} fill="#cfeeff" fillOpacity="0.55" stroke="#7fb6d6" strokeWidth="2" />
          <path d={`M${x - r * 0.9} ${cy - r * 0.15} Q${x} ${cy - r * 0.32} ${x + r * 0.9} ${cy - r * 0.15} A${r} ${r} 0 0 1 ${x - r * 0.9} ${cy - r * 0.15}Z`} fill="#5ab3e8" opacity="0.5" />
          <ellipse cx={x} cy={cy - r * 0.82} rx={r * 0.58} ry={r * 0.12} fill="none" stroke="#7fb6d6" strokeWidth="2" />
          <path d={`M${x + r * 0.5} ${cy + r * 0.85} q-3 -6 -1 -10 M${x - r * 0.4} ${cy + r * 0.85} q2 -5 0 -8`} stroke="#3f9e4a" strokeWidth="2" fill="none" strokeLinecap="round" />
          <g transform={`translate(${x} ${cy + r * 0.2}) scale(${(r / 22) * (c.n === 0 ? -1 : 1)} ${r / 22})`}>
            <path d="M-10 0 C-6 -8 6 -8 9 0 C6 8 -6 8 -10 0Z" fill="#ff8a3d" stroke={O} strokeWidth="1.4" />
            <path d="M-9 0 L-17 -6 L-15 0 L-17 6Z" fill="#ff6a1d" stroke={O} strokeWidth="1.4" strokeLinejoin="round" />
            <path d="M-2 -6 v12" stroke="#fff" strokeWidth="2" />
            <circle cx="4" cy="-1.5" r="1.6" fill={O} />
          </g>
          <circle cx={x + r * 0.35} cy={cy - r * 0.4} r="2" fill="none" stroke="#fff" strokeWidth="1" />
          <circle cx={x + r * 0.45} cy={cy - r * 0.62} r="1.3" fill="none" stroke="#fff" strokeWidth="1" />
          <path d={`M${x - r * 0.65} ${cy - r * 0.3} q-3 6 0 12`} stroke="#fff" strokeWidth="2" fill="none" opacity="0.7" strokeLinecap="round" />
        </g>
      ),
    };
  }),
  I("pet-hamster", "Hamster", "pet", "pet", pet("🐹", 0.8, false)),
  I("pet-rabbit", "Kaninchen", "pet", "pet", pet("🐇", 1)),
  I("pet-parrot", "Papagei", "pet", "pet", pet("🦜", 1)),
  I("pet-turtle", "Schildkröte", "pet", "pet", pet("🐢", 0.95)),
  I("pet-frog", "Frosch", "pet", "pet", pet("🐸", 0.85, false)),
  I("pet-snake", "Schlange", "pet", "pet", pet("🐍", 1)),
  I("pet-gecko", "Gecko", "pet", "pet", pet("🦎", 0.95)),
  I("pet-budgie", "Wellensittich", "pet", "pet", pet("🐦", 0.8)),
  I("pet-axolotl", "Axolotl", "pet", "pet", (c) => {
    const { x, size } = petPos(c);
    const s = size / 34;
    const flip = c.n === 0 ? 1 : -1;
    return {
      front: (
        <g>
          <ellipse cx={x} cy={1} rx={14 * s} ry="3.5" fill="#000" opacity="0.1" />
          <g transform={`translate(${x} ${-9 * s}) scale(${s * flip} ${s})`} stroke={O} strokeWidth="1.6" strokeLinejoin="round">
            <path d="M-6 2 C-14 2 -22 -2 -24 -8 C-18 -4 -12 -4 -8 -4Z" fill="#ffb3c7" />
            <ellipse cx="0" cy="2" rx="11" ry="7" fill="#ffc4d4" />
            <path d="M-6 8 l-2 4 M4 8 l2 4" strokeWidth="2.2" strokeLinecap="round" />
            <path d="M3 -6 q-2 -8 -7 -9 q3 5 3 9z M15 -6 q0 -9 5 -12 q-1 6 -2 12z" fill="#ff7aa2" />
            <ellipse cx="9" cy="-2" rx="9" ry="7.5" fill="#ffc4d4" />
            <path d="M19 -9 q4 -3 6 0 M19 -5 q5 -1 6 2 M18 -1 q4 1 4 4" fill="none" stroke="#ff7aa2" strokeWidth="2.4" strokeLinecap="round" />
            <circle cx="12" cy="-4" r="1.6" fill={O} stroke="none" />
            <circle cx="6" cy="-4" r="1.6" fill={O} stroke="none" />
            <path d="M7 1 q2 2 4 0" fill="none" strokeWidth="1.2" />
          </g>
          {c.t === 3 && star(x, -26 * s, 4.5, GOLD, GOLD_D, 0.8)}
        </g>
      ),
    };
  }),
  I("pet-dragon", "Mini-Drache", "pet", "pet", pet("🐉", 1.15)),
  I("pet-chick", "Küken", "pet", "pet", pet("🐤", 0.75, false)),
  I("pet-hedgehog", "Igel", "pet", "pet", pet("🦔", 0.85)),

  // ------------------------------------------------------------- Brillen (10)
  I("glasses-sun", "Klassische Sonnenbrille", "glasses", "eyes", ({ a, t }) => ({
    front: lenses(a, (cx, cy) => rr(cx, cy + 1, 17, 13, 4), "#1d1d22", t === 3 ? GOLD : "#111", 2.4),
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

  // ------------------------------------------------------------- Schuhe (5)
  I("shoes-sneaker", "Sneaker", "shoes", "shoes", ({ a, t }) => ({
    legs: shoe(a, { upper: ["#ffffff", "#ffffff", "#1d1d22", "#ffffff"][t], accent: ["#2f80ed", "#e5484d", "#22d3ee", GOLD][t], sole: t === 2 ? "#22d3ee" : "#f4f4f4", laces: true }),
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
];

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
  return wornItems(ids).flatMap(({ item, n }) => {
    const part = item.render({ a, t, k: `${uid}-${item.id}-${n}`, n })[layer];
    return part ? [<g key={`${item.id}-${n}`}>{part}</g>] : [];
  });
}

/** Spitzname vor dem Namen: „Stromi (Mia Lang)“ */
export const blitziName = (personName: string, nickname: string | null | undefined) =>
  nickname ? `${nickname} (${personName})` : personName;
