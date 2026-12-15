import React, { useState } from 'react';
import { Popover, PopoverContent, PopoverTrigger } from '@/components/ui/popover';
import { Button } from '@/components/ui/button';
import { Input } from '@/components/ui/input';
import {
  CalendarColorCategory,
  CalendarColorPrefs,
  CATEGORY_LABELS,
  CURATED_ACCENTS,
  DEFAULT_CALENDAR_COLORS,
  AA_SMALL_TEXT,
  accentContrast,
  chipStyleFor,
} from '@/lib/calendarColors';
import { RotateCcw } from 'lucide-react';

// CalendarColorLegend — Worker UX slice 1 item 4. Five swatches, one per
// category; clicking opens a picker with curated tint-safe accents plus a
// custom-hex entry guarded by the AA contrast check. "Reset to defaults"
// restores the approved swatch set. The legend always reflects the
// worker's CURRENT colors because it renders from the same prefs the
// eventStyleGetter consumes.

interface Props {
  prefs: CalendarColorPrefs;
  onChange: (next: CalendarColorPrefs) => void;
}

// Live chip preview — renders the exact tint/text/edge the calendar will
// use for this accent, in the active theme.
const SwatchDot: React.FC<{ accent: string; edge?: string; size?: string }> = ({ accent, edge, size = 'w-4 h-4' }) => {
  const s = chipStyleFor(accent, edge);
  return (
    <span
      className={`${size} rounded-sm inline-block shrink-0`}
      style={{ backgroundColor: s.backgroundColor, borderLeft: s.borderLeft, opacity: 1 }}
    />
  );
};

const CategoryPicker: React.FC<{
  category: CalendarColorCategory;
  prefs: CalendarColorPrefs;
  onChange: (next: CalendarColorPrefs) => void;
}> = ({ category, prefs, onChange }) => {
  const current = prefs[category];
  const [hex, setHex] = useState('');
  const [error, setError] = useState<string | null>(null);

  const setAccent = (accent: string, edge?: string) => {
    onChange({ ...prefs, [category]: { accent, ...(edge ? { edge } : {}) } });
    setError(null);
  };

  const applyHex = () => {
    const value = hex.trim();
    if (!/^#?[0-9a-fA-F]{6}$/.test(value)) {
      setError('Enter a 6-digit hex color, like #3B82F6');
      return;
    }
    const normalized = value.startsWith('#') ? value : `#${value}`;
    const ratio = accentContrast(normalized);
    if (ratio === null) {
      setError("Couldn't read that color — try again");
      return;
    }
    if (ratio < AA_SMALL_TEXT) {
      setError(
        `That color is too close to the background for readable text ` +
        `(contrast ${ratio.toFixed(1)}:1, needs ${AA_SMALL_TEXT}:1). Try a deeper or brighter shade.`,
      );
      return;
    }
    // Custom accent replaces the tint; 'offer' keeps its amber edge since
    // that edge is the semantic "related to a booked call" marker.
    setAccent(normalized, category === 'offer' ? 'var(--primary)' : undefined);
    setHex('');
  };

  const isDefault =
    current.accent === DEFAULT_CALENDAR_COLORS[category].accent &&
    (current.edge ?? '') === (DEFAULT_CALENDAR_COLORS[category].edge ?? '');

  return (
    <div className="space-y-3">
      <p className="text-sm font-medium">{CATEGORY_LABELS[category]}</p>

      {/* Live preview of the chip this category will render as */}
      <div className="flex items-center gap-2 rounded-md border border-border/60 px-2 py-1.5">
        <SwatchDot accent={current.accent} edge={current.edge} size="w-6 h-4" />
        <span className="text-xs text-muted-foreground truncate">
          {current.accent.startsWith('var(') ? current.accent.slice(4, -1) : current.accent}
        </span>
      </div>

      <div className="grid grid-cols-4 gap-2">
        {CURATED_ACCENTS.map((c) => {
          const active = current.accent === c.value;
          return (
            <button
              key={c.value}
              type="button"
              title={c.label}
              aria-label={c.label}
              onClick={() => setAccent(c.value, category === 'offer' ? 'var(--primary)' : undefined)}
              className={`h-9 rounded-md border-2 overflow-hidden transition-colors ${
                active ? 'border-foreground' : 'border-transparent hover:border-border'
              }`}
            >
              <span className="block w-full h-full" style={swatchBackground(c.value)} />
            </button>
          );
        })}
      </div>

      <div className="flex gap-2">
        <Input
          value={hex}
          onChange={(e) => { setHex(e.target.value); setError(null); }}
          onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); applyHex(); } }}
          placeholder="Custom hex, e.g. #3B82F6"
          className="h-9 text-xs"
          aria-label="Custom hex color"
        />
        <Button size="sm" variant="outline" className="h-9 shrink-0" onClick={applyHex}>
          Apply
        </Button>
      </div>
      {error && <p className="text-xs text-destructive">{error}</p>}

      <Button
        size="sm"
        variant="ghost"
        className="w-full justify-start text-muted-foreground"
        disabled={isDefault}
        onClick={() => onChange({ ...prefs, [category]: { ...DEFAULT_CALENDAR_COLORS[category] } })}
      >
        <RotateCcw className="h-3.5 w-3.5 mr-2" />
        Reset to default
      </Button>
    </div>
  );
};

// Curated swatch fill: token accents resolve to their current-theme color
// via a probe-free trick — chipStyleFor gives concrete rgb for the tint,
// but for the DOT we want the saturated accent. Resolve through the same
// probe used by chipStyleFor by rendering the accent as a solid color.
function swatchBackground(value: string): React.CSSProperties {
  if (value.startsWith('#')) return { backgroundColor: value };
  // var(--token) → use the token directly; the browser resolves it.
  if (value.startsWith('var(')) {
    const token = value.slice(4, -1); // '--primary'
    return { backgroundColor: `hsl(var(${token}))` };
  }
  return { backgroundColor: value };
}

const CalendarColorLegend: React.FC<Props> = ({ prefs, onChange }) => {
  const [openCategory, setOpenCategory] = useState<CalendarColorCategory | null>(null);

  return (
    <div className="flex flex-wrap items-center gap-4 text-sm">
      {CALENDAR_LEGEND_ORDER.map((cat) => (
        <Popover
          key={cat}
          open={openCategory === cat}
          onOpenChange={(open) => setOpenCategory(open ? cat : null)}
        >
          <PopoverTrigger asChild>
            <button
              type="button"
              className="flex items-center gap-2 rounded-md px-1.5 py-1 hover:bg-muted/60 transition-colors"
              title={`Customize ${CATEGORY_LABELS[cat]} color`}
            >
              <SwatchDot accent={prefs[cat].accent} edge={prefs[cat].edge} />
              <span>{CATEGORY_LABELS[cat]}</span>
            </button>
          </PopoverTrigger>
          <PopoverContent className="w-64" align="start">
            <CategoryPicker category={cat} prefs={prefs} onChange={onChange} />
          </PopoverContent>
        </Popover>
      ))}
    </div>
  );
};

// Legend order matches the approved swatch description: the thing crew
// scan for first.
const CALENDAR_LEGEND_ORDER: CalendarColorCategory[] = [
  'booked',
  'offer',
  'completed',
  'reminder',
  'note',
];

export default CalendarColorLegend;
