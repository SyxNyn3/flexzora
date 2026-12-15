// Calendar category colors — Worker UX slice 1 item 4.
//
// Five worker-customizable categories, each rendered as a tinted chip:
// accent color at ~16% over the theme background, readable text picked by
// measured contrast, and a solid left border carrying the hue. Defaults
// are the Sixnyn-approved swatches (Dec 15 amendment):
//
//   booked     — amber (--primary): confirmed/accepted/in-progress calls
//   offer      — neutral gray tint + amber edge: published/open offers
//   completed  — muted gray
//   reminder   — red (--destructive), high priority only; icon/label carry
//                priority for medium/low so hue stays meaningful
//   note       — slate blue (--secondary) default for NEW notes; existing
//                notes keep their stored per-note color
//
// Accent values are either a theme token reference ('var(--primary)') —
// resolved at render time so light/dark stay correct — or a '#rrggbb'
// custom hex chosen through the legend picker.
//
// Persistence: localStorage per user (fz:calendar-colors:<uid>) as the
// interim store — there is no user-prefs table today. A durable
// per-account store is PROPOSE FIRST (schema); this module is the single
// seam to swap when it lands.

export type CalendarColorCategory = 'booked' | 'offer' | 'completed' | 'reminder' | 'note';

export const CALENDAR_COLOR_CATEGORIES: CalendarColorCategory[] = [
  'booked',
  'offer',
  'completed',
  'reminder',
  'note',
];

export const CATEGORY_LABELS: Record<CalendarColorCategory, string> = {
  booked: 'Booked call',
  offer: 'Pending offer',
  completed: 'Completed',
  reminder: 'Reminder',
  note: 'Personal note',
};

export interface CategoryColor {
  /** Tint + text source. 'var(--token)' or '#rrggbb'. */
  accent: string;
  /** Optional separate edge color — 'offer' keeps the amber "related to a
   *  booked call" edge even when its tint is customized. */
  edge?: string;
}

export type CalendarColorPrefs = Record<CalendarColorCategory, CategoryColor>;

export const DEFAULT_CALENDAR_COLORS: CalendarColorPrefs = {
  booked: { accent: 'var(--primary)' },
  offer: { accent: 'var(--muted-foreground)', edge: 'var(--primary)' },
  completed: { accent: 'var(--muted-foreground)' },
  reminder: { accent: 'var(--destructive)' },
  note: { accent: 'var(--secondary)' },
};

// Curated picker set — every entry is a theme token so tint-safe in both
// themes. Custom hex entry is validated by the contrast guard before save.
export const CURATED_ACCENTS: { label: string; value: string }[] = [
  { label: 'Amber', value: 'var(--primary)' },
  { label: 'Steel blue', value: 'var(--secondary)' },
  { label: 'Green', value: 'var(--success)' },
  { label: 'Amber light', value: 'var(--warning)' },
  { label: 'Red', value: 'var(--destructive)' },
  { label: 'Gray', value: 'var(--muted-foreground)' },
  { label: 'Violet', value: 'var(--chart-4)' },
];

const STORAGE_PREFIX = 'fz:calendar-colors:';

export function loadCalendarColors(userId: string | undefined): CalendarColorPrefs {
  const base = { ...DEFAULT_CALENDAR_COLORS };
  if (!userId || typeof window === 'undefined') return base;
  try {
    const raw = window.localStorage.getItem(STORAGE_PREFIX + userId);
    if (!raw) return base;
    const parsed = JSON.parse(raw) as Partial<CalendarColorPrefs>;
    for (const cat of CALENDAR_COLOR_CATEGORIES) {
      const v = parsed?.[cat];
      if (v && typeof v.accent === 'string' && v.accent.trim()) {
        base[cat] = { accent: v.accent, ...(typeof v.edge === 'string' && v.edge ? { edge: v.edge } : {}) };
      }
    }
    return base;
  } catch {
    return base;
  }
}

export function saveCalendarColors(userId: string | undefined, prefs: CalendarColorPrefs) {
  if (!userId || typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(STORAGE_PREFIX + userId, JSON.stringify(prefs));
  } catch {
    // Storage full/blocked — colors still apply for the session.
  }
}

// ---------------------------------------------------------------------------
// Color math — everything below exists to guarantee WCAG AA on chips.
// ---------------------------------------------------------------------------

function hexToRgb(hex: string): [number, number, number] | null {
  const m = /^#?([0-9a-f]{6})$/i.exec(hex.trim());
  if (!m) return null;
  const n = parseInt(m[1], 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

function channelLum(c: number): number {
  const v = c / 255;
  return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
}

function relLuminance(rgb: [number, number, number]): number {
  return 0.2126 * channelLum(rgb[0]) + 0.7152 * channelLum(rgb[1]) + 0.0722 * channelLum(rgb[2]);
}

function contrastRatio(a: [number, number, number], b: [number, number, number]): number {
  const la = relLuminance(a), lb = relLuminance(b);
  const [hi, lo] = la >= lb ? [la, lb] : [lb, la];
  return (hi + 0.05) / (lo + 0.05);
}

function blend(fg: [number, number, number], alpha: number, bg: [number, number, number]): [number, number, number] {
  return [
    fg[0] * alpha + bg[0] * (1 - alpha),
    fg[1] * alpha + bg[1] * (1 - alpha),
    fg[2] * alpha + bg[2] * (1 - alpha),
  ];
}

// Resolve any accent string to sRGB. 'var(--token)' goes through a probe
// element so the CURRENT theme's value is used; '#rrggbb' parses directly.
let probeEl: HTMLElement | null = null;
function resolveAccent(accent: string): [number, number, number] | null {
  if (typeof document === 'undefined') return null;
  if (!probeEl) {
    probeEl = document.createElement('span');
    probeEl.style.display = 'none';
    document.body.appendChild(probeEl);
  }
  try {
    // Accept 'var(--x)', 'hsl(...)', '#hex', or bare 'h s% l%' triplet.
    // Tokens hold bare HSL triplets ("32 95% 38%"), so a var() reference
    // must be wrapped in hsl() to be a valid color.
    const css = accent.startsWith('var(')
      ? `hsl(${accent})`
      : accent.startsWith('hsl(') || accent.startsWith('#')
        ? accent
        : `hsl(${accent})`;
    probeEl.style.color = '';
    probeEl.style.color = css;
    const computed = getComputedStyle(probeEl).color; // always 'rgb(r, g, b)'
    const m = /rgba?\((\d+)[,\s]+(\d+)[,\s]+(\d+)/.exec(computed);
    if (m) return [Number(m[1]), Number(m[2]), Number(m[3])];
    return hexToRgb(accent);
  } catch {
    return hexToRgb(accent);
  }
}

function themeBackground(): [number, number, number] {
  if (typeof document === 'undefined') return [255, 255, 255];
  try {
    probeEl ??= (() => { const e = document.createElement('span'); e.style.display = 'none'; document.body.appendChild(e); return e; })();
    probeEl.style.backgroundColor = '';
    probeEl.style.backgroundColor = 'hsl(var(--card))';
    const computed = getComputedStyle(probeEl).backgroundColor;
    const m = /rgba?\((\d+)[,\s]+(\d+)[,\s]+(\d+)/.exec(computed);
    if (m) return [Number(m[1]), Number(m[2]), Number(m[3])];
  } catch { /* fall through */ }
  return [255, 255, 255];
}

function themeForeground(): [number, number, number] {
  if (typeof document === 'undefined') return [17, 24, 39];
  try {
    probeEl ??= (() => { const e = document.createElement('span'); e.style.display = 'none'; document.body.appendChild(e); return e; })();
    probeEl.style.color = '';
    probeEl.style.color = 'hsl(var(--foreground))';
    const computed = getComputedStyle(probeEl).color;
    const m = /rgba?\((\d+)[,\s]+(\d+)[,\s]+(\d+)/.exec(computed);
    if (m) return [Number(m[1]), Number(m[2]), Number(m[3])];
  } catch { /* fall through */ }
  return [17, 24, 39];
}

const NEAR_BLACK: [number, number, number] = [15, 23, 42];
const WHITE: [number, number, number] = [255, 255, 255];

export interface ChipStyle {
  backgroundColor: string;
  color: string;
  borderLeft: string;
  borderRadius: string;
  opacity: number;
  display: string;
}

const TINT_ALPHA = 0.16;

/**
 * Build the inline style for one event chip. `accent` may be a token var or
 * hex; the returned colors are concrete rgb()/hex strings safe to inline.
 * Text color is whichever of {foreground, near-black, white} maximizes
 * contrast against the blended tint — guaranteed ≥ the best achievable.
 */
export function chipStyleFor(accent: string, edge?: string): ChipStyle {
  const accentRgb = resolveAccent(accent);
  const bg = themeBackground();
  const edgeRgb = edge ? resolveAccent(edge) : accentRgb;

  let backgroundColor = 'hsl(var(--muted))';
  let color = 'hsl(var(--foreground))';
  // Border color must be a concrete color — a bare 'var(--token)' holds an
  // HSL triplet and is invalid as a border-color, so always resolve.
  let borderColor = accent.startsWith('#') ? accent : 'currentColor';

  if (accentRgb) {
    const tint = blend(accentRgb, TINT_ALPHA, bg);
    const toCss = (c: [number, number, number]) => `rgb(${c[0] | 0}, ${c[1] | 0}, ${c[2] | 0})`;
    backgroundColor = toCss(tint);
    borderColor = toCss(accentRgb);
    // Pick the highest-contrast text among theme foreground and the two
    // extremes; on a light tint dark text wins, on a dark tint light wins.
    const fg = themeForeground();
    const candidates: [number, number, number][] = [fg, NEAR_BLACK, WHITE];
    let best = fg, bestRatio = -1;
    for (const c of candidates) {
      const r = contrastRatio(c, tint);
      if (r > bestRatio) { bestRatio = r; best = c; }
    }
    color = toCss(best);
    if (edge && edgeRgb) {
      borderColor = edge.startsWith('#')
        ? edge
        : `rgb(${edgeRgb[0] | 0}, ${edgeRgb[1] | 0}, ${edgeRgb[2] | 0})`;
    }
  }

  return {
    backgroundColor,
    color,
    borderLeft: `3px solid ${borderColor}`,
    borderRadius: '4px',
    opacity: 0.85,
    display: 'block',
  };
}

/**
 * Contrast guard for the picker's custom-hex path. Returns the best
 * achievable text/background contrast for a chip in this accent, or null
 * if the accent can't be resolved. AA for small text = 4.5:1.
 */
export function accentContrast(accent: string): number | null {
  const accentRgb = resolveAccent(accent);
  if (!accentRgb) return null;
  const tint = blend(accentRgb, TINT_ALPHA, themeBackground());
  const fg = themeForeground();
  const candidates: [number, number, number][] = [fg, NEAR_BLACK, WHITE];
  let best = 0;
  for (const c of candidates) best = Math.max(best, contrastRatio(c, tint));
  return best;
}

export const AA_SMALL_TEXT = 4.5;
