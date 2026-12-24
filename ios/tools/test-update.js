#!/usr/bin/env node
/**
 * Checks that Update data on the phone ends up where a full build does.
 *
 *   node ios/tools/test-update.js
 *
 * Runs the packed update.js, with none of Node's features, on the files in ../data:
 *   1. on today's catalog, where it must change nothing;
 *   2. on a catalog missing every satellite numbered above 99999, as if the app
 *      had shipped before July 2026, where the new ones must match the full build.
 */

const fs = require('fs');
const path = require('path');
const vm = require('vm');

const DATA = path.join(__dirname, '..', '..', 'data');
const APP = path.join(__dirname, '..', 'Overhead', 'Resources', 'Data');
const raw = (f) => fs.readFileSync(path.join(DATA, f), 'utf8');
const full = JSON.parse(fs.readFileSync(path.join(APP, 'catalog.json'), 'utf8'));
const tables = fs.readFileSync(path.join(APP, 'update-tables.json'), 'utf8');

function update(base) {
  const context = vm.createContext({});
  vm.runInContext(fs.readFileSync(path.join(APP, 'update.js'), 'utf8'), context);
  const wanted = context.OverheadUpdate.begin(JSON.stringify(base), tables, raw('raw-gp-active.csv'));
  const [header, ...extras] = raw('raw-gp-extra.csv').trim().split(/\r?\n/);
  const single = Object.fromEntries(wanted.map((n) => {
    const line = extras.find((l) => l.split(',')[11] === String(n));
    return [n, line ? `${header}\n${line}` : 'No GP data found'];
  }));
  const result = context.OverheadUpdate.finish({
    single, satcat: raw('raw-satcat.csv'), gcatObjects: raw('raw-gcat-satcat100k.tsv'),
    gcatPayloads: raw('raw-gcat-psatcat100k.tsv'), now: new Date().toISOString(),
  });
  return { ...result, catalog: JSON.parse(result.catalog) };
}

/** Rows with every index replaced by what it stands for. */
function rows(c) {
  const s = c.satellites;
  return new Map(s.norad.map((n, i) => [n, Object.fromEntries(Object.keys(s).map((k) => {
    const v = s[k][i];
    if (k === 'category') return [k, c.categories[v].id];
    if (k === 'country') return [k, c.countries[v].id];
    if (k === 'operator') return [k, c.operators[v].name];
    if (k === 'dossier') return [k, c.dossierKeys[v] ?? null];
    if (['purpose', 'sector', 'program', 'maker', 'bus', 'launchDate', 'launchSite', 'status', 'cospar'].includes(k)) return [k, c.strings[v] ?? null];
    return [k, v];
  }))]));
}

/** A TLE keeps fewer digits than the CSV does, and the ship build reads TLEs. */
const SLACK = { epochJD: 2e-8, bstar: 1e-3, eccentricity: 1e-6, meanMotion: 1e-7, raan: 1e-3, argPerigee: 1e-3, meanAnomaly: 1e-3, inclination: 1e-3, perigeeKm: 1, apogeeKm: 1 };

function compare(title, got) {
  const a = rows(full), b = rows(got);
  const differences = {};
  const examples = {};
  let missing = 0;
  for (const [norad, x] of a) {
    const y = b.get(norad);
    if (!y) { missing++; continue; }
    for (const k of Object.keys(x)) {
      if (x[k] === y[k] || (SLACK[k] && Math.abs(x[k] - y[k]) <= SLACK[k])) continue;
      differences[k] = (differences[k] || 0) + 1;
      (examples[k] ||= []).push(`${x.name}: ${x[k]} / ${y[k]}`);
    }
  }
  const extra = [...b.keys()].filter((n) => !a.has(n)).length;
  console.log(`${title}: ${b.size} satellites, ${missing} missing, ${extra} extra, differences ${JSON.stringify(differences)}`);
  if (process.argv.includes('--verbose')) for (const [k, list] of Object.entries(examples)) console.log(`  ${k}\n    ${list.slice(0, 6).join('\n    ')}`);
  return { missing, extra, differences };
}

const same = update(full);
const first = compare('Same day ', same.catalog);

const keep = full.satellites.norad.map((n) => n < 100000);
const older = JSON.parse(JSON.stringify(full));
for (const k of Object.keys(older.satellites)) older.satellites[k] = older.satellites[k].filter((_, i) => keep[i]);
older.count = older.satellites.norad.length;
const caught = update(older);
const second = compare('Catch up ', caught.catalog);

const newOnes = full.count - older.count;
const problems = [];
if (first.missing || first.extra || same.added || same.removed) problems.push('the same-day update changed which satellites there are');
if (Object.values(first.differences).some((n) => n > full.count * 0.001)) problems.push('the same-day update changed details');
if (second.missing || second.extra || caught.added !== newOnes) problems.push(`expected ${newOnes} new satellites, got ${caught.added}`);
if (Object.values(second.differences).some((n) => n > newOnes * 0.03)) problems.push('new satellites differ from the full build');
if (same.catalog.orbitsAsOf < full.orbitsAsOf.slice(0, 10)) problems.push(`orbits dated ${same.catalog.orbitsAsOf}`);
if (problems.length) { console.error(`FAILED: ${problems.join('; ')}`); process.exit(1); }
console.log(`OK: ${newOnes.toLocaleString()} new satellites added as the full build has them`);
