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

const PURPOSE = {
  AST: 'Astronomy',
  BIO: 'Life sciences',
  CAL: 'Calibration target',
  COM: 'Communications',
  EDU: 'Education',
  EOSCI: 'Earth science',
  EW: 'Missile warning and tracking',
  GEOD: 'Geodesy',
  IMG: 'Optical imaging',
  'IMG-R': 'Radar imaging',
  INF: 'Infrastructure or deployer',
  MET: 'Weather imaging',
  'MET-RO': 'Weather sensing (radio occultation)',
  MGRAV: 'Microgravity research',
  MISC: 'Other',
  NAV: 'Navigation and timing',
  PLAN: 'Deep space',
  SCI: 'Space science',
  SIG: 'Signals monitoring',
  SS: 'Human spaceflight',
  TARG: 'Target',
  TECH: 'Technology and training',
  WEAPON: 'Weapon',
};

const SECTOR = { A: 'amateur / academic', B: 'commercial', C: 'civil government', D: 'defense' };

const DISCIPLINE = {
  AIS: 'ship tracking (AIS)', ALT: 'radar altimetry', ATM: 'atmospheric science', AUR: 'aurora',
  BIO: 'life sciences', CR: 'cosmic rays', ENV: 'space environment', ESCI: 'Earth sciences',
  F: 'electromagnetic fields', GEOD: 'geodesy', GRA: 'gamma-ray astronomy', IMG: 'imaging',
  ION: 'ionosphere', IRA: 'infrared astronomy', MG: 'microgravity', MM: 'micrometeorites',
  OA: 'optical astronomy', P: 'particles', PHY: 'fundamental physics', PL: 'planetary science',
  RFA: 'radio astronomy', SMA: 'submillimetre astronomy', SOL: 'solar physics',
  SX: 'solar X-ray astronomy', TECH: 'technology experiments', UVA: 'ultraviolet astronomy',
  XNAV: 'X-ray navigation', XRA: 'X-ray astronomy',
};

/** GCAT owner code → the operator string this project already uses. */
const OWNER_ALIAS = {
  SPXS: 'SpaceX (Space Exploration Technologies Corp.)',
  SPX: 'SpaceX (Space Exploration Technologies Corp.)',
  KUIP: 'Amazon Leo (formerly Kuiper)',
  ZXW: 'China SatNet',
  YUANX: 'Spacesail / Qianfan',
  ONEWEBE: 'Eutelsat Group',
  PLAN: 'Planet Labs PBC',
  SPIRE: 'Spire Global',
  GLOBL: 'Globalstar',
  B1440: 'Bureau 1440',
  ASTS: 'AST SpaceMobile',
  KARI: 'KARI (South Korea)',
  ESA: 'ESA',
  JAXA: 'JAXA',
  ISRO: 'ISRO',
  CASC: 'China Aerospace Science and Technology Corp. (CASC)',
  GSFC: 'NASA', JPL: 'NASA', ARC: 'NASA', MSFC: 'NASA', LARC: 'NASA', LARCN: 'NASA',
  JSC: 'NASA', GRC: 'NASA', KSC: 'NASA', NASA: 'NASA',
};

const clean = (v) => {
  const s = (v || '').trim();
  return !s || s === '-' ? null : s;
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
  const lines = fs.readFileSync(path.join(DATA, `raw-gcat-${key}.tsv`), 'utf8').split('\n');
  const header = lines[0].replace(/^#/, '').split('\t').map((h) => h.trim());
  for (const col of wanted) {
    if (!header.includes(col)) throw new Error(`GCAT ${key}: column ${col} is missing — format changed?`);
  }
  const updated = (lines[1].match(/Updated (\d{4} \w{3} +\d+)/) || [])[1] || null;
  const rows = lines.slice(1).filter((l) => l && l[0] !== '#').map((line) => {
    const cells = line.split('\t');
    return Object.fromEntries(header.map((h, i) => [h, (cells[i] || '').trim()]));
  });
  return { rows, updated };
}

/**
 * "IMG/TECH?" → "Optical imaging / Technology and training (uncertain)".
 * Uncertain military or intelligence guesses are dropped, matching how
 * build-enrichment.js treats hedged claims in UCS text.
 */
function purposeLabel(category, sector) {
  if (!category) return null;
  const military = /D/.test(sector || '') || /SIG|EW|WEAPON|TARG/.test(category);
  const uncertain = category.includes('?');
  if (uncertain && military) return null;
  const parts = category.replace(/[?*]/g, '').split('/').map((c) => (
    c === 'SIG' && /D/.test(sector || '') ? 'Signals intelligence' : PURPOSE[c]
  )).filter(Boolean);
  if (!parts.length) return null;
  return parts.join(' / ') + (uncertain ? ' (uncertain)' : '');
}

const sectorLabel = (cls) => [...(cls || '')].map((c) => SECTOR[c]).filter(Boolean).join(' and ') || null;

const disciplineLabel = (d) => (d || '').replace(/\*/g, '').split('/')
  .map((x) => DISCIPLINE[x]).filter(Boolean).join(', ') || null;

function main() {
  fetchAll();

  const tracked = new Set();
  for (const f of fs.readdirSync(DATA).filter((x) => /^raw-gp-.*\.csv$/.test(x))) {
    for (const r of parseGpCsv(fs.readFileSync(path.join(DATA, f), 'utf8'), f)) tracked.add(Number(r.NORAD_CAT_ID));
  }
  if (!tracked.size) throw new Error('No data/raw-gp-*.csv files. Run ./fetch.sh first.');

  const orgs = new Map(readTsv('orgs', ['Code', 'Name', 'EName']).rows.map((o) => [o.Code, o]));
  const orgName = (code) => {
    const key = (code || '').replace(/\?/g, '');
    if (OWNER_ALIAS[key]) return OWNER_ALIAS[key];
    const o = orgs.get(key);
    return o ? clean(o.EName) || clean(o.Name) || clean(o.ShortName) : null;
  };
  const orgList = (codes) => {
    const names = (clean(codes) || '').split('/').map(orgName).filter(Boolean);
    return [...new Set(names)].join(' · ') || null;
  };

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

  const id = (jcat) => Number(jcat.slice(1));
  const payload = new Map();
  let updated = null;
  for (const key of ['psatcat', 'psatcat100k']) {
    const f = readTsv(key, ['JCAT', 'Program', 'Class', 'Category', 'Discipline', 'Comment']);
    updated = f.updated || updated;
    for (const r of f.rows) if (tracked.has(id(r.JCAT))) payload.set(id(r.JCAT), r);
  }

  const sats = [];
  // Satellites released from the ISS carry its 1998 designator, and SATCAT then gives
  // them its 1998 launch date. GCAT knows the launch that really took them up.
  const launchDates = {};
  let withPurpose = 0;
  let withMass = 0;
  for (const key of ['satcat', 'satcat100k']) {
    const f = readTsv(key, ['JCAT', 'Launch_Tag', 'Piece', 'LDate', 'Owner', 'State', 'Manufacturer', 'Bus', 'Mass', 'MassFlag', 'Length', 'Diameter', 'Span', 'SpanFlag']);
    for (const r of f.rows) {
      const norad = id(r.JCAT);
      if (!tracked.has(norad)) continue;
      const p = payload.get(norad);
      const tag = r.Launch_Tag.match(/^\d{4}-\d{3}$/) && r.LDate.match(/^\d{4} [A-Z][a-z]{2} +\d{1,2}/);
      if (tag && /^\d{4}-\d{3}/.test(r.Piece) && !r.Piece.startsWith(r.Launch_Tag)) {
        launchDates[norad] = new Date(`${tag[0]} UTC`).toISOString().slice(0, 10);
      }
      const purpose = purposeLabel(clean(p?.Category), clean(p?.Class));
      const mass = Number(r.Mass) || null;
      const size = Math.max(Number(r.Length) || 0, Number(r.Diameter) || 0, Number(r.Span) || 0) || null;
      if (purpose) withPurpose++;
      if (mass) withMass++;
      sats.push([
        norad,
        clean(p?.Category),
        clean(p?.Class),
        t.purposes.add(purpose),
        t.sectors.add(sectorLabel(p?.Class)),
        t.disciplines.add(disciplineLabel(p?.Discipline)),
        t.owners.add(orgList(r.Owner)),
        t.states.add(clean(r.State)),
        t.makers.add(orgList(r.Manufacturer)),
        t.buses.add(clean(r.Bus)?.replace(/\?$/, '') ?? null),
        t.programs.add(clean(p?.Program)),
        mass,
        /\?/.test(r.MassFlag) ? 1 : 0,
        size,
        /\?/.test(r.SpanFlag) ? 1 : 0,
        clean(p?.Comment),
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
