#!/usr/bin/env node
// Invariant-2 guard (catalog thin slice): my_rate_cents must never feed
// matching, scoring, ranking, or aggregates. The only permitted references
// are the migration that defines the column and owner-scoped app paths.
// This script fails if the column name appears anywhere else in src/ or
// supabase/ outside the allowlist.
import fs from 'fs';
import path from 'path';

const ROOT = path.resolve(process.cwd());
const NEEDLE = 'my_rate_cents';

// Allowed references:
//  - the migration(s) that define the column/table (schema evidence)
//  - pgTAP tests asserting the owner-only posture
//  - owner-scoped UI/service code added by C1-2/C3 work (none yet — add
//    entries here ONLY for genuinely owner-scoped consumers, with a comment)
const ALLOW = [
  /^supabase\/migrations\//,
  /^supabase\/tests\//,
  // Type declaration only — not a data consumer. Any file that actually
  // READS the column for matching/scoring/aggregates is a violation.
  /^src\/lib\/types\.ts$/,
];

function* walk(dir) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) {
      if (e.name === 'node_modules' || e.name === '.git' || e.name === 'dist') continue;
      yield* walk(p);
    } else if (/\.(ts|tsx|sql|js|mjs)$/.test(e.name)) {
      yield p;
    }
  }
}

let violations = 0;
for (const base of ['src', 'supabase']) {
  const abs = path.join(ROOT, base);
  if (!fs.existsSync(abs)) continue;
  for (const f of walk(abs)) {
    const rel = path.relative(ROOT, f).split(path.sep).join('/');
    if (ALLOW.some((re) => re.test(rel))) continue;
    const text = fs.readFileSync(f, 'utf8');
    if (text.includes(NEEDLE)) {
      violations++;
      console.log(`INVARIANT-2 VIOLATION: ${rel} references ${NEEDLE} outside owner-scoped paths`);
    }
  }
}
if (violations) {
  console.error(`\nmy_rate_cents guard: ${violations} violation(s). The column is worker-private — owner invoice prefill and ledger views only.`);
  process.exit(1);
}
console.log('my_rate_cents guard: clean.');
