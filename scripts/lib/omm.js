/**
 * CelesTrak OMM/CSV → TLE lines.
 *
 * Catalog numbers passed 99999 in July 2026 and CelesTrak's FORMAT=tle silently
 * leaves those objects out, so the pipeline reads FORMAT=csv instead. The site
 * propagates from TLE strings, so we write them here, with Alpha-5 ids
 * (100000 → A0000) above 99999. satellite.js treats the id as opaque text;
 * always read the real number from the catalog's `norad` field.
 */

// Alpha-5 skips I and O. Covers 100000–339999.
const ALPHA5 = 'ABCDEFGHJKLMNPQRSTUVWXYZ';

function alpha5(norad) {
  if (norad <= 99999) return String(norad).padStart(5, '0');
  const letter = ALPHA5[Math.floor(norad / 10000) - 10];
  if (!letter) throw new Error(`NORAD ${norad} is beyond the Alpha-5 range (339999)`);
  return letter + String(norad % 10000).padStart(4, '0');
}

/** Digits count at face value, '-' as 1, everything else 0. */
function checksum(line) {
  let sum = 0;
  for (const ch of line) {
    if (ch >= '0' && ch <= '9') sum += +ch;
    else if (ch === '-') sum += 1;
  }
  return sum % 10;
}

/** TLE "assumed decimal" exponent field, 8 chars: 3.2969E-4 → " 32969-3". */
function expField(value) {
  const v = Number(value) || 0;
  if (v === 0) return ' 00000+0';
  let exp = Math.floor(Math.log10(Math.abs(v))) + 1;
  let mant = Math.round((Math.abs(v) / 10 ** exp) * 1e5);
  if (mant >= 1e5) { mant = Math.round(mant / 10); exp += 1; }
  if (exp < -9) return ' 00000+0';
  return `${v < 0 ? '-' : ' '}${String(mant).padStart(5, '0')}${exp > 0 ? '+' : '-'}${Math.abs(exp)}`;
}

/** Mean motion derivative, 10 chars: 3.35E-6 → " .00000335". */
function ndotField(value) {
  const v = Number(value) || 0;
  return `${v < 0 ? '-' : ' '}${Math.abs(v).toFixed(8).replace(/^0/, '')}`;
}

function epochField(iso) {
  const ms = Date.parse(`${iso.slice(0, 19)}Z`);
  const year = new Date(ms).getUTCFullYear();
  const frac = Number(`0${iso.slice(19) || '.0'}`);
  const day = (ms - Date.UTC(year, 0, 1)) / 86400000 + 1 + frac / 86400;
  return String(year % 100).padStart(2, '0') + day.toFixed(8).padStart(12, '0');
}

function angle(value) {
  return Number(value).toFixed(4).padStart(8, ' ');
}

/** One OMM record (CelesTrak column names) → { l1, l2 }. */
function ommToTle(r) {
  const id = alpha5(Number(r.NORAD_CAT_ID));
  const [year, piece = ''] = String(r.OBJECT_ID || '').split('-');
  const intl = (piece ? year.slice(2) + piece : '').padEnd(8, ' ');
  const l1 = `1 ${id}${r.CLASSIFICATION_TYPE || 'U'} ${intl} ${epochField(r.EPOCH)} `
    + `${ndotField(r.MEAN_MOTION_DOT)} ${expField(r.MEAN_MOTION_DDOT)} ${expField(r.BSTAR)} `
    + `${r.EPHEMERIS_TYPE || 0} ${String(r.ELEMENT_SET_NO || 0).slice(-4).padStart(4, ' ')}`;
  // Truncated, not rounded: that is what CelesTrak does, so the lines match theirs exactly.
  const ecc = String(Math.floor(Number(r.ECCENTRICITY) * 1e7 + 1e-6)).padStart(7, '0');
  const l2 = `2 ${id} ${angle(r.INCLINATION)} ${angle(r.RA_OF_ASC_NODE)} ${ecc} `
    + `${angle(r.ARG_OF_PERICENTER)} ${angle(r.MEAN_ANOMALY)} `
    + `${Number(r.MEAN_MOTION).toFixed(8).padStart(11, ' ')}${String(Number(r.REV_AT_EPOCH || 0) % 100000).padStart(5, ' ')}`;
  return { l1: l1 + checksum(l1), l2: l2 + checksum(l2) };
}

const REQUIRED = ['OBJECT_NAME', 'OBJECT_ID', 'EPOCH', 'MEAN_MOTION', 'NORAD_CAT_ID'];

/** CelesTrak GP CSV → records. Throws on an error page or a changed header. */
function parseGpCsv(text, label = 'GP CSV') {
  const lines = text.trim().split(/\r?\n/);
  const header = lines[0].split(',');
  const missing = REQUIRED.filter((c) => !header.includes(c));
  if (missing.length) throw new Error(`${label}: not a GP CSV (missing ${missing.join(', ')}): ${lines[0].slice(0, 80)}`);
  return lines.slice(1).filter(Boolean).map((line) => {
    // Only OBJECT_NAME could ever contain a comma; everything after it is fixed-width in count.
    const cells = line.split(',');
    if (cells.length > header.length) {
      cells.splice(0, cells.length - header.length + 1, cells.slice(0, cells.length - header.length + 1).join(','));
    }
    const r = Object.fromEntries(header.map((h, i) => [h, cells[i]]));
    r.OBJECT_NAME = r.OBJECT_NAME.replace(/^"|"$/g, '').trim();
    return r;
  });
}

module.exports = { alpha5, checksum, ommToTle, parseGpCsv };
