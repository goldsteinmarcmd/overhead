/**
 * The layout of the app's catalog.json. Shared by build-app-data.js, which makes
 * the copy that ships, and update-on-phone.js, which rebuilds it on the phone.
 */

/** One array per field, all in the same order. */
const COLUMNS = [
  'norad', 'name', 'category', 'country', 'operator', 'orbit', 'perigeeKm', 'apogeeKm', 'dossier',
  'epochJD', 'bstar', 'inclination', 'raan', 'eccentricity', 'argPerigee', 'meanAnomaly', 'meanMotion',
  'sizeM', 'sizeKnown', 'massKg', 'massEstimated',
  'purpose', 'sector', 'program', 'maker', 'bus', 'launchDate', 'launchSite', 'status', 'cospar',
];

const LAUNCH_SITES = {
  AFETR: 'Cape Canaveral, Florida', AFWTR: 'Vandenberg, California', STARB: 'Starbase, Texas',
  WLPIS: 'Wallops Island, Virginia', KODAK: 'Kodiak, Alaska',
  ERAS: 'Air launch, Eastern Range', WRAS: 'Air launch, Western Range',
  FRGUI: 'Kourou, French Guiana', RLLB: 'Mahia, New Zealand', SEAL: 'Sea Launch platform, Pacific',
  TYMSC: 'Baikonur, Kazakhstan', PLMSC: 'Plesetsk, Russia', VOSTO: 'Vostochny, Russia', DLS: 'Dombarovsky, Russia',
  TAISC: 'Taiyuan, China', XICLF: 'Xichang, China', JSC: 'Jiuquan, China', WSC: 'Wenchang, China',
  YSLA: 'Yellow Sea launch platform', SCSLA: 'South China Sea launch platform',
  TANSC: 'Tanegashima, Japan', KSCUT: 'Uchinoura, Japan', SRILR: 'Sriharikota, India',
  NSC: 'Naro, South Korea', JJSLA: 'Sea platform near Jeju, South Korea', YUN: 'Sohae, North Korea',
  SMTS: 'Shahrud, Iran', SEMLS: 'Semnan, Iran', ANDSP: 'Andøya, Norway',
};
const ORBITS = ['LEO', 'MEO', 'GEO', 'HEO'];

/** "Earth science — ocean colour. Third-party comment." */
function purposeText(purpose, discipline, comment) {
  if (!purpose) return null;
  return `${purpose}${discipline ? ` — ${discipline}` : ''}.${comment ? ` ${comment.replace(/\.$/, '')}.` : ''}`;
}

/**
 * A satellite's longest dimension in metres, or null when it is not known.
 * `researched` is dimensions.json by mission key, `measured` is GCAT's figure. A fleet's
 * researched size describes one model, so there GCAT's figure for the satellite itself
 * comes first: Starlinks are 9, 29 or 60 m. A researched null means GCAT's figure is in
 * doubt, so the size stays unknown. js/app.js follows the same rules.
 */
function sizeOf(key, norad, researched, measured) {
  if (researched[norad] === null) return null;
  const byHand = researched[key] ?? researched[norad];
  const isFleet = key != null && !/^\d+$/.test(key);
  return (isFleet ? measured || byHand : byHand || measured) || null;
}

/** Repeated text is stored once; columns hold its index, or -1 for none. */
function stringTable() {
  const strings = [];
  const index = new Map();
  return {
    strings,
    add(value) {
      const s = String(value ?? '').trim();
      if (!s) return -1;
      if (!index.has(s)) index.set(s, strings.push(s) - 1);
      return index.get(s);
    },
  };
}

/** How many times each index 0..<n appears. */
function tally(column, n) {
  const counts = new Array(n).fill(0);
  for (const v of column) counts[v]++;
  return counts;
}

module.exports = { COLUMNS, LAUNCH_SITES, ORBITS, purposeText, sizeOf, stringTable, tally };
