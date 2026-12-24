/**
 * Rebuilds the app's catalog from fresh downloads, on the phone.
 *
 * Runs when someone taps Update data. Swift does the downloading and calls:
 *   begin(catalog, tables, gpCsv)  → NORAD numbers to ask for one by one
 *   finish(downloads)              → { catalog: the new catalog.json, added, removed }
 *
 * It always starts from the catalog that came with the app, so mistakes cannot
 * build up over many updates, and applies the same rules as the website. Only the
 * orbits are essential: without the other files, satellites the app already knows
 * keep their details and new ones get what their name reveals.
 *
 * No browser or Node features here: it runs in bare JavaScriptCore.
 */

const { parseGpCsv } = require('./omm');
const { classify, orbitOf, dossierMatcher } = require('./classify');
const { PAYLOAD_COLUMNS, OBJECT_COLUMNS, parseTsv, noradOf, orgNamer, describe } = require('./gcat');
const { readSatcat } = require('./satcat');
const { COLUMNS, LAUNCH_SITES, ORBITS, purposeText, stringTable, tally } = require('./app-catalog');

const TEXT_COLUMNS = ['purpose', 'sector', 'program', 'maker', 'bus', 'launchDate', 'launchSite', 'status', 'cospar'];
const ORBIT_COLUMNS = ['epochJD', 'bstar', 'inclination', 'raan', 'eccentricity', 'argPerigee', 'meanAnomaly',
  'meanMotion', 'orbit', 'perigeeKm', 'apogeeKm'];

let base;
let tables;
let records;
let position;

const tidyName = (name) => name.replace(/\s+/g, ' ').trim();

function begin(catalogJson, tablesJson, gpCsv) {
  base = JSON.parse(catalogJson);
  tables = JSON.parse(tablesJson);
  records = new Map(parseGpCsv(gpCsv, 'CelesTrak').map((r) => [Number(r.NORAD_CAT_ID), r]));
  // A download can be cut short and still look like a table.
  if (records.size < base.count * 0.8) {
    throw new Error(`CelesTrak sent ${records.size} satellites, but about ${base.count} were expected.`);
  }
  position = new Map(base.satellites.norad.map((n, i) => [n, i]));
  const researched = tables.dossiers.map((d) => d.norad).filter((n) => n != null && position.has(n));
  const wanted = [...new Set([...tables.unlisted, ...researched])].filter((n) => !records.has(n));
  return wanted;
}

/** Julian date of "2026-12-23T23:01:59.178144". */
function julian(epoch) {
  return Date.parse(`${epoch.slice(0, 19)}Z`) / 86400000 + 2440587.5 + Number(`0${epoch.slice(19) || '.0'}`) / 86400;
}

function orbitColumns(r) {
  const e = {
    epochJD: julian(r.EPOCH),
    bstar: Number(r.BSTAR) || 0,
    inclination: Number(r.INCLINATION),
    raan: Number(r.RA_OF_ASC_NODE),
    eccentricity: Number(r.ECCENTRICITY),
    argPerigee: Number(r.ARG_OF_PERICENTER),
    meanAnomaly: Number(r.MEAN_ANOMALY),
    meanMotion: Number(r.MEAN_MOTION),
  };
  const orb = orbitOf(e.meanMotion, e.eccentricity, e.inclination);
  if (!orb || !Object.values(e).every(Number.isFinite)) return null;
  return {
    ...e,
    orbit: ORBITS.indexOf(orb.cls),
    perigeeKm: Math.round(orb.perigee),
    apogeeKm: Math.round(orb.apogee),
    cls: orb.cls,
  };
}

/** GCAT's files for catalog numbers above 99999: everything catalogued since July 2026. */
function readGcat(objectsTsv, payloadsTsv) {
  if (!objectsTsv || !payloadsTsv) return new Map();
  const orgList = orgNamer(new Map(Object.entries(tables.orgs)));
  const payloads = new Map(parseTsv(payloadsTsv, PAYLOAD_COLUMNS, 'GCAT').rows.map((r) => [noradOf(r), r]));
  const rows = parseTsv(objectsTsv, OBJECT_COLUMNS, 'GCAT').rows.filter((r) => records.has(noradOf(r)));
  return new Map(rows.map((r) => [noradOf(r), describe(r, payloads.get(noradOf(r)), orgList)]));
}

/** The details are a bonus: a bad file must not cost the user their new orbits. */
function optional(read) {
  try { return read(); } catch (error) { return new Map(); }
}

/**
 * downloads: { single: { NORAD: CSV text, or null if it could not be fetched },
 *              satcat, gcatObjects, gcatPayloads: text or null, now: ISO date }
 */
function finish(downloads) {
  const was = base.satellites;
  const oldText = (column, i) => (was[column][i] < 0 ? null : base.strings[was[column][i]]);

  const keepAsIs = new Set();
  for (const [key, text] of Object.entries(downloads.single)) {
    const norad = Number(key);
    if (text == null) { keepAsIs.add(norad); continue; }
    // CelesTrak answers "No GP data found" once something has left orbit.
    if (/^No GP data/i.test(text.trim())) continue;
    try {
      for (const r of parseGpCsv(text, key)) records.set(Number(r.NORAD_CAT_ID), r);
    } catch (error) { keepAsIs.add(norad); }
  }

  const gcat = optional(() => readGcat(downloads.gcatObjects, downloads.gcatPayloads));
  const satcat = optional(() => new Map(downloads.satcat ? readSatcat(downloads.satcat).map((s) => [s.norad, s]) : []));
  const dossierFor = dossierMatcher(tables.dossiers);
  const dossierIndex = new Map(base.dossierKeys.map((key, i) => [key, i]));
  const categoryIndex = new Map(base.categories.map((c, i) => [c.id, i]));
  const countryIndex = new Map(base.countries.map((c, i) => [c.id, i]));
  const text = stringTable();
  const operators = stringTable();
  const out = Object.fromEntries(COLUMNS.map((c) => [c, []]));
  const added = [];
  let newest = '';

  const all = [...new Set([...records.keys(), ...keepAsIs])].sort((a, b) => a - b);
  for (const norad of all) {
    const i = position.get(norad);
    const known = i !== undefined;
    const r = records.get(norad);
    const orbit = r ? orbitColumns(r) : known && Object.fromEntries(ORBIT_COLUMNS.map((c) => [c, was[c][i]]));
    if (!orbit) continue;
    if (r && r.EPOCH > newest && Date.parse(`${r.EPOCH.slice(0, 19)}Z`) <= Date.parse(downloads.now)) newest = r.EPOCH;

    // The catalog has nicer names for some, from CelesTrak's smaller lists.
    const listed = r && tidyName(r.OBJECT_NAME);
    const renamed = known && r && listed !== (tables.listedNames[norad] ?? was.name[i]);
    const name = !known || renamed ? listed : was.name[i];
    const g = gcat.get(norad);
    const s = satcat.get(norad);
    let row = known
      ? Object.fromEntries([...COLUMNS.map((c) => [c, was[c][i]]), ...TEXT_COLUMNS.map((c) => [c, oldText(c, i)]),
        ['operator', base.operators[was.operator[i]].name]])
      : { sizeKnown: 0, massKg: 0, massEstimated: 0, dossier: -1 };

    // New launches start out as "OBJECT A" and get their real name and owner later.
    if (!known || g || renamed) {
      // The active list has no groups. This is the one group a dossier depends on.
      const group = g?.category === 'NAV' && /^COSMOS/i.test(name) ? 'glo-ops' : 'active';
      const c = classify(name, group, g, orbit.cls);
      if (!known || c.by !== 'group') {
        const dossier = dossierFor(norad, name, group);
        // A hand-researched dossier that already covers it stays.
        if (dossier || row.dossier < 0) {
          row.category = categoryIndex.get(dossier ? dossier.category : c.cat);
          row.operator = dossier ? dossier.operator : c.operator;
          row.dossier = dossier ? dossierIndex.get(dossier.key) : -1;
        }
        row.country = countryIndex.get(c.owner);
      }
    }
    if (g) {
      row = {
        ...row,
        massKg: g.massKg || 0,
        massEstimated: g.massEstimated,
        purpose: purposeText(g.purpose, g.discipline, g.comment),
        sector: g.sector,
        program: g.program,
        maker: g.maker,
        bus: g.bus,
      };
    }
    if (!known || (g && !row.sizeKnown)) {
      const key = row.dossier < 0 ? null : base.dossierKeys[row.dossier];
      const size = tables.sizes[key] ?? g?.sizeM ?? null;
      row.sizeM = size ?? tables.categorySizes[base.categories[row.category].id] ?? 2;
      row.sizeKnown = size == null ? 0 : 1;
    }
    if (s) {
      row.status = s.opsStatus;
      row.cospar = s.cospar;
      if (!known) {
        row.launchDate = s.launchDate;
        row.launchSite = LAUNCH_SITES[s.launchSite] || s.launchSite;
      }
    }
    if (g?.launchDate && g.launchDate !== row.launchDate) {
      row.launchDate = g.launchDate;
      row.launchSite = null;
    }
    row.cospar = row.cospar || r?.OBJECT_ID;

    const values = { ...row, ...orbit, norad, name, operator: operators.add(row.operator) };
    for (const c of TEXT_COLUMNS) values[c] = text.add(values[c]);
    for (const c of COLUMNS) out[c].push(values[c]);
    if (!known) added.push(norad);
  }

  // Most satellites first, as in the catalog that ships.
  const operatorCounts = tally(out.operator, operators.strings.length);
  const order = operatorCounts.map((n, i) => i).sort((a, b) => operatorCounts[b] - operatorCounts[a] || a - b);
  const rank = new Map(order.map((from, to) => [from, to]));
  out.operator = out.operator.map((i) => rank.get(i));

  const present = new Set(out.norad);
  const stillHere = (table) => Object.fromEntries(Object.entries(table).filter(([norad]) => present.has(Number(norad))));
  const recount = (list, column) => {
    const counts = tally(column, list.length);
    return list.map((item, i) => ({ ...item, count: counts[i] }));
  };
  const catalog = {
    ...base,
    orbitsAsOf: newest ? `${newest.slice(0, 19)}Z` : base.orbitsAsOf,
    count: out.norad.length,
    categories: recount(base.categories, out.category),
    countries: recount(base.countries, out.country),
    operators: order.map((i) => ({ name: operators.strings[i], count: operatorCounts[i] })),
    strings: text.strings,
    satellites: out,
    instruments: stillHere(base.instruments),
    notes: stillHere(base.notes),
  };
  const removed = base.satellites.norad.filter((n) => !present.has(n)).length;
  base = tables = records = position = undefined;
  return { catalog: JSON.stringify(catalog), added: added.length, removed };
}

module.exports = { begin, finish };
