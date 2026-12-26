# Overhead — data downloads

Generated 2026-12-26 from the catalog behind
<https://goldsteinmarcmd.github.io/overhead/>.

TLE epoch: catalog built 2026-12-26. Positions in the site are
propagated from these elements — elements go stale, so re-download for current orbits.

## Files

| File | Rows | What it is |
|------|------|------------|
| `satellites.csv` | 17007 | Every tracked object, one row each |
| `satellites.json` | 17007 | satellites.csv as JSON objects |
| `tle.txt` | 17007 | Two-line element sets (3LE) |
| `tle.csv` | 17007 | The same elements as a table |
| `dossiers.csv` | 46 | Hand-researched missions, flattened |
| `dossiers.json` | 46 | The same dossiers with structure intact |
| `dossier_results.csv` | 136 | One row per dated outcome |
| `dimensions.csv` | 46 | Physical size of dossier spacecraft |
| `summary_by_category.csv` | 10 | Objects per category |
| `summary_by_country.csv` | 9 | Objects per owning country |
| `summary_by_operator.csv` | 887 | Objects per operator |
| `summary_by_orbit.csv` | 4 | Objects per orbit class |

## Start here

`satellites.csv` is the one table most questions need: 17007 tracked objects,
one row each, with orbit, launch record and purpose text already joined.

```python
import pandas as pd
sats = pd.read_csv("satellites.csv")
sats.groupby("country")["norad_id"].count().sort_values(ascending=False)
```

```sql
-- duckdb, no import step
SELECT category_label, count(*) FROM 'satellites.csv' GROUP BY 1 ORDER BY 2 DESC;
```

Join keys: `norad_id` links `satellites.csv`, `tle.csv`; `dossier_key` links
`satellites.csv`, `dossiers.csv`, `dossier_results.csv`, `dimensions.csv`.
A `dossier_key` is either a NORAD id as text or a constellation id such as `starlink`,
so one dossier can cover thousands of objects — `objects_matched` says how many.

## Coverage

- 17007 objects; 17007 with a launch date from the CelesTrak SATCAT (GCAT for satellites released from the ISS,
  which SATCAT dates to 1998)
- 16944 with a purpose: 4751 from the UCS Satellite Database (as of 2023-05-01),
  12193 from GCAT (as of 2026-12-24). `purpose_source` says which.
- 17002 with a mass, from GCAT. Many are estimates — check `mass_is_estimate`.
- 46 hand-researched dossiers covering 12170 objects, with 136 dated outcomes
- Dossiers for satellites that have since reentered stay in the dossier files with
  `objects_matched` = 0, because nothing in orbit matches them any more.

## Caveats worth reading before you publish anything

- **Positions are visualization-grade.** SGP4 on public elements: kilometres of error, worse
  for high-drag and recently manoeuvred objects. Not for conjunction or ops work.
- **Costs are not comparable line items.** Each figure carries a confidence label
  (`published`, `reported`, `estimated`, `undisclosed`) and then-year dollars are not
  inflation-adjusted. Read `cost_build_note` before quoting a number.
- **Constellation dossiers cover a whole fleet**, and their cost fields are not on one basis:
  most are a per-satellite unit cost (Starlink ~$800k each), a few are programme totals (QZSS).
  `cost_build_display` and `cost_build_note` say which. Joining `dossiers.csv` onto 17k rows
  and summing blindly produces a number that means nothing.
- **1266 objects have catalog numbers above 99999.** The TLE format only has room for five
  characters, so their element lines use Alpha-5 ids (`A1778` = 101778). Older SGP4 libraries may
  reject those. `norad_id` is always the plain number, so join on that.
- **Category, country and operator are Overhead's classification**, from name rules first and GCAT
  second — useful for filtering, not an authority. `owner` and `owner_state` are GCAT's own values.
  `object_type` and `ops_status` come from SATCAT.
- **UCS purpose text is frozen at 2023-05-01** (UCS paused updates) and is operator-reported.
  Operators that changed since then still show the old text.

## Sources and attribution

| Source | Used for | Terms |
|--------|----------|-------|
| [CelesTrak](https://celestrak.org) | TLEs, SATCAT launch dates and status | CelesTrak's own terms |
| [UCS Satellite Database](https://www.ucs.org/resources/satellite-database) | purpose, users, operator comments | UCS terms; attribution requested |
| [GCAT, J. McDowell](https://planet4589.org/space/gcat/) | purpose since 2023, sector, owner, maker, mass, size | CC BY 4.0 |
| [SatNOGS DB](https://db.satnogs.org) | smallsat descriptions | SatNOGS terms |
| [CEOS / ESA eoPortal](https://database.eohandbook.com) | EO instruments and applications | respective terms |
| [NASA NSSDCA](https://nssdc.gsfc.nasa.gov) | spacecraft archive links | public domain |
| Overhead dossiers | cost, purpose, results, dimensions | CC BY 4.0 |

Upstream data keeps its own terms — check each link before redistributing. The
hand-researched dossier text and the joins in these files are CC BY 4.0: credit
"Overhead (goldsteinmarcmd.github.io/overhead)".

Found an error? <https://github.com/goldsteinmarcmd/overhead/issues>
