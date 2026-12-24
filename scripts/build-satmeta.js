#!/usr/bin/env node
/**
 * Build per-NORAD satellite metadata for profiles:
 *   - CelesTrak SATCAT (launch date/site, ops status, object type, owner)
 *   - SatNOGS DB (status, website, names, image) for smallsat descriptions
 *   - CEOS EO Handbook (instruments + applications) for EO/weather matches
 *
 *   node scripts/build-satmeta.js [--skip-fetch] [--ceos-limit=N]
 *
 * Reads   data/catalog.json (optional filter)
 * Writes  data/satmeta.json, data/raw-satcat.csv, data/raw-satnogs.json
 */

const fs = require('fs');
const path = require('path');
const { spawnSync, execFile } = require('child_process');

const ROOT = path.join(__dirname, '..');
const DATA = path.join(ROOT, 'data');
const UA = process.env.OVERHEAD_UA
  || 'OverheadSatCatalog/1.0 (+https://github.com/goldsteinmarcmd/overhead; research use)';

// The full catalog, not GROUP=active: we also track a few objects that are no longer active.
const SATCAT_URL = 'https://celestrak.org/pub/satcat.csv';
const SATNOGS_URL = 'https://db.satnogs.org/api/satellites/?format=json';
const CEOS_INDEX = 'https://database.eohandbook.com/database/missionindex.aspx';
const CEOS_MISSION = (id) => `https://database.eohandbook.com/database/missionsummary.aspx?missionID=${id}`;

const args = process.argv.slice(2);
const SKIP_FETCH = args.includes('--skip-fetch');
const ceosLimitArg = args.find((a) => a.startsWith('--ceos-limit='));
const CEOS_LIMIT = ceosLimitArg ? parseInt(ceosLimitArg.split('=')[1], 10) : Infinity;

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function curlTo(url, outPath) {
  const res = spawnSync(
    'curl',
    ['-fsSL', '--retry', '3', '--retry-delay', '2', '--max-time', '120', '-A', UA, url, '-o', outPath],
    { encoding: 'utf8' },
  );
  if (res.status !== 0) throw new Error(`curl failed ${url}: ${res.stderr || res.status}`);
}

function curlText(url, maxTime = 40) {
  const res = spawnSync(
    'curl',
    ['-fsSL', '--max-time', String(maxTime), '-A', UA, url],
    { encoding: 'utf8', maxBuffer: 6 * 1024 * 1024 },
  );
  if (res.status !== 0) return null;
  return res.stdout || '';
}

function curlTextAsync(url, maxTime) {
  return new Promise((resolve) => {
    execFile('curl', ['-fsSL', '--max-time', String(maxTime), '-A', UA, url],
      { encoding: 'utf8', maxBuffer: 6 * 1024 * 1024 }, (err, stdout) => resolve(err ? null : stdout));
  });
}

function normName(s) {
  return String(s || '')
    .toUpperCase()
    .replace(/\([^)]*\)/g, ' ')
    .replace(/[^A-Z0-9]+/g, ' ')
    .trim()
    .replace(/\s+/g, ' ');
}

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

/** CEOS launch dates: "11 Feb 2013", "Feb 2013" or "2013". */
function parseCeosDate(text) {
  const m = (text || '').trim().match(/^(?:(?:(\d{1,2}) )?([A-Z][a-z]{2})[a-z]* )?(\d{4})$/);
  if (!m) return null;
  const precision = m[1] ? 'day' : m[2] ? 'month' : 'year';
  return { text: m[0], precision, ms: Date.parse(`${m[1] || 1} ${m[2] || 'Jan'} ${m[3]} UTC`) };
}

/** Agree within 3 days, or on the month or year when that is all CEOS gives. */
function datesAgree(ceos, iso) {
  if (!ceos || !iso) return false;
  const digits = { month: 7, year: 4 }[ceos.precision];
  if (digits) return new Date(ceos.ms).toISOString().slice(0, digits) === iso.slice(0, digits);
  return Math.abs(ceos.ms - Date.parse(iso)) <= 3 * 86400000;
}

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

function loadCatalog() {
  const p = path.join(DATA, 'catalog.json');
  if (!fs.existsSync(p)) return null;
  const catalog = JSON.parse(fs.readFileSync(p, 'utf8'));
  const fi = Object.fromEntries(catalog.fields.map((f, i) => [f, i]));
  const byNorad = new Map();
  const byName = new Map();
  for (const row of catalog.sats) {
    const norad = row[fi.norad];
    const name = row[fi.name];
    byNorad.set(norad, { norad, name, orbit: row[fi.orbit] });
    const nn = normName(name);
    if (nn && !byName.has(nn)) byName.set(nn, norad);
  }
  return { byNorad, byName, total: catalog.sats.length };
}

async function main() {
  fs.mkdirSync(DATA, { recursive: true });
  const satcatPath = path.join(DATA, 'raw-satcat.csv');
  const satnogsPath = path.join(DATA, 'raw-satnogs.json');

  if (!SKIP_FETCH || !fs.existsSync(satcatPath)) {
    console.log('Fetching CelesTrak SATCAT (active)…');
    curlTo(SATCAT_URL, satcatPath);
  }
  if (!SKIP_FETCH || !fs.existsSync(satnogsPath)) {
    console.log('Fetching SatNOGS satellite list…');
    curlTo(SATNOGS_URL, satnogsPath);
  }

  const catalog = loadCatalog();
  const byNorad = {};

  // ---- SATCAT ----
  const satcatRows = parseCsv(fs.readFileSync(satcatPath, 'latin1'));
  const header = satcatRows[0].map((h) => h.trim());
  const idx = Object.fromEntries(header.map((h, i) => [h, i]));
  let satcatHits = 0;
  for (const row of satcatRows.slice(1)) {
    const norad = parseInt(row[idx.NORAD_CAT_ID], 10);
    if (!Number.isFinite(norad)) continue;
    if (catalog && !catalog.byNorad.has(norad)) continue;
    const code = (row[idx.OPS_STATUS_CODE] || '').trim();
    byNorad[String(norad)] = {
      ...(byNorad[String(norad)] || {}),
      norad,
      launchDate: (row[idx.LAUNCH_DATE] || '').trim() || undefined,
      launchSite: (row[idx.LAUNCH_SITE] || '').trim() || undefined,
      decayDate: (row[idx.DECAY_DATE] || '').trim() || undefined,
      opsStatusCode: code || undefined,
      opsStatus: OPS_LABEL[code] || (code ? `Status ${code}` : undefined),
      objectType: (row[idx.OBJECT_TYPE] || '').trim() || undefined,
      satcatOwner: (row[idx.OWNER] || '').trim() || undefined,
      cospar: (row[idx.OBJECT_ID] || '').trim() || undefined,
      objectName: (row[idx.OBJECT_NAME] || '').trim() || undefined,
    };
    satcatHits++;
  }
  console.log(`SATCAT joined: ${satcatHits}`);

  // SATCAT dates satellites released from the ISS to 1998, the station's own launch.
  const gcatPath = path.join(DATA, 'gcat.json');
  if (fs.existsSync(gcatPath)) {
    const dates = JSON.parse(fs.readFileSync(gcatPath, 'utf8')).launchDates || {};
    let fixed = 0;
    for (const [norad, date] of Object.entries(dates)) {
      if (!byNorad[norad] || byNorad[norad].launchDate === date) continue;
      byNorad[norad].launchDate = date;
      byNorad[norad].launchSite = undefined; // also the station's
      fixed++;
    }
    console.log(`Launch dates corrected from GCAT: ${fixed}`);
  }

  // ---- SatNOGS ----
  const satnogs = JSON.parse(fs.readFileSync(satnogsPath, 'utf8'));
  let satnogsHits = 0;
  for (const s of satnogs) {
    const norad = s.norad_cat_id ?? s.norad_follow_id;
    if (!norad || (catalog && !catalog.byNorad.has(norad))) continue;
    const key = String(norad);
    const website = (s.website || '').trim();
    const citation = (s.citation || '').trim();
    const descBits = [];
    if (s.names) descBits.push(`Also known as ${s.names}`);
    if (website) descBits.push(`Project site: ${website}`);
    else if (/^https?:\/\//i.test(citation)) descBits.push(citation);

    const entry = byNorad[key] || { norad };
    entry.satnogs = {
      satId: s.sat_id,
      name: s.name,
      names: s.names || undefined,
      status: s.status || undefined,
      launched: s.launched || undefined,
      website: website || undefined,
      image: s.image ? `https://db-satnogs.freetls.fastly.net/media/${s.image}` : undefined,
      countries: s.countries || undefined,
      description: descBits.join('. ') || undefined,
    };
    if (!entry.launchDate && s.launched) {
      entry.launchDate = String(s.launched).slice(0, 10);
    }
    if (!entry.opsStatus && s.status) {
      entry.opsStatus = s.status === 'alive' ? 'Operational' : s.status;
    }
    byNorad[key] = entry;
    satnogsHits++;
  }
  console.log(`SatNOGS joined: ${satnogsHits}`);

  // ---- CEOS EO Handbook (mission index → summaries) ----
  // A mission is joined by the NORAD number on its page, or by name when the page has
  // none. Either way the launch dates must agree: names alone put GOES-1 on GOES 16.
  let ceosHits = 0;
  if (CEOS_LIMIT > 0) {
    console.log('Fetching CEOS mission index…');
    const ceosPath = path.join(DATA, 'raw-ceos.json');
    const cached = SKIP_FETCH && fs.existsSync(ceosPath) ? JSON.parse(fs.readFileSync(ceosPath, 'utf8')) : null;
    const indexHtml = cached ? cached.index : curlText(CEOS_INDEX, 45) || '';
    const missions = new Map();
    for (const row of indexHtml.split(/<tr class="mission-row/).slice(1)) {
      const m = row.match(/data-mission-id="(\d+)"\s+title="([^"]+)"/i);
      if (!m || missions.has(m[1])) continue;
      if (/title="(Planned|Approved|Considered|Prototype|Being developed)[^"]*"/i.test(row)) continue; // not launched
      missions.set(m[1], { id: m[1], name: m[2].trim() });
    }
    const toFetch = [...missions.values()].slice(0, CEOS_LIMIT);
    console.log(`  ${toFetch.length} launched missions; reading their pages…`);

    // A few at a time: quick without leaning on the CEOS server.
    let nextPage = 0;
    let failed = 0;
    await Promise.all(Array.from({ length: 4 }, async () => {
      while (nextPage < toFetch.length) {
        const mission = toFetch[nextPage++];
        mission.html = cached?.pages[mission.id];
        if (mission.html) continue;
        mission.html = await curlTextAsync(CEOS_MISSION(mission.id), 25);
        if (!mission.html) failed++;
        await sleep(150);
      }
    }));
    fs.writeFileSync(ceosPath, JSON.stringify({
      index: indexHtml,
      pages: Object.fromEntries(toFetch.filter((m) => m.html).map((m) => [m.id, m.html])),
    }));
    if (failed) console.log(`  ${failed} pages failed to load`);

    const joins = [];
    let mismatched = 0;
    for (const mission of toFetch) {
      if (!mission.html) continue;
      const launched = parseCeosDate((mission.html.match(/lblLaunchDate">([^<]*)/) || [])[1]);
      const onPage = Number((mission.html.match(/CATNR=(\d+)/i) || [])[1]) || null;
      const sameLaunch = (norad) => datesAgree(launched, byNorad[String(norad)]?.launchDate);
      if (onPage) {
        if (!byNorad[String(onPage)]) continue; // no longer tracked
        const sameName = normName(catalog?.byNorad.get(onPage)?.name) === normName(mission.name);
        if (sameLaunch(onPage) || sameName) joins.push({ mission, norad: onPage, by: 'norad' });
        else {
          mismatched++;
          console.log(`  skip ${mission.name}: NORAD ${onPage} was launched ${byNorad[String(onPage)].launchDate}, not ${launched?.text}`);
        }
        continue;
      }
      if (!launched || launched.precision === 'year' || !catalog) continue;
      const nn = normName(mission.name);
      if (nn.length < 3) continue;
      const hits = [...catalog.byName].filter(([cn, n]) => (
        (cn === nn || cn.startsWith(`${nn} `) || nn.startsWith(`${cn} `) || cn.replace(/ /g, '') === nn.replace(/ /g, ''))
        && sameLaunch(n)));
      if (hits.length) joins.push({ mission, norad: hits[0][1], by: 'name' });
    }

    // NORAD joins first, so a name match never takes a satellite's own page away.
    joins.sort((a, b) => (a.by === b.by ? 0 : a.by === 'norad' ? -1 : 1));
    const byHow = { norad: 0, name: 0 };
    for (const { mission, norad, by } of joins) {
      const html = mission.html;
      const entry = byNorad[String(norad)];
      if (entry.ceos) continue;
      const ceos = {
        missionId: mission.id,
        name: mission.name,
        url: CEOS_MISSION(mission.id),
        instruments: [],
      };
      const metaDesc = html.match(/<meta name="description" content="([^"]+)"/i);
      if (metaDesc) {
        const desc = metaDesc[1]
          .replace(/&amp;/g, '&')
          .replace(/&lt;/g, '<')
          .replace(/&gt;/g, '>')
          .replace(/&#39;/g, "'")
          .replace(/&quot;/g, '"');
        const inst = desc.match(/Instruments:\s*([^.]+)/i);
        if (inst) ceos.instruments = inst[1].split(',').map((s) => s.trim()).filter(Boolean);
        const app2 = desc.match(/Instruments:[^.]+\.\s*Measurements:[^.]+\.\s*(.+)$/i)
          || desc.match(/Instruments:[^.]+\.\s*(.+)$/i);
        if (app2) ceos.applications = app2[1].trim().slice(0, 320);
      }
      const titles = [...html.matchAll(/data-instrument-id="\d+"\s+title="([^"]+)"/g)].map((x) => x[1]);
      if (titles.length) ceos.instruments = [...new Set(titles)];
      if (!ceos.instruments.length && !ceos.applications) continue;
      entry.ceos = ceos;
      byHow[by]++;
      ceosHits++;
    }
    console.log(`CEOS joined: ${ceosHits} (${byHow.norad} by NORAD, ${byHow.name} by name and launch date; ${mismatched} skipped)`);
  }

  const payload = {
    generated: new Date().toISOString(),
    sources: {
      satcat: { name: 'CelesTrak SATCAT', url: 'https://celestrak.org/satcat/satcat-format.php', query: SATCAT_URL },
      satnogs: { name: 'SatNOGS DB', url: 'https://db.satnogs.org/', license: 'CC BY-SA 4.0' },
      ceos: { name: 'CEOS EO Handbook (MIM)', url: 'https://database.eohandbook.com/' },
    },
    stats: {
      satcatHits,
      satnogsHits,
      ceosHits,
      emitted: Object.keys(byNorad).length,
    },
    byNorad,
  };

  const out = path.join(DATA, 'satmeta.json');
  fs.writeFileSync(out, JSON.stringify(payload));
  console.log(`Wrote ${out} (${(fs.statSync(out).size / 1024 / 1024).toFixed(2)} MB, ${payload.stats.emitted} sats)`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
