/**
 * Reads GCAT, Jonathan McDowell's General Catalog of Artificial Space Objects.
 * Shared by build-gcat.js and by the update script inside the iOS app.
 * Column meanings: https://planet4589.org/space/gcat/web/cat/pcols.html
 */

const PAYLOAD_COLUMNS = ['JCAT', 'Program', 'Class', 'Category', 'Discipline', 'Comment'];
const OBJECT_COLUMNS = ['JCAT', 'Launch_Tag', 'Piece', 'LDate', 'Owner', 'State', 'Manufacturer', 'Bus',
  'Mass', 'MassFlag', 'Length', 'Diameter', 'Span', 'SpanFlag'];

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

/** GCAT TSV → { rows, updated }. Throws if the page is not the table we expect. */
function parseTsv(text, wanted, label) {
  const lines = text.split('\n');
  const header = lines[0].replace(/^#/, '').split('\t').map((h) => h.trim());
  for (const col of wanted) {
    if (!header.includes(col)) throw new Error(`${label}: column ${col} is missing — format changed?`);
  }
  const updated = ((lines[1] || '').match(/Updated (\d{4} \w{3} +\d+)/) || [])[1] || null;
  const rows = lines.slice(1).filter((l) => l && l[0] !== '#').map((line) => {
    const cells = line.split('\t');
    return Object.fromEntries(header.map((h, i) => [h, (cells[i] || '').trim()]));
  });
  return { rows, updated };
}

const noradOf = (row) => Number(row.JCAT.slice(1));

/** The name to show for a row of orgs.tsv. */
const orgLabel = (o) => clean(o.EName) || clean(o.Name) || clean(o.ShortName);

/** Map of org code → label ⇒ a function from "SPXS/NASA" to the names we show. */
function orgNamer(labels) {
  const name = (code) => {
    const key = (code || '').replace(/\?/g, '');
    return OWNER_ALIAS[key] || labels.get(key) || null;
  };
  return (codes) => {
    const names = (clean(codes) || '').split('/').map(name).filter(Boolean);
    return [...new Set(names)].join(' · ') || null;
  };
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

/** One satellite: its row in satcat*.tsv, and in psatcat*.tsv when it is a payload. */
function describe(r, p, orgList) {
  // Satellites released from the ISS carry its 1998 designator, and SATCAT then gives
  // them its 1998 launch date. GCAT knows the launch that really took them up.
  const tag = r.Launch_Tag.match(/^\d{4}-\d{3}$/) && r.LDate.match(/^\d{4} [A-Z][a-z]{2} +\d{1,2}/);
  const released = tag && /^\d{4}-\d{3}/.test(r.Piece) && !r.Piece.startsWith(r.Launch_Tag);
  return {
    category: clean(p?.Category),
    class: clean(p?.Class),
    purpose: purposeLabel(clean(p?.Category), clean(p?.Class)),
    sector: sectorLabel(p?.Class),
    discipline: disciplineLabel(p?.Discipline),
    owner: orgList(r.Owner),
    state: clean(r.State),
    maker: orgList(r.Manufacturer),
    bus: clean(r.Bus)?.replace(/\?$/, '') ?? null,
    program: clean(p?.Program),
    massKg: Number(r.Mass) || null,
    massEstimated: /\?/.test(r.MassFlag) ? 1 : 0,
    sizeM: Math.max(Number(r.Length) || 0, Number(r.Diameter) || 0, Number(r.Span) || 0) || null,
    sizeEstimated: /\?/.test(r.SpanFlag) ? 1 : 0,
    comment: clean(p?.Comment),
    /** Set only where SATCAT's launch date is wrong. */
    launchDate: released ? new Date(`${tag[0]} UTC`).toISOString().slice(0, 10) : null,
  };
}

module.exports = { PAYLOAD_COLUMNS, OBJECT_COLUMNS, parseTsv, noradOf, orgLabel, orgNamer, describe };
