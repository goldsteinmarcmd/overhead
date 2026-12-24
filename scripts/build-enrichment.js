#!/usr/bin/env node
/**
 * Build purpose / narrative enrichment from open databases.
 *
 *   node scripts/build-enrichment.js [--skip-fetch] [--recheck-nssdc]
 *
 * Sources
 *   UCS Satellite Database  — purpose, users, operator, comments, COSPAR
 *   ESA eoPortal            — mission page links and excerpts
 *   NASA NSSDCA             — spacecraft pages by COSPAR id, linked and quoted only
 *                             where NSSDCA really has a record
 *   Gunter’s Space Page     — citation links only when already listed in UCS
 *                             sources (no body scrape; site is scrape-hostile)
 *
 * Join order: NORAD id (preferred), then normalized name.
 *
 * Reads   data/raw-ucs.txt (downloaded if missing), data/catalog.json (optional filter)
 * Writes  data/enrichment.json, data/nssdc-pages.json (which ids have a record)
 */

const fs = require('fs');
const path = require('path');
const { spawnSync, execFile } = require('child_process');

const ROOT = path.join(__dirname, '..');
const DATA = path.join(ROOT, 'data');
const UCS_URL =
  'https://www.ucs.org/sites/default/files/2024-01/UCS-Satellite-Database%205-1-2023%20%28text%29.txt';
const UCS_AS_OF = '2023-05-01';
const UCS_PATH = path.join(DATA, 'raw-ucs.txt');
const OUT_PATH = path.join(DATA, 'enrichment.json');
const NSSDC_CACHE = path.join(DATA, 'nssdc-pages.json');
const UA = process.env.OVERHEAD_UA
  || 'OverheadSatCatalog/1.0 (+https://github.com/goldsteinmarcmd/overhead; research use)';

const args = new Set(process.argv.slice(2));
const SKIP_FETCH = args.has('--skip-fetch');
const RECHECK_NSSDC = args.has('--recheck-nssdc');

/** Known mistakes in the final UCS release, by NORAD id. */
const UCS_CORRECTIONS = {
  // CHEOPS is an exoplanet telescope. Its row repeats the comment of the
  // "Checkmate" missile-tracking satellites listed just above it.
  44874: { comments: '' },
};

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function downloadUcs() {
  fs.mkdirSync(DATA, { recursive: true });
  console.log('Fetching UCS Satellite Database…');
  const res = spawnSync(
    'curl',
    ['-fsSL', '--retry', '3', '--retry-delay', '2', '-A', UA, UCS_URL, '-o', UCS_PATH],
    { encoding: 'utf8' },
  );
  if (res.status !== 0) {
    throw new Error(`UCS download failed: ${res.stderr || res.stdout || res.status}`);
  }
  const bytes = fs.statSync(UCS_PATH).size;
  console.log(`  → ${UCS_PATH} (${(bytes / 1024).toFixed(0)} KB)`);
}

/** Minimal TSV parser that respects double-quoted fields. */
function parseTsv(text) {
  const rows = [];
  let row = [];
  let field = '';
  let i = 0;
  let inQuotes = false;
  while (i < text.length) {
    const ch = text[i];
    if (inQuotes) {
      if (ch === '"') {
        if (text[i + 1] === '"') {
          field += '"';
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      field += ch;
      i++;
      continue;
    }
    if (ch === '"') {
      inQuotes = true;
      i++;
      continue;
    }
    if (ch === '\t') {
      row.push(field);
      field = '';
      i++;
      continue;
    }
    if (ch === '\n' || (ch === '\r' && text[i + 1] === '\n')) {
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
      i += ch === '\r' ? 2 : 1;
      continue;
    }
    if (ch === '\r') {
      row.push(field);
      rows.push(row);
      row = [];
      field = '';
      i++;
      continue;
    }
    field += ch;
    i++;
  }
  if (field.length || row.length) {
    row.push(field);
    rows.push(row);
  }
  return rows;
}

function normName(s) {
  if (!s) return '';
  return String(s)
    .toUpperCase()
    .replace(/\([^)]*\)/g, ' ')
    .replace(/[^A-Z0-9]+/g, ' ')
    .trim()
    .replace(/\s+/g, ' ');
}

function parseNorad(raw) {
  if (raw == null || raw === '') return null;
  const n = parseInt(String(raw).replace(/,/g, '').trim(), 10);
  return Number.isFinite(n) && n > 0 ? n : null;
}

function splitUsers(raw) {
  if (!raw) return [];
  return String(raw)
    .split(/[\/,;]+/)
    .map((s) => s.trim())
    .filter(Boolean);
}

/**
 * Drop hedged military / intel speculation ("there may also be a military role",
 * "possible reconnaissance function", etc.). Keep firm classifications.
 */
function scrubUncertainMilitary(text) {
  if (!text) return '';
  const mil = /\b(militar\w*|miltary|strategic(?:\s+imaging)?|recon(?:naissance)?|intel(?:ligence)?|spy|surveil\w*|dual[\s-]?use)\b/i;
  const hedge = /\b(may|might|maybe|possible|possibly|alleged|allegedly|reportedly|suspected|could|perhaps|unclear|rumou?r(?:ed)?|there may)\b/i;
  return text
    .replace(/\s+/g, ' ')
    .split(/(?<=[.!?])\s+/)
    .map((s) => s.trim())
    .filter((s) => s && !(hedge.test(s) && mil.test(s)))
    .join(' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function buildSummary(purpose, detailed, comments) {
  const bits = [];
  if (purpose) {
    bits.push(detailed && detailed !== purpose ? `${purpose} — ${detailed}` : purpose);
  } else if (detailed) {
    bits.push(detailed);
  }
  const cleaned = scrubUncertainMilitary(comments);
  if (cleaned && !bits.some((b) => b.includes(cleaned.slice(0, 40)))) bits.push(cleaned);
  return scrubUncertainMilitary(bits.join('. ').replace(/\.\./g, '.')).trim();
}

/** Rideshare / index pages that are not a satellite mission article. */
const EOPORTAL_REJECT_SLUGS = new Set([
  'content', 'article', 'sso-a', 'stp-2', 'stp2', 'transporter', 'rideshare',
]);

/** Rewrite legacy directory.eoportal.org URLs to the current site. */
function normalizeEoportalUrl(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.replace(/^www\./, '');
    if (!host.includes('eoportal.org')) return null;
    // /web/eoportal/satellite-missions/{letter}/{slug}
    // /web/eoportal/satellite-missions/{slug}
    // Prefer /satellite-missions/{letter}/{slug} or /{group}-missions/{slug}
    let m = u.pathname.match(/\/satellite-missions\/(?:[a-z0-9]+-missions|[a-z])\/([a-z0-9][a-z0-9-]{1,80})/i);
    if (!m) m = u.pathname.match(/\/satellite-missions\/([a-z0-9][a-z0-9-]{1,80})/i);
    if (!m) return null;
    const slug = m[1].toLowerCase();
    if (
      EOPORTAL_REJECT_SLUGS.has(slug)
      || /^(?:[a-z]-)+[a-z]$/.test(slug) // v-w-x-y-z style indexes
      || slug.endsWith('-missions')
    ) return null;
    return `https://www.eoportal.org/satellite-missions/${slug}`;
  } catch {
    return null;
  }
}

/** Only keep an eoPortal URL when the slug overlaps the sat name. */
function slugMatchesSat(url, entry) {
  let slug = '';
  try { slug = new URL(url).pathname.split('/').pop() || ''; } catch { return false; }
  const slugToks = new Set(
    normName(slug.replace(/-/g, ' ')).split(' ').filter((t) => t.length > 2),
  );
  if (!slugToks.size) return false;
  // Same family, different satellite: gaofen-1 is not Gaofen 2.
  const slugNums = slug.match(/\d+/g);
  const nameNums = String(entry.name).match(/\d+/g);
  if (slugNums && nameNums && !slugNums.some((x) => nameNums.includes(x))) return false;
  const nameToks = new Set([
    ...normName(entry.name).split(' '),
    ...normName(entry.summary || '').split(' ').slice(0, 8),
  ].filter((t) => t.length > 2));
  let hits = 0;
  for (const t of slugToks) if (nameToks.has(t)) hits++;
  if (hits >= 2) return true;
  if (hits === 1 && slugToks.size <= 2) return true;
  return false;
}

/** Guess plausible eoPortal slugs from a catalog / UCS name (e.g. SKYSAT-C12 → skysat). */
function candidateEoportalSlugs(name) {
  const n = normName(name);
  if (!n) return [];
  const toks = n.split(' ').filter(Boolean);
  const out = [];
  const push = (s) => {
    const slug = String(s || '').toLowerCase().replace(/[^a-z0-9-]+/g, '-').replace(/^-|-$/g, '');
    if (slug && slug.length >= 3 && !EOPORTAL_REJECT_SLUGS.has(slug) && !out.includes(slug)) {
      out.push(slug);
    }
  };
  // Leading alpha token: SKYSAT / LANDSAT / KOMPSAT
  const lead = (toks[0] || '').match(/^([A-Z]{3,})/);
  if (lead) push(lead[1]);
  if (toks[0]) push(toks[0].toLowerCase());
  if (toks.length >= 2) push(`${toks[0]}-${toks[1]}`.toLowerCase());
  // LETTER+digits families: CBERS4 → cbers, FORMOSAT7 → formosat
  const fam = n.match(/\b([A-Z]{3,})\s*\d/);
  if (fam) push(fam[1]);
  return out;
}

/** Body and final URL of a page; an empty body when the request fails. */
function fetchPage(url) {
  return new Promise((resolve) => {
    execFile('curl', ['-fsSL', '--max-time', '25', '-A', UA, '-w', '\n%{url_effective}', url],
      { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => {
        const cut = (stdout || '').lastIndexOf('\n');
        resolve(err ? { html: '', finalUrl: url } : { html: stdout.slice(0, cut), finalUrl: stdout.slice(cut + 1).trim() });
      });
  });
}

function nssdcIsAvailable() {
  // Deep links currently bounce to a maintenance page on nasa.gov.
  const res = spawnSync(
    'curl',
    ['-sI', '-L', '--max-time', '20', '-A', UA, '-o', '/dev/null', '-w', '%{http_code}\t%{url_effective}',
      'https://nssdc.gsfc.nasa.gov/nmc/spacecraft/display.action?id=1998-067A'],
    { encoding: 'utf8' },
  );
  const [code, finalUrl] = String(res.stdout || '').trim().split('\t');
  if (code !== '200') return false;
  if (/nasa\.gov\/nssdc\/?$/i.test(finalUrl || '')) return false;
  return /nssdc\.gsfc\.nasa\.gov\/nmc\//i.test(finalUrl || '');
}

function normalizeGunterUrl(url) {
  try {
    const u = new URL(url);
    const host = u.hostname.replace(/^www\./, '');
    if (!host.endsWith('skyrocket.de')) return null;
    // www.skyrocket.de/space/doc_sdat/foo.htm → /doc_sdat/foo.htm
    let p = u.pathname.replace(/^\/space/, '');
    if (!/\/doc_sdat\/[^/]+\.htm$/i.test(p)) return null;
    return `https://space.skyrocket.de${p}`;
  } catch {
    return null;
  }
}

function nssdcUrl(cospar) {
  // NSSDCA rejects two-letter piece suffixes ("A valid spacecraft ID must be specified").
  if (!cospar || !/^\d{4}-\d{3}[A-Z]$/i.test(cospar.trim())) return null;
  return `https://nssdc.gsfc.nasa.gov/nmc/spacecraft/display.action?id=${cospar.trim().toUpperCase()}`;
}

function collectUrls(row, startCol) {
  const urls = [];
  for (let i = startCol; i < row.length; i++) {
    const cell = (row[i] || '').trim();
    if (!cell) continue;
    for (const part of cell.split(/\s+/)) {
      if (/^https?:\/\//i.test(part)) urls.push(part.replace(/[),.;]+$/, ''));
    }
  }
  return urls;
}

function decodeHtml(s) {
  return s
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&amp;/g, '&')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/<[^>]+>/g, ' ')
    .replace(/\s+/g, ' ')
    .trim();
}

function fetchText(url) {
  return new Promise((resolve) => {
    execFile('curl', ['-fsSL', '--max-time', '25', '-A', UA, url],
      { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => resolve(err ? null : stdout || ''));
  });
}

/** Run fn over items a few at a time, with a pause per worker to stay polite. */
async function pool(items, size, pauseMs, fn) {
  let next = 0;
  await Promise.all(Array.from({ length: size }, async () => {
    while (next < items.length) {
      await fn(items[next++]);
      await sleep(pauseMs);
    }
  }));
}

/**
 * eoPortal's status codes can't be trusted either way: slugs that don't exist often
 * get 200 with an empty page, and real ones sometimes get 404. So ask a few times
 * and accept only a page that has a mission title on it.
 * → { url, excerpt } or null
 */
async function eoportalPage(url, tries) {
  for (let attempt = 0; attempt < tries; attempt++) {
    if (attempt) await sleep(400);
    const { html, finalUrl } = await fetchPage(url);
    if (!/<title[^>]*>(?!\s*Page not found)[^<]+ - eoPortal/i.test(html)) continue;
    const meta = html.match(/<meta\s+name="description"\s+content="([^"]+)"/i);
    let excerpt = meta ? decodeHtml(decodeHtml(meta[1])) : '';
    if (excerpt.length <= 40) {
      const p = html.match(/<p[^>]*>([^<]{80,500})<\/p>/i);
      excerpt = p ? decodeHtml(p[1]) : '';
    }
    return { url: normalizeEoportalUrl(finalUrl) || url, excerpt: excerpt.slice(0, 420) || null };
  }
  return null;
}

/**
 * NSSDCA answers 200 for ids it has no record of, so the status says nothing.
 * Returns 'record', 'none' (it says there is none), 'error' (its generic error page,
 * which some real missions such as Hubble also get) or null (no usable answer).
 */
function nssdcVerdict(html) {
  if (!html) return null;
  if (/<title>[^<]*Spacecraft - Details/i.test(html)) return 'record';
  if (/no data found|valid spacecraft ID must be specified/i.test(html)) return 'none';
  if (/<title>[^<]*Errors and Messages/i.test(html)) return 'error';
  return null;
}

function nssdcExcerpt(html) {
  const desc = html.match(/Description<\/h2>\s*<p[^>]*>([\s\S]*?)<\/p>/i);
  if (!desc) return null;
  const t = scrubUncertainMilitary(decodeHtml(desc[1]));
  return t.length < 40 ? null : t.slice(0, 420);
}

function loadCatalogNoradsAndNames() {
  const catalogPath = path.join(DATA, 'catalog.json');
  if (!fs.existsSync(catalogPath)) return null;
  const catalog = JSON.parse(fs.readFileSync(catalogPath, 'utf8'));
  const fi = Object.fromEntries(catalog.fields.map((f, i) => [f, i]));
  const norads = new Set();
  const nameToNorad = new Map();
  const cospars = new Map(); // norad → "2021-060A", from the element set
  for (const row of catalog.sats) {
    const norad = row[fi.norad];
    const name = row[fi.name];
    norads.add(norad);
    const [, yy, launch, piece] = row[fi.l1].slice(9, 17).match(/^(\d\d)(\d{3})([A-Z]+)/) || [];
    if (yy) cospars.set(norad, `${yy < 57 ? 20 : 19}${yy}-${launch}${piece}`);
    const nn = normName(name);
    if (nn && !nameToNorad.has(nn)) nameToNorad.set(nn, norad);
  }
  return { norads, nameToNorad, cospars, total: catalog.sats.length };
}

async function main() {
  if (!SKIP_FETCH || !fs.existsSync(UCS_PATH)) downloadUcs();
  else console.log(`Using existing ${UCS_PATH}`);

  const raw = fs.readFileSync(UCS_PATH, 'latin1');
  const rows = parseTsv(raw);
  if (rows.length < 2) throw new Error('UCS file empty or unreadable');
  const header = rows[0].map((h) => h.replace(/^"|"$/g, '').trim());
  const col = (name) => {
    const i = header.findIndex((h) => h === name || h.toLowerCase() === name.toLowerCase());
    if (i < 0) throw new Error(`UCS column missing: ${name}`);
    return i;
  };

  const C = {
    alt: 0,
    name: col('Current Official Name of Satellite'),
    operator: col('Operator/Owner'),
    users: col('Users'),
    purpose: col('Purpose'),
    detailed: col('Detailed Purpose'),
    cospar: col('COSPAR Number'),
    norad: col('NORAD Number'),
    comments: col('Comments'),
    sourceStart: header.findIndex((h) => /^Source Used for Orbital Data$/i.test(h)),
  };
  if (C.sourceStart < 0) C.sourceStart = C.comments + 1;

  const catalog = loadCatalogNoradsAndNames();
  const byNorad = new Map();
  const byName = new Map();
  let parsed = 0;

  console.log('Probing NASA NSSDCA availability…');
  const nssdcOk = nssdcIsAvailable();
  console.log(nssdcOk
    ? '  NSSDCA deep links look reachable'
    : '  NSSDCA offline / redirected — using the records already known');


  for (const row of rows.slice(1)) {
    if (!row.length || row.every((c) => !c)) continue;
    const norad = parseNorad(row[C.norad]);
    if (norad == null) continue;
    parsed++;

    const name = (row[C.name] || '').trim();
    const alt = (row[C.alt] || '').trim();
    const purpose = (row[C.purpose] || '').trim();
    const detailed = (row[C.detailed] || '').trim();
    const fix = UCS_CORRECTIONS[norad] || {};
    const comments = scrubUncertainMilitary((fix.comments ?? row[C.comments] ?? '').trim());
    const cospar = (row[C.cospar] || '').trim().toUpperCase();
    const operator = (row[C.operator] || '').trim();
    const users = splitUsers(row[C.users]);
    const summary = buildSummary(purpose, detailed, comments);
    const draft = { name, summary };

    const narratives = [];
    const seen = new Set();
    const addNarrative = (provider, url, extra = {}) => {
      if (!url || seen.has(`${provider}|${url}`)) return;
      seen.add(`${provider}|${url}`);
      narratives.push({ provider, url, ...extra });
    };

    let sawRejectedEoportal = false;
    for (const url of collectUrls(row, C.sourceStart)) {
      if (/eoportal\.org/i.test(url)) {
        const eo = normalizeEoportalUrl(url);
        if (eo && slugMatchesSat(eo, draft)) {
          addNarrative('eoportal', eo, { label: 'ESA eoPortal' });
        } else {
          sawRejectedEoportal = true;
        }
      }
      const g = normalizeGunterUrl(url);
      if (g) addNarrative('gunter', g, { label: "Gunter’s Space Page", citeOnly: true });
      if (/nssdc\.gsfc\.nasa\.gov\/nmc\/spacecraft\/display\.action/i.test(url)) {
        addNarrative('nssdc', url.split('#')[0], { label: 'NASA NSSDCA' });
      }
    }

    const entry = {
      norad,
      name,
      purpose,
      detailedPurpose: detailed || undefined,
      users,
      operator: operator || undefined,
      cospar: cospar || undefined,
      comments: comments || undefined,
      summary,
      confidence: 'ucs',
      source: 'UCS Satellite Database',
      asOf: UCS_AS_OF,
      narratives,
      match: 'norad',
      _wantEoportalGuess: sawRejectedEoportal && !narratives.some((n) => n.provider === 'eoportal'),
    };

    // Prefer denser narratives / comments if duplicates appear.
    const prev = byNorad.get(norad);
    if (!prev || (entry.narratives.length > prev.narratives.length)
      || ((entry.comments || '').length > (prev.comments || '').length)) {
      byNorad.set(norad, entry);
    }

    for (const label of [name, alt]) {
      const nn = normName(label);
      if (nn && !byName.has(nn)) byName.set(nn, norad);
    }
  }

  console.log(`Parsed ${parsed} UCS rows → ${byNorad.size} unique NORAD ids`);

  // Restrict client payload to objects in our catalog when available.
  const outByNorad = {};
  let noradHits = 0;
  let nameHits = 0;
  let rejected = 0;
  const launchOf = (cospar) => (cospar || '').slice(0, 8); // "2021-060"

  if (catalog) {
    for (const norad of catalog.norads) {
      const e = byNorad.get(norad);
      if (!e) continue;
      // UCS mistypes a few catalog numbers, which then land on satellites that
      // had not been launched when its last edition came out.
      const cospar = catalog.cospars.get(norad) || e.cospar;
      if (Number(cospar?.slice(0, 4)) > Number(UCS_AS_OF.slice(0, 4))) { rejected++; continue; }
      outByNorad[String(norad)] = { ...e, cospar, narratives: [...e.narratives], match: 'norad' };
      noradHits++;
    }
    // Name fallback for catalog sats missing a NORAD hit.
    for (const [nn, catNorad] of catalog.nameToNorad) {
      if (outByNorad[String(catNorad)]) continue;
      const ucsNorad = byName.get(nn);
      if (ucsNorad == null) continue;
      const e = byNorad.get(ucsNorad);
      if (!e) continue;
      // Operators reuse names (GeeSat-5 01 flew in 2022 and again in 2025).
      const cospar = catalog.cospars.get(catNorad);
      if (!cospar || launchOf(cospar) !== launchOf(e.cospar)) { rejected++; continue; }
      outByNorad[String(catNorad)] = {
        ...e,
        cospar,
        narratives: [...e.narratives],
        norad: catNorad,
        match: 'name',
        ucsNorad,
      };
      nameHits++;
    }
    console.log(
      `Catalog join: ${noradHits} by NORAD, ${nameHits} by name `
      + `(of ${catalog.total} catalog objects; UCS has ${byNorad.size}); `
      + `${rejected} rejected as a different satellite`,
    );
  } else {
    for (const [norad, e] of byNorad) outByNorad[String(norad)] = e;
    console.log('No catalog.json yet — writing full UCS index');
  }

  // Excerpts from the last build: NSSDCA verdicts are cached, so its pages aren't reread.
  const lastExcerpts = new Map(); // url → excerpt
  if (fs.existsSync(OUT_PATH)) {
    for (const e of Object.values(JSON.parse(fs.readFileSync(OUT_PATH, 'utf8')).byNorad || {})) {
      for (const n of e.narratives || []) if (n.excerpt) lastExcerpts.set(n.url, n.excerpt);
    }
  }

  // eoPortal: links cited by UCS, plus slugs guessed from the name when UCS only cited
  // a rideshare or wrong page. Only pages that really exist survive.
  {
    const guesses = new Map(); // entry → candidate URLs, best first
    const urls = new Set();
    for (const e of Object.values(outByNorad)) {
      const cited = (e.narratives || []).filter((n) => n.provider === 'eoportal').map((n) => n.url);
      for (const u of cited) urls.add(u);
      if (e._wantEoportalGuess && !cited.length) {
        const list = candidateEoportalSlugs(e.name)
          .map((slug) => `https://www.eoportal.org/satellite-missions/${slug}`)
          .filter((u) => slugMatchesSat(u, e));
        guesses.set(e, list);
        for (const u of list) urls.add(u);
      }
      delete e._wantEoportalGuess;
    }
    console.log(`Reading ${urls.size} eoPortal pages (${guesses.size} satellites need a guessed link)…`);
    const pages = new Map();
    await pool([...urls], 4, 120, async (url) => {
      // Try harder for a page that was there last time.
      const page = await eoportalPage(url, lastExcerpts.has(url) ? 10 : 4);
      if (page) pages.set(url, page);
      else if (lastExcerpts.has(url)) console.log(`  gone since the last build: ${url}`);
    });

    let kept = 0;
    let guessed = 0;
    let dropped = 0;
    const link = (url, e) => {
      const page = pages.get(url);
      if (!page || !slugMatchesSat(page.url, e)) return null;
      return { provider: 'eoportal', url: page.url, label: 'ESA eoPortal', ...(page.excerpt ? { excerpt: page.excerpt } : {}) };
    };
    for (const e of Object.values(outByNorad)) {
      e.narratives = (e.narratives || []).flatMap((n) => {
        if (n.provider !== 'eoportal') return [n];
        const found = link(n.url, e);
        if (found) kept++; else dropped++;
        return found ? [found] : [];
      });
      for (const url of guesses.get(e) || []) {
        const found = link(url, e);
        if (!found) continue;
        e.narratives.unshift(found);
        guessed++;
        break;
      }
    }
    console.log(`  eoPortal links: ${kept} cited, ${guessed} found by name, ${dropped} dropped (no such page)`);
  }

  // Keep only NSSDCA links that open a real record. Verdicts are cached, so a normal
  // build only asks about new ids, plus error pages again after 30 days (they may be
  // a fault at NSSDCA). --recheck-nssdc asks about all of them again.
  const nssdcExcerpts = new Map(); // url → excerpt
  {
    const cache = !RECHECK_NSSDC && fs.existsSync(NSSDC_CACHE)
      ? JSON.parse(fs.readFileSync(NSSDC_CACHE, 'utf8')).pages
      : {};
    const idOf = (url) => (url.match(/[?&]id=([^&]+)/) || [])[1];
    const wanted = new Set();
    for (const e of Object.values(outByNorad)) {
      // Individual megaconstellation satellites have no record (0 of 100+ sampled, Dec 2026).
      const url = /^(starlink|oneweb)/i.test(e.name || '') ? null : nssdcUrl(e.cospar);
      if (url && !(e.narratives || []).some((n) => n.url === url)) {
        e.narratives = [...(e.narratives || []), { provider: 'nssdc', url, label: 'NASA NSSDCA' }];
      }
      for (const n of e.narratives || []) if (n.provider === 'nssdc') wanted.add(n.url);
    }
    const today = new Date().toISOString().slice(0, 10);
    const isKnown = (v) => v === 'record' || v === 'none'
      || (/^error /.test(v || '') && Date.parse(today) - Date.parse(v.slice(6)) < 30 * 86400000);
    const unknown = [...wanted].filter((u) => !isKnown(cache[idOf(u)]));
    console.log(`Checking ${nssdcOk ? unknown.length : 0} NSSDCA records (${wanted.size - unknown.length} already known)…`);
    let unanswered = 0;
    if (nssdcOk) {
      await pool(unknown, 4, 120, async (url) => {
        const html = await fetchText(url);
        const verdict = nssdcVerdict(html);
        if (!verdict) { unanswered++; return; }
        cache[idOf(url)] = verdict === 'error' ? `error ${today}` : verdict;
        const excerpt = verdict === 'record' ? nssdcExcerpt(html) : null;
        if (excerpt) nssdcExcerpts.set(url, excerpt);
      });
      const pages = Object.fromEntries(Object.entries(cache).sort(([a], [b]) => (a < b ? -1 : 1)));
      fs.writeFileSync(NSSDC_CACHE, JSON.stringify({ checked: new Date().toISOString(), pages }));
    }
    const tally = { record: 0, none: 0, error: 0, unanswered: 0 };
    for (const e of Object.values(outByNorad)) {
      if (!e.narratives?.length) continue;
      e.narratives = e.narratives.filter((n) => {
        if (n.provider !== 'nssdc') return true;
        const verdict = (cache[idOf(n.url)] || 'unanswered').split(' ')[0];
        tally[verdict]++;
        return verdict === 'record';
      });
    }
    console.log(`  NSSDCA links: kept ${tally.record}; dropped ${tally.none} with no record, `
      + `${tally.error} that open an error page, ${tally.unanswered} never checked`
      + `${unanswered ? ` (${unanswered} requests got no answer)` : ''}`);
  }

  let excerptCount = 0;
  for (const e of Object.values(outByNorad)) {
    for (const n of e.narratives || []) {
      if (n.provider === 'nssdc') {
        const excerpt = nssdcExcerpts.get(n.url) || lastExcerpts.get(n.url);
        if (excerpt) n.excerpt = excerpt;
      }
      if (n.excerpt) excerptCount++;
    }
  }

  const payload = {
    generated: new Date().toISOString(),
    sources: {
      ucs: {
        name: 'UCS Satellite Database',
        url: 'https://www.ucs.org/resources/satellite-database',
        file: UCS_URL,
        asOf: UCS_AS_OF,
        note: 'UCS paused updates after the 5/1/2023 release. Purpose/users are operator-reported.',
      },
      eoportal: {
        name: 'ESA eoPortal',
        url: 'https://www.eoportal.org/satellite-missions',
        note: 'Mission narrative pages; joined via UCS source links and slug normalization.',
      },
      nssdc: {
        name: 'NASA NSSDCA Master Catalog',
        url: 'https://nssdc.gsfc.nasa.gov/nmc/',
        note: 'Spacecraft pages keyed by COSPAR id. Linked only where NSSDCA has a record.',
      },
      gunter: {
        name: "Gunter’s Space Page",
        url: 'https://space.skyrocket.de/',
        note: 'Citation links only when present in UCS sources — no body scrape.',
      },
    },
    stats: {
      ucsRows: parsed,
      ucsUniqueNorad: byNorad.size,
      catalogNoradHits: noradHits,
      catalogNameHits: nameHits,
      emitted: Object.keys(outByNorad).length,
      excerpts: excerptCount,
    },
    byNorad: outByNorad,
  };

  fs.writeFileSync(OUT_PATH, JSON.stringify(payload));
  const mb = (fs.statSync(OUT_PATH).size / (1024 * 1024)).toFixed(2);
  console.log(`Wrote ${OUT_PATH} (${mb} MB, ${payload.stats.emitted} sats)`);
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
