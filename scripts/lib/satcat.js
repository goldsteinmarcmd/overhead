/**
 * Reads CelesTrak's SATCAT CSV: launch, operational status and owner.
 * Shared by build-satmeta.js and by the update script inside the iOS app.
 */

const OPS_LABEL = {
  '+': 'Operational',
  '-': 'Nonoperational',
  P: 'Partially operational',
  B: 'Backup / standby',
  S: 'Stable',
  X: 'Extended mission',
  D: 'Decayed',
  '?': 'Unknown',
};

function parseCsv(text) {
  const rows = [];
  let row = [];
  let field = '';
  let i = 0;
  let inQuotes = false;
  while (i < text.length) {
    const ch = text[i];
    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') { field += '"'; i += 2; continue; }
        inQuotes = false; i++; continue;
      }
      field += ch; i++; continue;
    }
    if (ch === '"') { inQuotes = true; i++; continue; }
    if (ch === ',') { row.push(field); field = ''; i++; continue; }
    if (ch === '\n' || (ch === '\r' && text[i + 1] === '\n')) {
      row.push(field); rows.push(row); row = []; field = '';
      i += ch === '\r' ? 2 : 1; continue;
    }
    if (ch === '\r') { row.push(field); rows.push(row); row = []; field = ''; i++; continue; }
    field += ch; i++;
  }
  if (field.length || row.length) { row.push(field); rows.push(row); }
  return rows;
}

/** One entry per catalogued object. Throws on an error page or a changed header. */
function readSatcat(text) {
  const rows = parseCsv(text);
  const header = rows[0].map((h) => h.trim());
  if (!header.includes('NORAD_CAT_ID')) throw new Error(`Not a SATCAT CSV: ${text.slice(0, 80)}`);
  const idx = Object.fromEntries(header.map((h, i) => [h, i]));
  const cell = (row, column) => (row[idx[column]] || '').trim() || undefined;
  return rows.slice(1).map((row) => {
    const code = cell(row, 'OPS_STATUS_CODE');
    return {
      norad: parseInt(row[idx.NORAD_CAT_ID], 10),
      launchDate: cell(row, 'LAUNCH_DATE'),
      launchSite: cell(row, 'LAUNCH_SITE'),
      decayDate: cell(row, 'DECAY_DATE'),
      opsStatusCode: code,
      opsStatus: OPS_LABEL[code] || (code ? `Status ${code}` : undefined),
      objectType: cell(row, 'OBJECT_TYPE'),
      satcatOwner: cell(row, 'OWNER'),
      cospar: cell(row, 'OBJECT_ID'),
      objectName: cell(row, 'OBJECT_NAME'),
    };
  }).filter((entry) => Number.isFinite(entry.norad));
}

module.exports = { readSatcat };
