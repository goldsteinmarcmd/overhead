# Overhead for iPhone

The website as a native, paid iPhone app. All its data ships inside it and works without a
connection. Newer data comes in two ways:

- **On its own**, when the app is opened or returned to. It gets new orbits and new
  satellites straight from the sources, at most once every 2 hours, and swaps them in
  without disturbing what is on screen. **Update data** in the app does the same on request
  and says how it went.
- **App updates**, which also bring new hand-researched missions, instruments and NASA notes.

## How updating works

The app downloads these files, about 2 MB in all:

| File | For | Without it |
| --- | --- | --- |
| CelesTrak `gp.php?GROUP=active` | Orbits and names | The update stops and nothing changes |
| CelesTrak `satcat/records.php?GROUP=active` | Owner, launch, status | The update goes on, and says so |
| GCAT `satcat100k.tsv`, `psatcat100k.tsv` | Purpose, maker, size of satellites catalogued since July 2026 | The same |
| CelesTrak `gp.php?CATNR=…` | The few satellites not on the active list, such as Vanguard 1 | Their last orbit stays |

A script inside the app, `update.js`, then rebuilds the catalog with the website's own rules
(`scripts/lib`). `tools/build-app-data.js` packs it, and `tools/test-update.js` checks that it
gives the same catalog as a full build. It always starts from the catalog in the app, so
errors cannot pile up. The script ships with the app and only data is downloaded, which is
what Apple's guideline 2.5.2 asks for.

Automatic updates fail quietly, leaving the data as it was, and are skipped in Low Data
Mode. The tests run inside the app, so the scheme in `project.yml` turns them off there.

**CelesTrak's limits.** New orbits come out every 2 hours, and each internet address gets
one copy per release. An address that causes 50 errors in 2 hours, refusals included, is
blocked. On some cellular networks many phones share one address, so with enough customers
some would get no updates, and could get their network blocked. To keep that rare, a phone
asks once per release whatever the answer, and waits 15 minutes after a server error.

**Before there are many customers, serve the files from your own website**: download them
there every 2 hours, and change the addresses in `Overhead/Model/DataUpdate.swift`. That is
one visitor for CelesTrak instead of one per phone. It also means that if CelesTrak or GCAT
moves a file, you can fix it without an app update.

## Putting new data in an app update

```bash
ios/tools/update-data.sh
```

It downloads fresh data (`fetch.sh --all`, which refreshes the website's files too),
rebuilds the app's data, runs the tests, moves the version from 1.0 to 1.1, and prints
"What's New" text for the App Store. Then, in Xcode: Product > Archive > Distribute App.

- `--keep-version` refreshes the data without starting a new version. Use it just before
  sending in 1.0.
- `--skip-fetch` uses the files already in `data/`.
- `--version 2.0` sets the version yourself.

It stops if the catalog shrank by more than 10% or got older, which means a download failed.

**How often.** Orbits age; the rest of the data does not. The app starts warning people at
14 days and says positions may be far off at 45 days (`Overhead/Model/DataAge.swift`).
Predicting December 2026 from July 2026 orbits put a typical low satellite about 5,000 km
from its real position, and GPS satellites about 90 km. The app now
updates itself, so an app update every few months is enough, or whenever there are new missions.

New hand-researched missions go in `data/curated.json`, as for the website.

## First release

1. **Update Xcode.** Since April 28, 2026, Apple accepts only apps built with Xcode 26 or
   later. That may need a macOS update first. Then look through every screen: apps built
   with it get Apple's newer look for bars and buttons, which this app has not been seen in.
2. **App Store Connect > Business.** Accept the Paid Apps agreement and add bank and tax
   details. A paid app cannot go on sale without them. Join the Small Business Program for
   a 15% commission instead of 30%.
3. **Create the app.** Bundle ID `com.marcgoldstein.overhead`, category Education. The name
   must be unique on the App Store; if "Overhead" is taken, the name under the icon can
   still be "Overhead".
4. **Price.** $4.99, or the closest to $5 on the list.
5. **Privacy.** Choose "Data Not Collected". Put the policy below on a web page and give its address.
6. **EU.** Selling there means declaring yourself a trader, which shows your contact details
   on the listing. Otherwise leave the EU countries out.
7. **Screenshots.** `store/screenshots` has a set from the 6.9-inch iPhone. Retake them after step 1.
8. Run `tools/update-data.sh --keep-version`, try the app on your own phone, then archive and send it in.

### Listing text

**Subtitle** See what satellites are for

**Keywords** satellite,tracker,starlink,space station,iss,gps,orbit,hubble,nasa,astronomy,offline

**Description**

> Almost 17,000 satellites circle Earth. Overhead shows where they are and what they are for.
>
> Turn the globe and tap any dot to see its purpose, owner, orbit, age and size. For 46
> missions, from Hubble to Starlink, read what they have achieved and what they cost, with sources.
>
> Choose a place to list every satellite above it right now, and which way to look.
>
> Everything is stored on your phone and works without a connection. No ads, no account, no tracking.
>
> Opening the app brings the latest orbits and newly launched satellites. Positions
> are predicted from the orbits on your phone, and drift within weeks for low satellites.

**Notes for the reviewer**

> No account needed. All data is bundled, so the app works in airplane mode. Two things need a
> connection: address search, which uses Apple Maps, and newer data. When opened, at most once
> every 2 hours, or on tapping Update data, the app downloads about 2 MB of public data files (CSV and TSV) from celestrak.org and planet4589.org. No code is
> downloaded. CelesTrak gives each internet address one copy every 2 hours, so a second try
> from the same network may say so. Data sources and licences are in the About tab.

### Privacy policy

> Overhead collects no data. It has no accounts, ads or analytics. If you allow location
> access, your approximate location is used on your phone to list the satellites above you
> and is not sent to us. The place you choose is saved only on your phone. If you search for an
> address, Apple Maps handles the search under Apple's privacy policy. When you open the app
> or tap Update data, your phone downloads public files from celestrak.org and planet4589.org, which see your
> internet address as any website does. Nothing about you is sent. Links to sources open in
> your browser.

Add a way to contact you.

## What may go in the data

The app is sold, so `tools/build-app-data.js` leaves out three of the website's sources:

| Source | Why |
| --- | --- |
| ESA eoPortal text | Its terms allow non-commercial use only |
| SatNOGS text | CC BY-SA, which asks for anything built on it to be shared alike |
| UCS database text | No licence stated |

A test fails if any of them gets in. GCAT covers nearly all the same satellites: only 10 lose their purpose line.
GCAT and CEOS are CC BY 4.0, credited in the About tab. CelesTrak and NASA NSSDCA state no
licence. CelesTrak describes its data as freely available to all users, but it is worth
asking them about a paid app.

## Code

`project.yml` generates `Overhead.xcodeproj`; run `xcodegen generate` after changing it or adding files.

- `Overhead/Orbit` works out positions (SGP4, checked against the website's satellite.js)
- `Overhead/Globe` draws the globe with Metal
- `Overhead/Model` loads the data and holds the app's state
- `Overhead/Views` has the screens
- `tools/make-icon.py` draws the icon
