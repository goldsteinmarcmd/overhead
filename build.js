#!/usr/bin/env node
/**
 * Builds the runtime catalog from raw CelesTrak element-set downloads.
 *
 *   node build.js
 *
 * Reads   data/raw-gp-*.csv, data/curated.json
 *         data/gcat.json        (optional; classifies what the name rules miss)
 *         data/enrichment.json  (optional; UCS purpose + narrative links)
 * Writes  data/catalog.json     (every tracked object + classification)
 *         data/meta.json        (counts, generation time, legend)
 *         data/by-country.json  (country id → satellite list)
 *         data/by-operator.json (operator name → satellite list)
 *
 * Re-run `fetch.sh` first to refresh the elements, and `node scripts/build-gcat.js`
 * so new objects are classified.
 * Purpose enrichment: `node scripts/build-enrichment.js` (or `./fetch.sh --enrichment`).
 */

const fs = require('fs');
const path = require('path');
const { ommToTle, parseGpCsv } = require('./scripts/lib/omm');
const { CATEGORIES, OWNERS, classify, orbitOf, dossierMatcher } = require('./scripts/lib/classify');

const DATA = path.join(__dirname, 'data');

// ------------------------------------------------------------------ parsing

const sats = new Map();

// Group files first so each object keeps its most specific group label,
// then the extras, then the full active catalog to sweep up everything else.
const LAST = ['raw-gp-extra.csv', 'raw-gp-active.csv'];
const files = fs.readdirSync(DATA)
  .filter((f) => /^raw-gp-.*\.csv$/.test(f))
  .sort((a, b) => LAST.indexOf(a) - LAST.indexOf(b) || a.localeCompare(b));
if (!files.includes('raw-gp-active.csv')) throw new Error('data/raw-gp-active.csv is missing. Run ./fetch.sh first.');

for (const f of files) {
  const group = f.slice('raw-gp-'.length, -'.csv'.length);
  for (const r of parseGpCsv(fs.readFileSync(path.join(DATA, f), 'utf8'), f)) {
    const norad = Number(r.NORAD_CAT_ID);
    const seen = sats.get(norad);
    // Group files can be a few hours older than the active list: keep the newest elements.
    if (seen) {
      if (r.EPOCH > seen.epoch) Object.assign(seen, ommToTle(r), { epoch: r.EPOCH });
      continue;
    }
    sats.set(norad, { norad, name: r.OBJECT_NAME, group, epoch: r.EPOCH, ...ommToTle(r) });
  }
}

// ------------------------------------------------------------------- output

const curated = JSON.parse(fs.readFileSync(path.join(DATA, 'curated.json'), 'utf8'));

let enrichment = null;
const enrichmentPath = path.join(DATA, 'enrichment.json');
if (fs.existsSync(enrichmentPath)) {
  enrichment = JSON.parse(fs.readFileSync(enrichmentPath, 'utf8'));
}

// GCAT rows with the string-table indexes resolved.
const gcatByNorad = new Map();
let gcatSource = null;
const gcatPath = path.join(DATA, 'gcat.json');
if (fs.existsSync(gcatPath)) {
  const gcat = JSON.parse(fs.readFileSync(gcatPath, 'utf8'));
  const G = Object.fromEntries(gcat.fields.map((f, i) => [f, i]));
  gcatSource = gcat.source;
  for (const row of gcat.sats) {
    gcatByNorad.set(row[G.norad], {
      category: row[G.category],
      class: row[G.class],
      owner: gcat.owners[row[G.owner]] ?? null,
      state: gcat.states[row[G.state]] ?? null,
    });
  }
}

const dossierFor = dossierMatcher(curated.satellites);

const catIdx = Object.fromEntries(CATEGORIES.map((c, i) => [c.id, i]));
const ownIdx = Object.fromEntries(OWNERS.map((o, i) => [o.id, i]));

const out = [];
const counts = { cat: {}, owner: {}, orbit: {}, operator: {} };
let skipped = 0;
let enrichmentHits = 0;
let enrichmentBareHits = 0;
let newestEpoch = '';
const classifiedBy = {};

for (const s of sats.values()) {
  const orb = orbitOf(parseFloat(s.l2.slice(52, 63)), parseFloat(`0.${s.l2.slice(26, 33).trim()}`), parseFloat(s.l2.slice(8, 16)));
  if (!orb) { skipped++; continue; }

  const c = classify(s.name, s.group, gcatByNorad.get(s.norad), orb.cls);
  const dossier = dossierFor(s.norad, s.name, s.group);

  // A dossier is authoritative — it was researched by hand.
  const cat = dossier ? dossier.category : c.cat;
  const operator = dossier ? dossier.operator : c.operator;

  const by = dossier ? 'dossier' : c.by;
  classifiedBy[by] = (classifiedBy[by] || 0) + 1;
  if (s.epoch > newestEpoch && Date.parse(`${s.epoch}Z`) <= Date.now()) newestEpoch = s.epoch;

  const enriched = enrichment?.byNorad?.[String(s.norad)];
  if (enriched) {
    enrichmentHits++;
    if (!dossier) enrichmentBareHits++;
  }

  counts.cat[cat] = (counts.cat[cat] || 0) + 1;
  counts.owner[c.owner] = (counts.owner[c.owner] || 0) + 1;
  counts.orbit[orb.cls] = (counts.orbit[orb.cls] || 0) + 1;
  counts.operator[operator] = (counts.operator[operator] || 0) + 1;

  out.push([
    s.norad,
    s.name,
    s.l1,
    s.l2,
    catIdx[cat] ?? catIdx.tech,
    ownIdx[c.owner] ?? ownIdx.other,
    orb.cls,
    Math.round(orb.perigee),
    Math.round(orb.apogee),
    +orb.inc.toFixed(2),
    dossier ? (dossier.norad != null ? String(dossier.norad) : dossier.constellation) : null,
    operator,
  ]);
}

out.sort((a, b) => a[0] - b[0]);

fs.writeFileSync(path.join(DATA, 'catalog.json'), JSON.stringify({
  fields: ['norad', 'name', 'l1', 'l2', 'cat', 'owner', 'orbit', 'perigeeKm', 'apogeeKm', 'incDeg', 'dossier', 'operator'],
  sats: out,
}));

const topOperators = Object.entries(counts.operator)
  .sort((a, b) => b[1] - a[1]);

const operators = topOperators.map(([id, count]) => ({ id, label: id, count }));

fs.writeFileSync(path.join(DATA, 'meta.json'), JSON.stringify({
  generated: new Date().toISOString(),
  newestElements: `${newestEpoch.slice(0, 19)}Z`,
  source: 'CelesTrak GP element sets (celestrak.org), general perturbations catalog',
  total: out.length,
  categories: CATEGORIES,
  // `owners` = country / flag of registration (legacy field name in catalog rows).
  countries: OWNERS,
  owners: OWNERS,
  operators,
  counts,
  topOperators: topOperators.slice(0, 25),
  enrichment: enrichment ? {
    generated: enrichment.generated,
    ucsAsOf: enrichment.sources?.ucs?.asOf || null,
    matched: enrichmentHits,
    bareMatched: enrichmentBareHits,
    sources: Object.keys(enrichment.sources || {}),
  } : null,
  gcat: gcatSource ? { ...gcatSource, matched: out.filter((row) => gcatByNorad.has(row[0])).length } : null,
}, null, 2));

const satEntry = (row) => ({
  norad: row[0],
  name: row[1],
  cat: CATEGORIES[row[4]]?.id || 'tech',
  orbit: row[6],
  operator: row[11],
  country: OWNERS[row[5]]?.id || 'other',
  dossier: row[10],
});

// Country → satellites
const byCountry = Object.fromEntries(OWNERS.map((o) => [o.id, {
  id: o.id,
  label: o.label,
  flag: o.flag,
  count: counts.owner[o.id] || 0,
  sats: [],
}]));

// Operator (SpaceX, Planet Labs, …) → satellites
const byOperator = Object.fromEntries(operators.map((o) => [o.id, {
  id: o.id,
  label: o.label,
  count: o.count,
  sats: [],
}]));

for (const row of out) {
  const entry = satEntry(row);
  const countryId = entry.country;
  (byCountry[countryId] || byCountry.other).sats.push(entry);
  if (!byOperator[entry.operator]) {
    byOperator[entry.operator] = {
      id: entry.operator,
      label: entry.operator,
      count: counts.operator[entry.operator] || 0,
      sats: [],
    };
  }
  byOperator[entry.operator].sats.push(entry);
}

for (const bucket of Object.values(byCountry)) {
  bucket.sats.sort((a, b) => a.name.localeCompare(b.name));
}
for (const bucket of Object.values(byOperator)) {
  bucket.sats.sort((a, b) => a.name.localeCompare(b.name));
}

fs.writeFileSync(path.join(DATA, 'by-country.json'), JSON.stringify({
  generated: new Date().toISOString(),
  fields: ['norad', 'name', 'cat', 'orbit', 'operator', 'country', 'dossier'],
  countries: byCountry,
}));

fs.writeFileSync(path.join(DATA, 'by-operator.json'), JSON.stringify({
  generated: new Date().toISOString(),
  fields: ['norad', 'name', 'cat', 'orbit', 'operator', 'country', 'dossier'],
  operators: byOperator,
}));

// Remove legacy filename if present
const legacy = path.join(DATA, 'by-owner.json');
if (fs.existsSync(legacy)) fs.unlinkSync(legacy);

console.log(`catalog.json      ${out.length} objects (${skipped} skipped, no usable elements)`);
console.log(`by-country.json   ${OWNERS.length} countries`);
console.log(`by-operator.json  ${Object.keys(byOperator).length} operators`);
console.log(`orbit classes ${Object.entries(counts.orbit).map(([k, v]) => `${k}:${v}`).join('  ')}`);
console.log(`countries     ${Object.entries(counts.owner).sort((a,b)=>b[1]-a[1]).map(([k, v]) => `${k}:${v}`).join('  ')}`);
console.log(`categories    ${Object.entries(counts.cat).sort((a,b)=>b[1]-a[1]).map(([k, v]) => `${k}:${v}`).join('  ')}`);
console.log(`classified by ${Object.entries(classifiedBy).map(([k, v]) => `${k}:${v}`).join('  ')}`);
if (!gcatSource) console.log('gcat          none — run: node scripts/build-gcat.js');
for (const d of curated.satellites) {
  const key = d.norad != null ? String(d.norad) : d.constellation;
  if (!out.some((row) => row[10] === key)) console.log(`no elements   dossier "${d.name}" matches nothing in orbit`);
}
console.log(`dossiers      ${out.filter((r) => r[10]).length} objects matched to ${curated.satellites.length} researched entries`);
if (enrichment) {
  console.log(`enrichment    ${enrichmentHits} UCS/narrative joins (${enrichmentBareHits} without hand dossier)`);
} else {
  console.log('enrichment    none — run: node scripts/build-enrichment.js');
}
console.log('\ntop operators by object count:');
for (const [op, n] of topOperators.slice(0, 12)) console.log(`  ${String(n).padStart(6)}  ${op}`);
