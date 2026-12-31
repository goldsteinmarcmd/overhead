# Overhead

Interactive globe of Earth-orbiting satellites — what they’re for, what they’ve done, and what it cost to put them there.

**Live site:** https://goldsteinmarcmd.github.io/overhead/

## What it shows

- ~17k tracked objects from [CelesTrak](https://celestrak.org) element sets, propagated with SGP4
- Filters by category, operator, and country
- Hand-researched dossiers (cost, purpose, results) for notable missions
- Purpose for nearly every object: UCS Satellite Database text for ~4.8k, GCAT for the rest (see below)
- Mass, maker and real size per satellite from GCAT
- Live **Currently over …** ground track on each profile (LEO fleets like Starlink; GEO shows longitude slot)
- Launch date / ops status from CelesTrak SATCAT; SatNOGS notes for ~1k smallsats; CEOS instruments for EO missions
- Satellites drawn ×2,500 so you can see them, in proportion to each other. Select one and zoom in, and they shrink to their actual size next to Earth. Extra → Enlarge turns the enlargement off, which leaves nearly all of them too small and faint to see from far away
- Optional last-known imagery via NASA GIBS for mapped sensors
- Address lookup (OpenStreetMap Nominatim) to see what’s overhead

## Purpose text we have

Most TLEs never say what a satellite does. Overhead fills that gap in layers:

| Layer | Coverage (2026-12-23) | What you get |
|--------|---------------------|--------------|
| Hand dossiers | 46 researched entries (~12k objects via constellation prefixes like Starlink) | Purpose, results, costs, timeline |
| UCS auto-purpose | **4,750** catalog objects (**1,361** with no hand dossier) | Purpose + detailed purpose + users + operator comments |
| GCAT | **16,908** of 16,981 objects, including everything launched since UCS stopped | Purpose category, sector, owner, maker, platform, mass, size |
| ESA eoPortal | ~65 satellites with a mission page link and blurb | Short mission narrative |
| NASA NSSDCA | 40 satellites with a link and description | Spacecraft archive page, linked only where the page really opens |
| Gunter’s Space Page | Citation links only when already listed in UCS | No body scrape |

[GCAT](https://planet4589.org/space/gcat/) is Jonathan McDowell's General Catalog of Artificial Space
Objects: updated most days, CC-BY 4.0, attribution required. Uncertain military or intelligence
guesses in it are left out, the same rule applied to UCS text.

**UCS purpose mix among matched objects** (December 2026 build; database as of 2023-05-01, and UCS has paused updates):

- Communications ~3,830
- Earth Observation ~520
- Technology Development / Demo ~160
- Navigation ~120
- Space / Earth science ~70
- Surveillance / other — remainder

Rough corpus size in `data/enrichment.json`: ~175k characters of purpose summaries, ~90k of UCS comments, plus ~35k of eoPortal and NSSDCA excerpts.

Three upstream quirks the build works around: UCS mistypes a few catalog numbers and operators reuse names, so a UCS row is only
joined to a satellite from the same era and launch; NSSDCA and eoPortal both answer 200 for pages that don't exist, so links are kept
only after reading the page; and CEOS missions are joined by NORAD number and launch date, not by name alone.

## Analytics (first-party, GDPR)

Optional consent-gated analytics on Google Cloud free tier (Cloud Run + BigQuery, `europe-west1`). Not Google Analytics ads products.

- Multi-project collector / dashboard: standalone local project
  `~/Documents/analyticsplatform`, deployed as Cloud Run service `terrytime`
  in project `overhead-analytics-260730`
- Site sends events only after **Accept** on the consent banner ([privacy.html](privacy.html))
- Redeploy collector: `../analyticsplatform/deploy.sh`
- Open dashboard: Cloud Run `/dashboard` URL + secret from Secret Manager:

```bash
gcloud secrets versions access latest --secret=dashboard-secret --project=overhead-analytics-260730
```

## Local development

```bash
python3 -m http.server 8877 --bind 127.0.0.1
# open http://127.0.0.1:8877/
```

Refresh catalog (optional):

```bash
./fetch.sh                                # CelesTrak element sets (CSV)
node scripts/build-gcat.js                # GCAT purpose, owner, mass, size
node build.js                             # catalog — run before the enrichment steps
node scripts/build-enrichment.js          # UCS purpose + narrative links
node scripts/build-satmeta.js             # SATCAT + SatNOGS + CEOS instruments
node scripts/build-downloads.js           # public CSV/JSON bundle in downloads/
```

Or all of it in one go: `./fetch.sh --all`.

**Why CSV and not TLE.** Catalog numbers passed 99999 in July 2026. The TLE format has no room for
them, so CelesTrak leaves those objects out of `FORMAT=tle` without an error. The pipeline reads CSV
and writes its own TLE lines with Alpha-5 ids (`A0000` = 100000) for the globe.

## Public downloads

[downloads.html](downloads.html) serves the catalog as flat files for people who want to analyse
it themselves. `node scripts/build-downloads.js` regenerates `downloads/` from the runtime data —
re-run it after `build.js` or the enrichment scripts, or the bundle goes stale against the site.

| File | What it is |
|------|------------|
| `satellites.csv` / `.json` | one row per tracked object: orbit, launch record, purpose text, dossier key |
| `tle.txt` / `tle.csv` | element sets (3LE and tabular) for SGP4 propagation |
| `dossiers.csv` / `.json` | the 46 hand-researched missions, costs flattened to numeric USD |
| `dossier_results.csv` | one row per dated outcome bullet |
| `dimensions.csv` | physical sizes for dossier spacecraft |
| `summary_by_*.csv` | counts by category, country, operator, orbit class |
| `manifest.json` | file list with rows/bytes — `downloads.html` renders this, so the page never goes stale |
| `overhead-data.zip` | all of the above (needs `zip` on PATH) |

Join keys: `norad_id` across the object tables, `dossier_key` (NORAD id as text, or a constellation
id like `starlink`) across the dossier tables.

## Data notes

- **Positions** — CelesTrak element sets + SGP4 (visualization-grade, not ops-grade)
- **Costs / purpose / results** — hand-curated dossiers; each figure has a confidence label
- **Auto purpose** — [UCS Satellite Database](https://www.ucs.org/resources/satellite-database) joined by NORAD (name fallback), as of 2023-05-01 (UCS paused updates)
- **Newer satellites** — purpose, owner, mass and size from [GCAT](https://planet4589.org/space/gcat/) (J. McDowell, CC-BY 4.0)
- **Mission notes** — ESA eoPortal + NASA NSSDCA links (and Gunter citation links when already listed in UCS); no Gunter body scrape
- No API keys required for the public site (Nominatim + GIBS are keyless public endpoints)
