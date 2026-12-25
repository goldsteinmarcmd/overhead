#!/usr/bin/env node
/** Checks pack-data.js against the files in ../data, without touching the network. */

const assert = require('assert');
const fs = require('fs');
const path = require('path');
const { makePack, encode, decode, PUBLISHED, SOURCES, GP } = require('./pack-data');

const raw = (f) => fs.readFileSync(path.join(__dirname, '..', '..', 'data', f), 'utf8');
const [header, ...extras] = raw('raw-gp-extra.csv').trim().split(/\r?\n/);
const now = Date.parse('2026-12-25T12:00:00Z');
const hoursAgo = (h) => new Date(now - h * 3600 * 1000).toISOString();
const refusal = 'GP data has not updated since your last successful download of GROUP=active';

const good = {
  [SOURCES.orbits]: raw('raw-gp-active.csv'),
  [SOURCES.satcat]: raw('raw-satcat.csv'),
  [SOURCES.gcatObjects]: raw('raw-gcat-satcat100k.tsv'),
  [SOURCES.gcatPayloads]: raw('raw-gcat-psatcat100k.tsv'),
};
for (const line of extras) good[`${GP}?CATNR=${line.split(',')[11]}&FORMAT=csv`] = `${header}\n${line}`;

/** Answers from memory; anything unknown is a 404. */
async function run(replies) {
  const asked = [];
  const fetch = async (url) => {
    asked.push(url);
    const reply = replies[url] ?? [404, 'Not found'];
    const [status, body] = Array.isArray(reply) ? reply : [200, reply];
    return new Response(body, { status });
  };
  const pack = await makePack({ fetch, now, pause: 0, log: () => {} });
  return { pack, asked };
}

(async () => {
  const first = await run(good);
  assert.equal(first.pack.orbits, good[SOURCES.orbits]);
  assert(Object.values(first.pack.single).length > 0);
  assert(Object.values(first.pack.single).every((csv) => csv.startsWith(header)));
  assert.deepEqual(decode(encode(first.pack)), first.pack);

  const aged = (h) => encode({ ...first.pack, made: hoursAgo(h) });
  const recent = await run({ ...good, [PUBLISHED]: aged(1) });
  assert.equal(recent.pack, null);
  assert.deepEqual(recent.asked, [PUBLISHED], 'a recent file must cost CelesTrak nothing');

  assert((await run({ ...good, [PUBLISHED]: aged(3) })).pack);
  assert((await run({ ...good, [PUBLISHED]: 'damaged' })).pack);

  const refused = { ...good, [SOURCES.orbits]: [403, refusal] };
  assert.equal((await run({ ...refused, [PUBLISHED]: aged(3) })).pack, null);
  await assert.rejects(run({ ...refused, [PUBLISHED]: aged(13) }), /403/, 'a long silence must be noticed');
  await assert.rejects(run({ ...good, [SOURCES.orbits]: [503, 'Down'], [PUBLISHED]: aged(3) }), /503/);
  await assert.rejects(run({ ...good, [SOURCES.orbits]: good[SOURCES.orbits].slice(0, 200000) }), /expected/);

  const partly = { ...good, [SOURCES.satcat]: [500, 'Down'], [SOURCES.gcatObjects]: good[SOURCES.gcatObjects].slice(0, 90000) };
  const patched = await run({ ...partly, [PUBLISHED]: aged(3) });
  assert.equal(patched.pack.satcat, first.pack.satcat);
  assert.equal(patched.pack.gcatObjects, first.pack.gcatObjects);
  assert.equal((await run({ ...good, [SOURCES.satcat]: [500, 'Down'] })).pack.satcat, null);

  console.log('OK: the packed data holds up when sources are late, down or cut short');
})().catch((error) => { console.error(error); process.exit(1); });
