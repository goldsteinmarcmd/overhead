#!/usr/bin/env node
/**
 * Builds the public download bundle from the runtime data files.
 *
 *   node scripts/build-downloads.js
 *
 * Reads   data/catalog.json, data/meta.json, data/curated.json,
 *         data/enrichment.json, data/satmeta.json, data/gcat.json, data/dimensions.json
 * Writes  downloads/satellites.csv        one row per tracked object, joined + flat
 *         downloads/satellites.json       same rows as objects
 *         downloads/tle.txt               3LE text for SGP4 propagators
 *         downloads/tle.csv              norad, name, epoch, both element lines
 *         downloads/dossiers.csv          one row per hand-researched mission
 *         downloads/dossiers.json         same, with nested purpose/results intact
 *         downloads/dossier_results.csv   one row per dated result bullet
 *         downloads/dimensions.csv        physical sizes for dossier missions
 *         downloads/summary_*.csv         counts by category / country / operator / orbit
 *         downloads/README.md             data dictionary + provenance
 *         downloads/manifest.json         file list (downloads.html renders it)
 *         downloads/overhead-data.zip     everything above, if `zip` is available
 *
 * Run after build.js / build-enrichment.js / build-satmeta.js.
 */

const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const ROOT = path.join(__dirname, '..');
const DATA = path.join(ROOT, 'data');
const OUT = path.join(ROOT, 'downloads');

const read = (f) => JSON.parse(fs.readFileSync(path.join(DATA, f), 'utf8'));

const catalog = read('catalog.json');
const meta = read('meta.json');
const curated = read('curated.json');
const enrichment = read('enrichment.json');
const satmeta = read('satmeta.json');
const dimensions = read('dimensions.json');
const gcat = read('gcat.json');

fs.mkdirSync(OUT, { recursive: true });

// ------------------------------------------------------------------- helpers

/** RFC 4180 field. Newlines and tabs collapse to spaces so a row stays a line. */
function cell(v) {
  if (v == null) return '';
  if (typeof v === 'number') return Number.isFinite(v) ? String(v) : '';
  if (typeof v === 'boolean') return v ? 'true' : 'false';
  const s = String(v).replace(/\s*[\r\n\t]+\s*/g, ' ').trim();
  return /[",]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

function writeCsv(file, columns, rows) {
  const body = [columns.join(',')];
  for (const row of rows) body.push(columns.map((c) => cell(row[c])).join(','));
  const text = `${body.join('\n')}\n`;
  fs.writeFileSync(path.join(OUT, file), text);
  return { file, rows: rows.length, columns: columns.length };
}

function writeJson(file, value, { compact = false } = {}) {
  const text = compact ? JSON.stringify(value) : JSON.stringify(value, null, 1);
  fs.writeFileSync(path.join(OUT, file), `${text}\n`);
  return { file };
}

const list = (v) => (Array.isArray(v) && v.length ? v.join('; ') : null);

/** TLE epoch (line 1, cols 19-32) as an ISO instant. */
function tleEpoch(l1) {
  if (!l1 || l1.length < 32) return null;
  const yy = Number(l1.slice(18, 20));
  const doy = Number(l1.slice(20, 32));
  if (!Number.isFinite(yy) || !Number.isFinite(doy)) return null;
  const year = yy < 57 ? 2000 + yy : 1900 + yy;
  const ms = Date.UTC(year, 0, 1) + (doy - 1) * 86400000;
  return new Date(ms).toISOString().replace(/\.\d{3}Z$/, 'Z');
}

const round = (n, p) => (Number.isFinite(n) ? Number(n.toFixed(p)) : null);

/** Eccentricity (line 2, cols 27-33, implied leading decimal) and mean motion. */
function elements(l2) {
  if (!l2 || l2.length < 63) return { ecc: null, mm: null, periodMin: null };
  const ecc = Number(`0.${l2.slice(26, 33).trim()}`);
  const mm = Number(l2.slice(52, 63));
  return {
    ecc: Number.isFinite(ecc) ? ecc : null,
    mm: Number.isFinite(mm) ? mm : null,
    periodMin: Number.isFinite(mm) && mm > 0 ? round(1440 / mm, 2) : null,
  };
}

// ---------------------------------------------------------------- lookup maps

const CATEGORIES = meta.categories;
const OWNERS = meta.owners;

const dossierByKey = new Map();
for (const d of curated.satellites) {
  dossierByKey.set(d.norad != null ? String(d.norad) : d.constellation, d);
}

const dimsByKey = new Map(dimensions.satellites.map((d) => [String(d.key), d]));

const F = catalog.fields.reduce((acc, name, i) => ({ ...acc, [name]: i }), {});

function narrative(entry, provider) {
  return entry?.narratives?.find((n) => n.provider === provider)?.url ?? null;
}

/** GCAT rows with their string-table indexes resolved. */
const GCAT_TABLES = {
  purpose: 'purposes', sector: 'sectors', discipline: 'disciplines', owner: 'owners',
  state: 'states', maker: 'makers', bus: 'buses', program: 'programs',
};
const gcatByNorad = new Map(gcat.sats.map((row) => [row[0], Object.fromEntries(
  gcat.fields.map((f, i) => [f, GCAT_TABLES[f] ? gcat[GCAT_TABLES[f]][row[i]] ?? null : row[i]]),
)]));

// ------------------------------------------------------------- satellites.csv

const SAT_COLUMNS = [
  'norad_id', 'cospar_id', 'name', 'category', 'category_label',
  'country_code', 'country', 'operator', 'orbit_class',
  'perigee_km', 'apogee_km', 'inclination_deg', 'eccentricity',
  'mean_motion_rev_per_day', 'period_min', 'tle_epoch_utc',
  'launch_date', 'launch_site', 'object_type', 'ops_status',
  'purpose', 'purpose_detail', 'purpose_users', 'purpose_source', 'purpose_as_of',
  'sector', 'owner', 'owner_state', 'manufacturer', 'bus', 'program',
  'mass_kg', 'mass_is_estimate', 'size_m', 'size_is_estimate',
  'ucs_operator', 'ucs_comments', 'satnogs_description',
  'ceos_instruments', 'ceos_applications',
  'nssdca_url', 'eoportal_url', 'has_dossier', 'dossier_key',
];

const satellites = catalog.sats.map((row) => {
  const norad = row[F.norad];
  const cat = CATEGORIES[row[F.cat]] ?? {};
  const owner = OWNERS[row[F.owner]] ?? {};
  const sm = satmeta.byNorad[norad] ?? null;
  const en = enrichment.byNorad[norad] ?? null;
  const { ecc, mm, periodMin } = elements(row[F.l2]);
  const g = gcatByNorad.get(norad) ?? null;
  const dossierKey = row[F.dossier] ?? null;
  // UCS text is richer, so it wins where it exists; GCAT covers everything newer.
  const fromUcs = Boolean(en?.purpose);

  return {
    norad_id: norad,
    cospar_id: sm?.cospar ?? en?.cospar ?? null,
    name: row[F.name],
    category: cat.id ?? null,
    category_label: cat.label ?? null,
    country_code: owner.id ?? null,
    country: owner.label ?? null,
    operator: row[F.operator] ?? null,
    orbit_class: row[F.orbit] ?? null,
    perigee_km: row[F.perigeeKm],
    apogee_km: row[F.apogeeKm],
    inclination_deg: row[F.incDeg],
    eccentricity: ecc,
    mean_motion_rev_per_day: mm,
    period_min: periodMin,
    tle_epoch_utc: tleEpoch(row[F.l1]),
    launch_date: sm?.launchDate ?? null,
    launch_site: sm?.launchSite ?? null,
    object_type: sm?.objectType ?? null,
    ops_status: sm?.opsStatus ?? null,
    purpose: fromUcs ? en.purpose : g?.purpose ?? null,
    purpose_detail: fromUcs ? en.detailedPurpose ?? null : g?.discipline ?? null,
    purpose_users: fromUcs ? list(en.users) : null,
    purpose_source: fromUcs ? en.source : g?.purpose ? 'GCAT' : null,
    purpose_as_of: fromUcs ? en.asOf : g?.purpose ? gcat.source.asOf : null,
    sector: g?.sector ?? null,
    owner: g?.owner ?? null,
    owner_state: g?.state ?? null,
    manufacturer: g?.maker ?? null,
    bus: g?.bus ?? null,
    program: g?.program ?? null,
    mass_kg: g?.massKg ?? null,
    mass_is_estimate: g?.massKg ? Boolean(g.massEstimated) : null,
    size_m: g?.sizeM ?? null,
    size_is_estimate: g?.sizeM ? Boolean(g.sizeEstimated) : null,
    ucs_operator: en?.operator ?? null,
    ucs_comments: en?.comments ?? null,
    satnogs_description: sm?.satnogs?.description ?? null,
    ceos_instruments: list(sm?.ceos?.instruments),
    ceos_applications: sm?.ceos?.applications ?? null,
    nssdca_url: narrative(en, 'nssdc'),
    eoportal_url: narrative(en, 'eoportal'),
    has_dossier: Boolean(dossierKey),
    dossier_key: dossierKey,
  };
});

const written = [];
written.push({
  ...writeCsv('satellites.csv', SAT_COLUMNS, satellites),
  title: 'Every tracked object, one row each',
  note: 'Catalog, orbit, launch record and purpose text joined into one flat table.',
});
written.push({
  ...writeJson('satellites.json', satellites, { compact: true }),
  rows: satellites.length,
  title: 'satellites.csv as JSON objects',
  note: 'Same columns and values; null instead of an empty cell.',
});

// --------------------------------------------------------------------- TLEs

const tleLines = [];
const tleRows = satellites.map((s, i) => {
  const row = catalog.sats[i];
  tleLines.push(row[F.name], row[F.l1], row[F.l2]);
  return {
    norad_id: s.norad_id,
    name: s.name,
    tle_epoch_utc: s.tle_epoch_utc,
    line1: row[F.l1],
    line2: row[F.l2],
  };
});
fs.writeFileSync(path.join(OUT, 'tle.txt'), `${tleLines.join('\n')}\n`);
written.push({
  file: 'tle.txt',
  rows: tleRows.length,
  title: 'Two-line element sets (3LE)',
  note: 'Name + both element lines per object. Catalog numbers above 99999 use Alpha-5 ids (A0000 = 100000).',
});
written.push({
  ...writeCsv('tle.csv', ['norad_id', 'name', 'tle_epoch_utc', 'line1', 'line2'], tleRows),
  title: 'The same elements as a table',
  note: 'For joining elements to the other tables on norad_id.',
});

// ----------------------------------------------------------------- dossiers

const DOSSIER_COLUMNS = [
  'dossier_key', 'norad_id', 'name', 'short_name', 'constellation',
  'category', 'operator', 'country', 'manufacturer',
  'built_year', 'built_note', 'launch_date', 'launch_vehicle', 'launch_site',
  'operational_date', 'operational_note',
  'cost_build_usd', 'cost_build_display', 'cost_build_confidence', 'cost_build_note',
  'cost_launch_usd', 'cost_launch_display', 'cost_launch_confidence', 'cost_launch_note',
  'maintenance_usd_per_year', 'maintenance_display', 'maintenance_confidence', 'maintenance_note',
  'status', 'design_life', 'mass', 'orbit_class',
  'purpose_summary', 'purpose_users', 'purpose_instruments', 'purpose_measures',
  'results_headline', 'results_still_doing', 'result_bullets', 'objects_matched', 'sources',
];

const matchedCount = new Map();
for (const s of satellites) {
  if (s.dossier_key) matchedCount.set(s.dossier_key, (matchedCount.get(s.dossier_key) ?? 0) + 1);
}

const dossierRows = [];
const resultRows = [];

for (const [key, d] of dossierByKey) {
  dossierRows.push({
    dossier_key: key,
    norad_id: d.norad ?? null,
    name: d.name,
    short_name: d.shortName ?? null,
    constellation: d.constellation ?? null,
    category: d.category ?? null,
    operator: d.operator ?? null,
    country: d.country ?? null,
    manufacturer: d.manufacturer ?? null,
    built_year: d.built?.year ?? null,
    built_note: d.built?.text ?? null,
    launch_date: d.launched?.date ?? null,
    launch_vehicle: d.launched?.vehicle ?? null,
    launch_site: d.launched?.site ?? null,
    operational_date: d.settled?.date ?? null,
    operational_note: d.settled?.text ?? null,
    cost_build_usd: d.costBuild?.usd ?? null,
    cost_build_display: d.costBuild?.display ?? null,
    cost_build_confidence: d.costBuild?.confidence ?? null,
    cost_build_note: d.costBuild?.note ?? null,
    cost_launch_usd: d.costLaunch?.usd ?? null,
    cost_launch_display: d.costLaunch?.display ?? null,
    cost_launch_confidence: d.costLaunch?.confidence ?? null,
    cost_launch_note: d.costLaunch?.note ?? null,
    maintenance_usd_per_year: d.maintenance?.usdPerYear ?? null,
    maintenance_display: d.maintenance?.display ?? null,
    maintenance_confidence: d.maintenance?.confidence ?? null,
    maintenance_note: d.maintenance?.note ?? null,
    status: d.status ?? null,
    design_life: d.designLife ?? null,
    mass: d.mass ?? null,
    orbit_class: d.orbitClass ?? null,
    purpose_summary: d.purpose?.summary ?? null,
    purpose_users: list(d.purpose?.users),
    purpose_instruments: list(d.purpose?.instruments),
    purpose_measures: list(d.purpose?.measures),
    results_headline: d.results?.headline ?? null,
    results_still_doing: d.results?.stillDoing ?? null,
    result_bullets: d.results?.bullets?.length ?? 0,
    objects_matched: matchedCount.get(key) ?? 0,
    sources: list(d.sources),
  });

  for (const b of d.results?.bullets ?? []) {
    resultRows.push({
      dossier_key: key,
      name: d.name,
      year: b.year ?? null,
      confidence: b.confidence ?? null,
      source: b.source ?? null,
      text: b.text ?? null,
    });
  }
}

written.push({
  ...writeCsv('dossiers.csv', DOSSIER_COLUMNS, dossierRows),
  title: 'Hand-researched missions, flattened',
  note: 'Cost, purpose and outcome per mission. Costs are then-year USD with a confidence label.',
});
written.push({
  ...writeJson('dossiers.json', {
    generated: new Date().toISOString(),
    schema: curated._schema,
    dossiers: curated.satellites.map((d) => ({
      dossierKey: d.norad != null ? String(d.norad) : d.constellation,
      objectsMatched: matchedCount.get(d.norad != null ? String(d.norad) : d.constellation) ?? 0,
      ...d,
    })),
  }),
  rows: dossierRows.length,
  title: 'The same dossiers with structure intact',
  note: 'Keeps nested purpose/results/sources and the field definitions.',
});
written.push({
  ...writeCsv('dossier_results.csv', ['dossier_key', 'name', 'year', 'confidence', 'source', 'text'], resultRows),
  title: 'One row per dated outcome',
  note: 'Long format: the result bullets from dossiers.csv, each with its own year and source.',
});

// --------------------------------------------------------------- dimensions

const dimRows = dimensions.satellites.map((d) => ({
  dossier_key: String(d.key),
  name: d.name,
  characteristic_length_m: d.characteristicLengthM ?? null,
  body_length_m: d.bodyM?.length ?? null,
  body_width_m: d.bodyM?.width ?? null,
  body_height_m: d.bodyM?.height ?? null,
  body_diameter_m: d.bodyM?.diameter ?? null,
  deployed_length_m: d.deployedM?.length ?? null,
  deployed_solar_span_m: d.deployedM?.solarSpan ?? null,
  confidence: d.confidence ?? null,
  note: d.note ?? null,
  sources: list(d.sources),
}));
written.push({
  ...writeCsv('dimensions.csv', Object.keys(dimRows[0]), dimRows),
  title: 'Physical size of dossier spacecraft',
  note: 'characteristic_length_m is the largest on-orbit extent, used for true-scale rendering.',
});

// ------------------------------------------------------------------ summaries

const catCounts = meta.counts.cat ?? {};
written.push({
  ...writeCsv('summary_by_category.csv', ['category', 'category_label', 'objects'],
    CATEGORIES.map((c) => ({ category: c.id, category_label: c.label, objects: catCounts[c.id] ?? 0 }))),
  title: 'Objects per category',
  note: 'Category ids join to satellites.csv.',
});

const ownerCounts = meta.counts.owner ?? {};
written.push({
  ...writeCsv('summary_by_country.csv', ['country_code', 'country', 'objects'],
    OWNERS.map((o) => ({ country_code: o.id, country: o.label, objects: ownerCounts[o.id] ?? 0 }))),
  title: 'Objects per owning country',
  note: 'Ownership as classified by Overhead, not the SATCAT owner code.',
});

written.push({
  ...writeCsv('summary_by_operator.csv', ['operator', 'objects'],
    (meta.operators ?? []).map((o) => ({ operator: o.id, objects: o.count ?? 0 }))
      .sort((a, b) => b.objects - a.objects)),
  title: 'Objects per operator',
  note: 'Operator strings join to satellites.csv.',
});

written.push({
  ...writeCsv('summary_by_orbit.csv', ['orbit_class', 'objects'],
    Object.entries(meta.counts.orbit ?? {}).map(([k, v]) => ({ orbit_class: k, objects: v }))
      .sort((a, b) => b.objects - a.objects)),
  title: 'Objects per orbit class',
  note: 'LEO < 2,000 km, MEO, GEO near-geostationary, HEO eccentric.',
});

// -------------------------------------------------------------------- README

const counts = {
  objects: satellites.length,
  withPurpose: satellites.filter((s) => s.purpose).length,
  fromUcs: satellites.filter((s) => s.purpose && s.purpose_source !== 'GCAT').length,
  fromGcat: satellites.filter((s) => s.purpose_source === 'GCAT').length,
  withMass: satellites.filter((s) => s.mass_kg).length,
  alpha5: satellites.filter((s) => s.norad_id > 99999).length,
  withLaunch: satellites.filter((s) => s.launch_date).length,
  dossiers: dossierRows.length,
  matchedToDossier: satellites.filter((s) => s.has_dossier).length,
  resultBullets: resultRows.length,
};

const readme = `# Overhead — data downloads

Generated ${new Date().toISOString().slice(0, 10)} from the catalog behind
<https://goldsteinmarcmd.github.io/overhead/>.

TLE epoch: catalog built ${String(meta.generated).slice(0, 10)}. Positions in the site are
propagated from these elements — elements go stale, so re-download for current orbits.

## Files

| File | Rows | What it is |
|------|------|------------|
${written.map((w) => `| \`${w.file}\` | ${w.rows ?? ''} | ${w.title} |`).join('\n')}

## Start here

\`satellites.csv\` is the one table most questions need: ${counts.objects} tracked objects,
one row each, with orbit, launch record and purpose text already joined.

\`\`\`python
import pandas as pd
sats = pd.read_csv("satellites.csv")
sats.groupby("country")["norad_id"].count().sort_values(ascending=False)
\`\`\`

\`\`\`sql
-- duckdb, no import step
SELECT category_label, count(*) FROM 'satellites.csv' GROUP BY 1 ORDER BY 2 DESC;
\`\`\`

Join keys: \`norad_id\` links \`satellites.csv\`, \`tle.csv\`; \`dossier_key\` links
\`satellites.csv\`, \`dossiers.csv\`, \`dossier_results.csv\`, \`dimensions.csv\`.
A \`dossier_key\` is either a NORAD id as text or a constellation id such as \`starlink\`,
so one dossier can cover thousands of objects — \`objects_matched\` says how many.

## Coverage

- ${counts.objects} objects; ${counts.withLaunch} with a launch date from the CelesTrak SATCAT (GCAT for satellites released from the ISS,
  which SATCAT dates to 1998)
- ${counts.withPurpose} with a purpose: ${counts.fromUcs} from the UCS Satellite Database (as of ${enrichment.sources?.ucs?.asOf ?? '2023-05-01'}),
  ${counts.fromGcat} from GCAT (as of ${gcat.source.asOf}). \`purpose_source\` says which.
- ${counts.withMass} with a mass, from GCAT. Many are estimates — check \`mass_is_estimate\`.
- ${counts.dossiers} hand-researched dossiers covering ${counts.matchedToDossier} objects, with ${counts.resultBullets} dated outcomes
- Dossiers for satellites that have since reentered stay in the dossier files with
  \`objects_matched\` = 0, because nothing in orbit matches them any more.

## Caveats worth reading before you publish anything

- **Positions are visualization-grade.** SGP4 on public elements: kilometres of error, worse
  for high-drag and recently manoeuvred objects. Not for conjunction or ops work.
- **Costs are not comparable line items.** Each figure carries a confidence label
  (\`published\`, \`reported\`, \`estimated\`, \`undisclosed\`) and then-year dollars are not
  inflation-adjusted. Read \`cost_build_note\` before quoting a number.
- **Constellation dossiers cover a whole fleet**, and their cost fields are not on one basis:
  most are a per-satellite unit cost (Starlink ~$800k each), a few are programme totals (QZSS).
  \`cost_build_display\` and \`cost_build_note\` say which. Joining \`dossiers.csv\` onto 17k rows
  and summing blindly produces a number that means nothing.
- **${counts.alpha5} objects have catalog numbers above 99999.** The TLE format only has room for five
  characters, so their element lines use Alpha-5 ids (\`A1778\` = 101778). Older SGP4 libraries may
  reject those. \`norad_id\` is always the plain number, so join on that.
- **Category, country and operator are Overhead's classification**, from name rules first and GCAT
  second — useful for filtering, not an authority. \`owner\` and \`owner_state\` are GCAT's own values.
  \`object_type\` and \`ops_status\` come from SATCAT.
- **UCS purpose text is frozen at 2023-05-01** (UCS paused updates) and is operator-reported.
  Operators that changed since then still show the old text.

## Sources and attribution

| Source | Used for | Terms |
|--------|----------|-------|
| [CelesTrak](https://celestrak.org) | TLEs, SATCAT launch dates and status | CelesTrak's own terms |
| [UCS Satellite Database](https://www.ucs.org/resources/satellite-database) | purpose, users, operator comments | UCS terms; attribution requested |
| [GCAT, J. McDowell](https://planet4589.org/space/gcat/) | purpose since 2023, sector, owner, maker, mass, size | CC BY 4.0 |
| [SatNOGS DB](https://db.satnogs.org) | smallsat descriptions | SatNOGS terms |
| [CEOS / ESA eoPortal](https://database.eohandbook.com) | EO instruments and applications | respective terms |
| [NASA NSSDCA](https://nssdc.gsfc.nasa.gov) | spacecraft archive links | public domain |
| Overhead dossiers | cost, purpose, results, dimensions | CC BY 4.0 |

Upstream data keeps its own terms — check each link before redistributing. The
hand-researched dossier text and the joins in these files are CC BY 4.0: credit
"Overhead (goldsteinmarcmd.github.io/overhead)".

Found an error? <https://github.com/goldsteinmarcmd/overhead/issues>
`;

fs.writeFileSync(path.join(OUT, 'README.md'), readme);

// ------------------------------------------------------------------ manifest

function size(file) {
  try { return fs.statSync(path.join(OUT, file)).size; } catch { return null; }
}

const manifest = {
  generated: new Date().toISOString(),
  catalogGenerated: meta.generated,
  objects: counts.objects,
  dossiers: counts.dossiers,
  ucsAsOf: enrichment.sources?.ucs?.asOf ?? null,
  gcatAsOf: gcat.source.asOf,
  files: written.map((w) => ({
    file: w.file,
    title: w.title,
    note: w.note,
    rows: w.rows ?? null,
    columns: w.columns ?? null,
    bytes: size(w.file),
  })),
};

// ---------------------------------------------------------------------- zip

const ZIP = 'overhead-data.zip';
try {
  fs.rmSync(path.join(OUT, ZIP), { force: true });
  execFileSync('zip', ['-q', '-X', ZIP, ...written.map((w) => w.file), 'README.md'], { cwd: OUT });
  manifest.bundle = { file: ZIP, bytes: size(ZIP) };
} catch (err) {
  console.warn(`zip skipped (${err.message.split('\n')[0]}) — install zip to build ${ZIP}`);
}

writeJson('manifest.json', manifest);

// -------------------------------------------------------------------- report

const kb = (b) => (b == null ? '?' : `${(b / 1024).toFixed(0)} KB`);
for (const f of manifest.files) {
  console.log(`${f.file.padEnd(26)} ${String(f.rows ?? '').padStart(6)} rows  ${kb(f.bytes).padStart(9)}`);
}
if (manifest.bundle) console.log(`${ZIP.padEnd(26)} ${''.padStart(6)}        ${kb(manifest.bundle.bytes).padStart(9)}`);
console.log(`\nwrote ${manifest.files.length} files to downloads/`);
