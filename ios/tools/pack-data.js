#!/usr/bin/env node
/**
 * Packs the newest satellite data into the one file the app downloads.
 *
 *   node ios/tools/pack-data.js satellites-v1.bin
 *
 * .github/workflows/app-data.yml runs this every hour and publishes the result, so
 * CelesTrak and GCAT get one visitor instead of one per phone. It writes nothing
 * when the published file is still recent or CelesTrak has nothing newer.
 *
 * The file is JSON, compressed with raw DEFLATE:
 *   { made, orbits, single: { NORAD: CSV }, satcat, gcatObjects, gcatPayloads }
 * holding the sources' own text. The app turns it into a catalog with update.js.
 * If the layout ever changes, publish it under a new name: old apps keep asking for this one.
 */

const fs = require('fs');
const path = require('path');
const vm = require('vm');
const zlib = require('zlib');
const { PAYLOAD_COLUMNS, OBJECT_COLUMNS, parseTsv } = require('../../scripts/lib/gcat');
const { readSatcat } = require('../../scripts/lib/satcat');

const PUBLISHED = 'https://github.com/goldsteinmarcmd/overhead/releases/download/app-data/satellites-v1.bin';
const GP = 'https://celestrak.org/NORAD/elements/gp.php';
const GCAT = 'https://planet4589.org/space/gcat/tsv/cat';
const SOURCES = {
  orbits: `${GP}?GROUP=active&FORMAT=csv`,
  satcat: 'https://celestrak.org/satcat/records.php?GROUP=active&FORMAT=csv',
  gcatObjects: `${GCAT}/satcat100k.tsv`,
  gcatPayloads: `${GCAT}/psatcat100k.tsv`,
};
/** Each throws, or gives no rows, for anything but the real table. */
const ROWS = {
  satcat: (text) => readSatcat(text).length,
  gcatObjects: (text) => parseTsv(text, OBJECT_COLUMNS, 'GCAT').rows.length,
  gcatPayloads: (text) => parseTsv(text, PAYLOAD_COLUMNS, 'GCAT').rows.length,
};

const HOUR = 3600 * 1000;
/** New orbits come out every 2 hours; the slack is for GitHub starting jobs at uneven times. */
const RECENT = 1.8 * HOUR;
/** Longer than this without new orbits and the job fails, so that GitHub sends an email. */
const OVERDUE = 12 * HOUR;

const encode = (pack) => zlib.deflateRawSync(JSON.stringify(pack), { level: 9 });
const decode = (data) => JSON.parse(zlib.inflateRawSync(data).toString('utf8'));

async function download(fetch, url) {
  const response = await fetch(url, { signal: AbortSignal.timeout(60000) });
  return { status: response.status, body: Buffer.from(await response.arrayBuffer()) };
}

async function text(fetch, url) {
  const { status, body } = await download(fetch, url);
  if (status !== 200) throw new Error(`${url} answered ${status}: ${body.toString('utf8').trim().slice(0, 120)}`);
  return body.toString('utf8');
}

async function published(fetch, log) {
  try {
    const { status, body } = await download(fetch, PUBLISHED);
    if (status === 200) return decode(body);
    if (status !== 404) log(`The published file answered ${status}`);
  } catch (error) {
    log(`The published file could not be read: ${error.message}`);
  }
  return null;
}

/** The app's own update script and data, to try the downloads on. */
function updateScript() {
  const app = (f) => fs.readFileSync(path.join(__dirname, '..', 'Overhead', 'Resources', 'Data', f), 'utf8');
  const context = vm.createContext({});
  vm.runInContext(app('update.js'), context);
  return { ...context.OverheadUpdate, catalog: app('catalog.json'), tables: app('update-tables.json') };
}

/** Returns the new pack, or null if there is nothing new to publish. */
async function makePack({ fetch = globalThis.fetch, now = Date.now(), pause = 400, log = console.log } = {}) {
  const last = await published(fetch, log);
  const age = last ? now - Date.parse(last.made) : Infinity;
  if (age < RECENT) {
    log(`Published ${Math.round(age / 60000)} minutes ago, so there is nothing new yet`);
    return null;
  }

  const pack = { made: `${new Date(now).toISOString().slice(0, 19)}Z`, single: {} };
  try {
    pack.orbits = await text(fetch, SOURCES.orbits);
  } catch (error) {
    // GitHub's machines share addresses, and CelesTrak gives each one copy. The next run gets another machine.
    if (/has not updated/.test(error.message) && age < OVERDUE) {
      log('CelesTrak has already sent this address its copy. Trying again next time');
      return null;
    }
    throw error;
  }

  // The rest is a bonus: if a source is down, its last good file will do.
  for (const [name, rows] of Object.entries(ROWS)) {
    const old = last?.[name] ?? null;
    try {
      const fresh = await text(fetch, SOURCES[name]);
      if (rows(fresh) < (old ? rows(old) * 0.9 : 1)) throw new Error(`${name} is much shorter than before`);
      pack[name] = fresh;
    } catch (error) {
      log(`Keeping the previous ${name}: ${error.message}`);
      pack[name] = old;
    }
  }

  const script = updateScript();
  const wanted = script.begin(script.catalog, script.tables, pack.orbits);
  for (const norad of wanted) {
    await new Promise((resolve) => { setTimeout(resolve, pause); });
    try {
      pack.single[norad] = await text(fetch, `${GP}?CATNR=${norad}&FORMAT=csv`);
    } catch (error) {
      log(`Keeping the previous orbit of ${norad}: ${error.message}`);
      pack.single[norad] = last?.single[norad] ?? null;
    }
  }

  // Never publish what the app could not use.
  const result = script.finish({ ...pack, now: pack.made });
  const catalog = JSON.parse(result.catalog);
  log(`${catalog.count.toLocaleString('en-US')} satellites, orbits from ${catalog.orbitsAsOf}, `
    + `${result.added} added and ${result.removed} removed since the app's own data`);
  return pack;
}

module.exports = { makePack, encode, decode, PUBLISHED, SOURCES, GP };

if (require.main === module) {
  const file = process.argv[2];
  if (!file) {
    console.error('Usage: node ios/tools/pack-data.js <file to write>');
    process.exit(1);
  }
  makePack().then((pack) => {
    if (!pack) return;
    const data = encode(pack);
    fs.writeFileSync(file, data);
    console.log(`Wrote ${file}, ${(data.length / 1e6).toFixed(1)} MB`);
  }).catch((error) => {
    console.error(error.message);
    process.exit(1);
  });
}
