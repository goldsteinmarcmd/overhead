#!/usr/bin/env node
/**
 * Per-satellite purpose, sector, owner, maker, mass and size from GCAT —
 * Jonathan McDowell's General Catalog of Artificial Space Objects.
 *
 *   node scripts/build-gcat.js [--skip-fetch]
 *
 * This is what covers launches after 2023-05-01, where the UCS database stops.
 * GCAT is updated most days and licensed CC-BY 4.0: keep the attribution.
 *
 * Reads   data/raw-gp-*.csv (which objects we track)
 * Writes  data/gcat.json, data/raw-gcat-*.tsv (gitignored download cache)
 *
 * Run before build.js, which uses it to classify anything its name rules miss.
 * Column meanings: https://planet4589.org/space/gcat/web/cat/pcols.html
 */

const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');
const { parseGpCsv } = require('./lib/omm');
const { PAYLOAD_COLUMNS, OBJECT_COLUMNS, parseTsv, noradOf, orgLabel, orgNamer, describe } = require('./lib/gcat');

const DATA = path.join(__dirname, '..', 'data');
const BASE = 'https://planet4589.org/space/gcat/tsv';
const UA = process.env.OVERHEAD_UA
  || 'OverheadSatCatalog/1.0 (+https://github.com/goldsteinmarcmd/overhead; research use)';
const SKIP_FETCH = process.argv.includes('--skip-fetch');

// The *100k files hold catalog numbers above 99999.
const FILES = {
  psatcat: 'cat/psatcat.tsv',
  psatcat100k: 'cat/psatcat100k.tsv',
  satcat: 'cat/satcat.tsv',
  satcat100k: 'cat/satcat100k.tsv',
  orgs: 'tables/orgs.tsv',
};

function fetchAll() {
  for (const [key, rel] of Object.entries(FILES)) {
    const out = path.join(DATA, `raw-gcat-${key}.tsv`);
    if (SKIP_FETCH && fs.existsSync(out)) continue;
    console.log(`Fetching GCAT ${rel}…`);
    const tmp = `${out}.part`;
    const res = spawnSync('curl', ['-fsSL', '--retry', '3', '--retry-delay', '2', '--max-time', '300',
      '-A', UA, `${BASE}/${rel}`, '-o', tmp], { encoding: 'utf8' });
    if (res.status !== 0) throw new Error(`GCAT download failed (${rel}): ${res.stderr || res.status}`);
    fs.renameSync(tmp, out);
  }
}

function readTsv(key, wanted) {
  return parseTsv(fs.readFileSync(path.join(DATA, `raw-gcat-${key}.tsv`), 'utf8'), wanted, `GCAT ${key}`);
}

function main() {
  fetchAll();

  const tracked = new Set();
  for (const f of fs.readdirSync(DATA).filter((x) => /^raw-gp-.*\.csv$/.test(x))) {
    for (const r of parseGpCsv(fs.readFileSync(path.join(DATA, f), 'utf8'), f)) tracked.add(Number(r.NORAD_CAT_ID));
  }
  if (!tracked.size) throw new Error('No data/raw-gp-*.csv files. Run ./fetch.sh first.');

  const orgList = orgNamer(new Map(readTsv('orgs', ['Code', 'Name', 'EName']).rows.map((o) => [o.Code, orgLabel(o)])));

  // Repeated strings live once in a table and rows hold the index.
  const table = () => {
    const values = [];
    const index = new Map();
    return {
      values,
      add(v) {
        if (v == null) return null;
        if (!index.has(v)) { index.set(v, values.length); values.push(v); }
        return index.get(v);
      },
    };
  };
  const t = {
    purposes: table(), sectors: table(), disciplines: table(), owners: table(),
    states: table(), makers: table(), buses: table(), programs: table(),
  };

  const payload = new Map();
  let updated = null;
  for (const key of ['psatcat', 'psatcat100k']) {
    const f = readTsv(key, PAYLOAD_COLUMNS);
    updated = f.updated || updated;
    for (const r of f.rows) if (tracked.has(noradOf(r))) payload.set(noradOf(r), r);
  }

  const sats = [];
  const launchDates = {};
  let withPurpose = 0;
  let withMass = 0;
  for (const key of ['satcat', 'satcat100k']) {
    const f = readTsv(key, OBJECT_COLUMNS);
    for (const r of f.rows) {
      const norad = noradOf(r);
      if (!tracked.has(norad)) continue;
      const s = describe(r, payload.get(norad), orgList);
      if (s.launchDate) launchDates[norad] = s.launchDate;
      if (s.purpose) withPurpose++;
      if (s.massKg) withMass++;
      sats.push([
        norad,
        s.category,
        s.class,
        t.purposes.add(s.purpose),
        t.sectors.add(s.sector),
        t.disciplines.add(s.discipline),
        t.owners.add(s.owner),
        t.states.add(s.state),
        t.makers.add(s.maker),
        t.buses.add(s.bus),
        t.programs.add(s.program),
        s.massKg,
        s.massEstimated,
        s.sizeM,
        s.sizeEstimated,
        s.comment,
      ]);
    }
  }
  sats.sort((a, b) => a[0] - b[0]);

  const out = path.join(DATA, 'gcat.json');
  fs.writeFileSync(out, JSON.stringify({
    generated: new Date().toISOString(),
    source: {
      name: 'GCAT (J. McDowell, planet4589.org/space/gcat)',
      url: 'https://planet4589.org/space/gcat/',
      license: 'CC-BY 4.0',
      asOf: updated ? new Date(`${updated.replace(/ +/g, ' ')} UTC`).toISOString().slice(0, 10) : null,
    },
    fields: ['norad', 'category', 'class', 'purpose', 'sector', 'discipline', 'owner', 'state', 'maker',
      'bus', 'program', 'massKg', 'massEstimated', 'sizeM', 'sizeEstimated', 'comment'],
    ...Object.fromEntries(Object.entries(t).map(([k, v]) => [k, v.values])),
    launchDates,
    sats,
  }));
  console.log(`gcat.json  ${sats.length}/${tracked.size} tracked objects · ${withPurpose} with purpose · ${withMass} with mass `
    + `(${(fs.statSync(out).size / 1048576).toFixed(2)} MB, GCAT ${updated})`);
}

main();
