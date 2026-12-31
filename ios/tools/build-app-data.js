#!/usr/bin/env node
/**
 * Freezes the website's data into the files that ship inside the iOS app.
 *
 *   node ios/tools/build-app-data.js [--force]
 *
 * Normally run by update-data.sh. Stops without writing if the new catalog is
 * more than 10% smaller, or older, than the one it replaces: that means a
 * download failed part way. --force skips that check.
 *
 * Reads   data/catalog.json, meta.json, gcat.json, satmeta.json, curated.json,
 *         dimensions.json, and the NASA NSSDCA notes in enrichment.json
 *         raw-gp-active.csv, raw-gcat-orgs.tsv
 * Writes  ios/Overhead/Resources/Data/{catalog,dossiers,places,update-tables}.json
 *         ios/Overhead/Resources/Data/update.js         (what Update data runs)
 *         ios/OverheadTests/Fixtures/sgp4-vectors.json  (expected positions)
 *
 * The app is sold, so this copies only sources whose terms allow that. Do not
 * add these without written permission:
 *   - ESA eoPortal text  its terms say non-commercial use only
 *   - SatNOGS DB text    CC BY-SA: share-alike
 *   - UCS database text  no licence stated; GCAT covers the same satellites
 */

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const ROOT = path.join(__dirname, '..', '..');
const OUT = path.join(__dirname, '..', 'Overhead', 'Resources', 'Data');
const FIXTURES = path.join(__dirname, '..', 'OverheadTests', 'Fixtures');
const satellite = require(path.join(ROOT, 'vendor', 'satellite.min.js'));
const { parseGpCsv } = require(path.join(ROOT, 'scripts', 'lib', 'omm'));
const { parseTsv, orgLabel } = require(path.join(ROOT, 'scripts', 'lib', 'gcat'));
const { COLUMNS, LAUNCH_SITES, ORBITS, purposeText, sizeOf, stringTable, tally } = require('./lib/app-catalog');

const read = (f) => JSON.parse(fs.readFileSync(path.join(ROOT, 'data', f), 'utf8'));
const catalog = read('catalog.json');
const meta = read('meta.json');
const gcat = read('gcat.json');
const satmeta = read('satmeta.json').byNorad;
const curated = read('curated.json');
const dimensions = read('dimensions.json');
const enrichment = read('enrichment.json').byNorad;

/** Plainer names than the website's, for people who don't know LEO from GEO. */
const CATEGORY_LABELS = {
  'comms-leo': 'Communications, low orbit',
  'comms-geo': 'Communications, high orbit',
  military: 'Military and intelligence',
  tech: 'Technology and small satellites',
};
// ------------------------------------------------------------------ helpers

/** Upstream excerpts are cut mid-word: end on a sentence, or show the cut. */
function tidyExcerpt(text) {
  const s = String(text || '').replace(/\s+/g, ' ').trim();
  if (!s || /[.!?]$/.test(s)) return s;
  const end = Math.max(s.lastIndexOf('. '), s.lastIndexOf('? '));
  if (end > 80) return s.slice(0, end + 1);
  return `${s.slice(0, s.lastIndexOf(' ')).replace(/[,;:]$/, '')}…`;
}

function writeJson(dir, file, value) {
  fs.mkdirSync(dir, { recursive: true });
  const body = JSON.stringify(value);
  fs.writeFileSync(path.join(dir, file), body);
  console.log(`${file.padEnd(20)} ${(body.length / 1e6).toFixed(2)} MB`);
}

// ------------------------------------------------------------------ dossiers

const dossierKey = (d) => (d.norad != null ? String(d.norad) : d.constellation);
const dossierIndex = new Map(curated.satellites.map((d, i) => [dossierKey(d), i]));

/** 1998-11-20 → Nov 20, 1998. Anything less exact is left as written. */
const day = (iso) => (/^\d{4}-\d{2}-\d{2}$/.test(iso || '')
  ? new Date(`${iso}T00:00:00Z`).toLocaleDateString('en-US', { dateStyle: 'medium', timeZone: 'UTC' })
  : iso);

const cost = (c) => (c?.display ? { display: c.display, confidence: c.confidence || null, note: c.note || null } : null);

const dossiers = curated.satellites.map((d) => ({
  key: dossierKey(d),
  isFleet: d.norad == null,
  name: d.name,
  shortName: d.shortName || d.name,
  category: d.category,
  operator: d.operator,
  country: d.country,
  flag: d.flag || '',
  manufacturer: d.manufacturer || null,
  built: d.built?.text || null,
  launched: [day(d.launched?.date), d.launched?.vehicle, d.launched?.site].filter(Boolean).join(', ') || null,
  settled: d.settled?.text || d.settled?.date || null,
  costBuild: cost(d.costBuild),
  costLaunch: cost(d.costLaunch),
  upkeep: cost(d.maintenance),
  status: d.status || null,
  designLife: d.designLife || null,
  mass: d.mass || null,
  orbit: d.orbitClass || null,
  sources: d.sources || [],
  purpose: d.purpose?.summary || null,
  users: d.purpose?.users || [],
  instruments: d.purpose?.instruments || [],
  measures: d.purpose?.measures || [],
  headline: /^results dossier not yet researched/i.test(d.results?.headline || '') ? null : d.results?.headline || null,
  results: (d.results?.bullets || []).filter((b) => b?.text).map((b) => ({
    text: b.text, year: b.year ?? null, confidence: b.confidence || null, source: b.source || null,
  })),
  stillDoing: d.results?.stillDoing || null,
}));

// ------------------------------------------------------------------- catalog

const F = Object.fromEntries(catalog.fields.map((f, i) => [f, i]));
const G = Object.fromEntries(gcat.fields.map((f, i) => [f, i]));
const gcatRows = new Map(gcat.sats.map((row) => [row[G.norad], row]));
const sizeByKey = Object.fromEntries(dimensions.satellites.map((d) => [d.key, d.characteristicLengthM]));
const operatorIndex = new Map(meta.operators.map((o, i) => [o.id, i]));

const sats = Object.fromEntries(COLUMNS.map((c) => [c, []]));
const { strings, add: str } = stringTable();
const instruments = {};
const notes = {};
const skipped = [];

for (const row of catalog.sats) {
  const norad = row[F.norad];
  const l2 = row[F.l2];
  // satellite.js parses the epoch, so the app and the test vectors agree on it.
  const rec = satellite.twoline2satrec(row[F.l1], l2);
  const meanMotion = parseFloat(l2.slice(52, 63));
  if (rec.error || !Number.isFinite(rec.jdsatepoch) || !(meanMotion > 0)) { skipped.push(row[F.name]); continue; }

  const g = gcatRows.get(norad);
  const table = (name, field) => (g && g[G[field]] != null ? gcat[name][g[G[field]]] : null);
  const m = satmeta[String(norad)] || {};
  const key = row[F.dossier];
  const category = meta.categories[row[F.cat]].id;

  const known = sizeOf(key, norad, sizeByKey, g?.[G.sizeM]);

  const add = {
    norad,
    name: row[F.name].replace(/\s+/g, ' ').trim(),
    category: row[F.cat],
    country: row[F.owner],
    operator: operatorIndex.get(row[F.operator]),
    orbit: ORBITS.indexOf(row[F.orbit]),
    perigeeKm: row[F.perigeeKm],
    apogeeKm: row[F.apogeeKm],
    dossier: key == null ? -1 : dossierIndex.get(String(key)),
    epochJD: rec.jdsatepoch,
    bstar: rec.bstar,
    inclination: parseFloat(l2.slice(8, 16)),
    raan: parseFloat(l2.slice(17, 25)),
    eccentricity: parseFloat(`0.${l2.slice(26, 33).trim()}`),
    argPerigee: parseFloat(l2.slice(34, 42)),
    meanAnomaly: parseFloat(l2.slice(43, 51)),
    meanMotion,
    sizeM: known ?? dimensions.categoryDefaultsM[category] ?? 2,
    sizeKnown: known == null ? 0 : 1,
    massKg: g?.[G.massKg] || 0,
    massEstimated: g?.[G.massEstimated] ? 1 : 0,
    purpose: str(purposeText(table('purposes', 'purpose'), table('disciplines', 'discipline'), g?.[G.comment])),
    sector: str(table('sectors', 'sector')),
    program: str(table('programs', 'program')),
    maker: str(table('makers', 'maker')),
    bus: str(table('buses', 'bus')),
    launchDate: str(m.launchDate),
    launchSite: str(LAUNCH_SITES[m.launchSite] || m.launchSite),
    status: str(m.opsStatus),
    cospar: str(m.cospar),
  };
  for (const c of COLUMNS) {
    if (add[c] === undefined || Number.isNaN(add[c])) throw new Error(`${row[F.name]} (${norad}): no value for ${c}`);
    sats[c].push(add[c]);
  }

  if (m.ceos?.instruments?.length || m.ceos?.applications) {
    instruments[norad] = {
      list: m.ceos.instruments || [],
      measures: tidyExcerpt(m.ceos.applications) || null,
      url: m.ceos.url || null,
    };
  }
  const nasa = (enrichment[String(norad)]?.narratives || []).find((x) => x.provider === 'nssdc' && x.excerpt);
  if (nasa) notes[norad] = { text: tidyExcerpt(nasa.excerpt), url: nasa.url };
}

const count = sats.norad.length;
const categoryCounts = tally(sats.category, meta.categories.length);
const countryCounts = tally(sats.country, meta.countries.length);
const operatorCounts = tally(sats.operator, meta.operators.length);

const previousFile = path.join(OUT, 'catalog.json');
if (fs.existsSync(previousFile) && !process.argv.includes('--force')) {
  const previous = JSON.parse(fs.readFileSync(previousFile, 'utf8'));
  if (count < previous.count * 0.9) {
    throw new Error(`Only ${count} satellites, down from ${previous.count}. A download probably failed, so run it again. If the drop is real: node tools/build-app-data.js --force`);
  }
  if (Date.parse(meta.newestElements) < Date.parse(previous.orbitsAsOf)) {
    throw new Error(`These orbits (${meta.newestElements}) are older than the ones already in the app (${previous.orbitsAsOf}). To go back anyway: node tools/build-app-data.js --force`);
  }
}

writeJson(OUT, 'catalog.json', {
  schema: 1,
  orbitsAsOf: meta.newestElements,
  dossiersReviewed: curated._schema.statusReviewed,
  gcatAsOf: gcat.source.asOf,
  // Update data copies this into what it saves. The app compares the two to tell whether
  // an older version of it chose the sizes in there.
  sizesFrom: crypto.createHash('sha256').update(JSON.stringify([sats.norad, sats.sizeM, sats.sizeKnown])).digest('hex').slice(0, 12),
  dossierKeys: dossiers.map((d) => d.key),
  count,
  categories: meta.categories.map((c, i) => ({ id: c.id, label: CATEGORY_LABELS[c.id] || c.label, color: c.color, count: categoryCounts[i] })),
  countries: meta.countries.map((c, i) => ({ id: c.id, label: c.label, flag: c.flag, count: countryCounts[i] })),
  operators: meta.operators.map((o, i) => ({ name: o.label, count: operatorCounts[i] })),
  strings,
  satellites: sats,
  instruments,
  notes,
});
writeJson(OUT, 'dossiers.json', dossiers);

// ------------------------------------------------- the phone's update script

// Update data in the app runs this script: the same rules as the website, packed
// into one file with a small stand-in for require().
const MODULES = {
  './omm': path.join(ROOT, 'scripts', 'lib', 'omm.js'),
  './classify': path.join(ROOT, 'scripts', 'lib', 'classify.js'),
  './gcat': path.join(ROOT, 'scripts', 'lib', 'gcat.js'),
  './satcat': path.join(ROOT, 'scripts', 'lib', 'satcat.js'),
  './app-catalog': path.join(__dirname, 'lib', 'app-catalog.js'),
  './update-on-phone': path.join(__dirname, 'lib', 'update-on-phone.js'),
};
const packed = Object.entries(MODULES).map(([name, file]) => (
  `modules[${JSON.stringify(name)}] = function (module, require) {\n${fs.readFileSync(file, 'utf8')}\n};\n`)).join('\n');
fs.writeFileSync(path.join(OUT, 'update.js'), `// Generated by ios/tools/build-app-data.js. Edit the files it is packed from instead.
'use strict';
var OverheadUpdate = (function () {
const modules = {}, loaded = {};
function require(name) {
  if (!loaded[name]) { loaded[name] = { exports: {} }; modules[name](loaded[name], require); }
  return loaded[name].exports;
}
${packed}
return require('./update-on-phone');
})();
`);

// What the script needs to know that is not in the catalog.
const active = new Map(parseGpCsv(fs.readFileSync(path.join(ROOT, 'data', 'raw-gp-active.csv'), 'utf8'))
  .map((r) => [Number(r.NORAD_CAT_ID), r.OBJECT_NAME.replace(/\s+/g, ' ').trim()]));
const orgRows = parseTsv(fs.readFileSync(path.join(ROOT, 'data', 'raw-gcat-orgs.tsv'), 'utf8'), ['Code', 'Name', 'EName'], 'GCAT orgs').rows;
writeJson(OUT, 'update-tables.json', {
  // Tracked, but missing from CelesTrak's active list, so they are asked for one by one.
  unlisted: sats.norad.filter((n) => !active.has(n)),
  // The active list's name, where the catalog took a nicer one from a smaller list.
  listedNames: Object.fromEntries(sats.norad
    .map((n, i) => [n, active.get(n), sats.name[i]])
    .filter(([, listed, name]) => listed && listed !== name)),
  dossiers: curated.satellites.map((d) => ({
    key: dossierKey(d), norad: d.norad ?? null, matchPrefix: d.matchPrefix, matchGroup: d.matchGroup,
    category: d.category, operator: d.operator,
  })),
  sizes: sizeByKey,
  categorySizes: dimensions.categoryDefaultsM,
  orgs: Object.fromEntries(orgRows.map((o) => [o.Code, orgLabel(o)]).filter(([, label]) => label)),
});

// -------------------------------------------------------------------- places

// Offline city search. The tz database (public domain) covers the world thinly,
// so the biggest cities it leaves out are added by hand in places-extra.json.
const SKIP_ZONES = /Simferopol|Tell_City|Vincennes|Winamac|Marengo|Petersburg|Vevay|Knox|Monticello|North_Dakota|Lower_Princes|Kralendijk|Marigot|Busingen|Eucla|Ojinaga|Bahia_Banderas/;
const RENAME = { Kolkata: 'Kolkata', DumontDUrville: "Dumont d'Urville", 'Port-au-Prince': 'Port-au-Prince', Oral: 'Oral', St_Johns: "St. John's", Reunion: 'Réunion', Sao_Paulo: 'São Paulo', Bogota: 'Bogotá', Asuncion: 'Asunción', Noumea: 'Nouméa', Kyiv: 'Kyiv' };
const zoneFile = '/usr/share/zoneinfo/zone.tab';
const existing = path.join(OUT, 'places.json');
if (fs.existsSync(zoneFile)) {
  const deg = (s, d) => {
    const [, sign, body] = s.match(/^([+-])(\d+)$/);
    const seconds = body.length > d + 2 ? +body.slice(d + 2) : 0;
    return (sign === '-' ? -1 : 1) * +(+body.slice(0, d) + +body.slice(d, d + 2) / 60 + seconds / 3600).toFixed(3);
  };
  const places = JSON.parse(fs.readFileSync(path.join(__dirname, 'places-extra.json'), 'utf8'));
  const seen = new Set(places.map((p) => `${p[0]}|${p[1]}`));
  for (const line of fs.readFileSync(zoneFile, 'utf8').split('\n')) {
    if (!line || line.startsWith('#') || SKIP_ZONES.test(line)) continue;
    const [code, coords, zone] = line.split('\t');
    const [, lat, lon] = coords.match(/^([+-]\d+)([+-]\d+)$/);
    const leaf = zone.split('/').pop();
    const name = RENAME[leaf] || leaf.replace(/_/g, ' ').replace(/^St /, 'St. ');
    if (seen.has(`${name}|${code}`)) continue;
    places.push([name, code, deg(lat, 2), deg(lon, 3)]);
  }
  places.sort((a, b) => a[0].localeCompare(b[0]));
  writeJson(OUT, 'places.json', places);
} else if (!fs.existsSync(existing)) {
  throw new Error(`${zoneFile} is missing, and there is no places.json from an earlier run.`);
}

// -------------------------------------------------------------- test vectors

// Every 29th satellite plus each orbit type's awkward cases, at five offsets.
const offsetsMin = [0, 47.5, 1440, 20160, 129600];
const picks = [];
for (let i = 0; i < count; i++) {
  const rare = sats.orbit[i] === 3 || sats.orbit[i] === 1;
  if (i % 29 === 0 || rare || (sats.orbit[i] === 2 && i % 5 === 0)) picks.push(i);
}
const byNorad = new Map(catalog.sats.map((r) => [r[F.norad], r]));
writeJson(FIXTURES, 'sgp4-vectors.json', {
  offsetsMin,
  cases: picks.map((i) => {
    const row = byNorad.get(sats.norad[i]);
    const rec = satellite.twoline2satrec(row[F.l1], row[F.l2]);
    return {
      i,
      // null where the model itself reports the satellite as decayed.
      pv: offsetsMin.map((t) => {
        const r = satellite.sgp4(rec, t);
        return r?.position ? [r.position.x, r.position.y, r.position.z, r.velocity.x, r.velocity.y, r.velocity.z] : null;
      }),
    };
  }),
});

const withPurpose = sats.purpose.filter((p, i) => p >= 0 || sats.dossier[i] >= 0).length;
console.log(`satellites           ${count.toLocaleString()} (${skipped.length} skipped${skipped.length ? `: ${skipped.join(', ')}` : ''})`);
console.log(`with a purpose       ${withPurpose.toLocaleString()}`);
console.log(`orbits as of         ${meta.newestElements}`);
