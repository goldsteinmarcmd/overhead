# Overhead for iPhone

The website as a native, paid iPhone app. All its data ships inside it and works without a
connection. Newer data comes in two ways:

- **On its own**, when the app is opened or returned to. It gets new orbits and new
  satellites, at most once every 2 hours, and swaps them in without disturbing what is on
  screen. **Update data** in the app does the same on request and says how it went.
- **App updates**, which also bring new hand-researched missions, instruments and NASA notes.

## How updating works

1. Every 2 hours, `.github/workflows/app-data.yml` runs `tools/pack-data.js` on GitHub. It
   downloads the newest files from CelesTrak and GCAT, checks that the app can use them, and
   puts them in one 1.2 MB file on the
   [app-data release](https://github.com/goldsteinmarcmd/overhead/releases/tag/app-data).
2. The app downloads that file. A script inside the app, `update.js`, then rebuilds the
   catalog with the website's own rules (`scripts/lib`). It always starts from the catalog
   that came with the app, so errors cannot pile up.

`tools/build-app-data.js` packs `update.js`, and `tools/test-update.js` checks that it gives
the same catalog as a full build. The script ships with the app and only data is downloaded,
which is what Apple's guideline 2.5.2 asks for.

**Why not straight from CelesTrak?** It gives each internet address one copy per release and
blocks addresses that cause 50 errors in 2 hours. On some cellular networks many phones share
one address. This way CelesTrak has one visitor, however many people use the app.

**If the file is missing or over a day old**, the app asks CelesTrak and GCAT itself, at most
once every 2 hours. If that fails too, it keeps the data it has: quietly when the update was
automatic, with a message when someone tapped the button.

**Keep it running:**

- The workflow runs only from the `main` branch, and **the repository has to stay public**
  (or the file has to move, with a new address in `Overhead/Model/DataUpdate.swift`).
- GitHub emails you when a run fails. One failure is harmless: the next run is an hour later.
- GitHub switches schedules off after 60 days without activity in the repository. The
  workflow switches itself on again each time, which should prevent that but is not something
  GitHub promises. If it does stop, press Enable on the repository's Actions page.
- If the layout of the file changes, publish it under a new name, because people keep using
  old versions of the app.

Automatic updates are skipped in Low Data Mode. The tests run inside the app, so the scheme
in `project.yml` turns them off there.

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
   later. It may need a macOS update first. Xcode 26 leaves two parts out, so add them in
   Xcode > Settings > Components: iOS, and the Metal Toolchain, which compiles the globe.
   Every screen was checked in Apple's newer look with Xcode 26.3 on December 25, 2026.
2. **App Store Connect > Business.** Accept the Paid Apps agreement and add bank and tax
   details. A paid app cannot go on sale without them. Join the Small Business Program for
   a 15% commission instead of 30%.
3. **Create the app.** Bundle ID `com.marcgoldstein.overhead`, category Education, name
   "Overhead: Locate Satellites". Apple says whether the name is free only at this point. The
   name under the icon stays "Overhead".
4. **Price.** $5.00. The list first shows only common prices such as $4.99, so scroll to the
   end and click See Additional Prices. On the same page, Mac and Vision Pro are off, because
   the app has only been tested on iPhone.
5. **Privacy.** Choose "Data Not Collected". The policy is at
   https://goldsteinmarcmd.github.io/overhead/app-privacy.html.
6. **EU.** Apple asks whether you are a trader even if you do not sell there. Selling there as
   one shows your contact details on the listing, so leave the EU countries out to avoid that.
   Mainland China is left out too: Apple wants a security assessment and an AI declaration for it.
7. **Screenshots.** `store/screenshots/6.3-inch` has the size Apple requires (1206 × 2622), and
   `store/screenshots` the same four from the 6.9-inch iPhone, which are optional. Both are from
   iOS 26. Apple refuses PNGs with an alpha channel, which the simulator adds, so remove it if
   you retake them.
8. **Age rating.** 4+, with every answer No or None. "Guns or Other Weapons" counts references,
   and a few military missions mention missile warning. If a reviewer objects, change it to
   Infrequent, which makes the rating 9+.
9. Run `tools/update-data.sh --keep-version`, try the app on your own phone, then archive and send it in.

### Listing text

**Name** Overhead: Locate Satellites

**Subtitle** Understand what is above you

**Keywords** satellite,tracker,starlink,space station,iss,gps,orbit,hubble,nasa,astronomy,offline

**Description**

> About 17,000 satellites circle Earth. Overhead shows which ones are above you right now, who
> owns them, what they are for, and what many of them cost to make.
>
> WHAT'S ABOVE YOU
> Use your location or search for any place. Overhead lists the satellites above it, highest
> first, with which way to look and how far away each one is.
>
> WHO OWNS IT
> See the company, agency or country behind each satellite, from the Space Station's five space
> agencies to the thousands that belong to one company. Browse nearly 900 owners.
>
> WHAT IT'S FOR
> Internet, navigation, weather, science, defense. Open any satellite to read its purpose, along
> with its orbit, age and size.
>
> WHAT IT COST
> For 46 missions, from Hubble to Starlink, see what they cost to build and launch, and what they
> have achieved. They cover about 12,000 of the satellites. Each cost is marked as published,
> reported, estimated or undisclosed, and the sources are listed.
>
> Everything is stored on your phone and works without a connection. No ads, no account, no tracking.
>
> Opening the app brings the latest orbits and newly launched satellites. Positions
> are predicted from the orbits on your phone, and drift within weeks for low satellites.

**Promotional text** (up to 170 characters, shown above the description, and can be changed at any
time without a review)

> Which satellites are above you right now? See who owns them, what they are for, and what many of
> them cost to make.

**Notes for the reviewer** are in `store/app-review-notes.txt`, which answers the seven questions
Apple asked when it turned down build 4 on December 26, 2026 ("Guideline 2.1 - Information
Needed"). Apple wants them in the Notes field of every submission, which holds 4,000 bytes, along
with a screen recording made on a real iPhone with the latest iOS. Convert the recording to MP4,
because .mov does not seem to be accepted there. Update both when the app changes.

### Privacy policy

https://goldsteinmarcmd.github.io/overhead/app-privacy.html, from `app-privacy.html` in this
repository. About links to it. Change it, and the date on it, whenever the app starts using
or sending something new.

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

The globe's pictures are both NASA's, credited in the About tab. NASA allows commercial use of its
pictures if it is credited and the app does not suggest that NASA endorses it.

- `earth-day.jpg` is from the Blue Marble collection. It came by way of three-globe's examples,
  whose author names the source in three-globe issue 125.
- `earth-night.jpg` is NASA's Night Lights 2012 map, the 3600 x 1800 file unchanged
  (`dnb_land_ocean_ice.2012.3600x1800.jpg`, from
  https://science.nasa.gov/earth/earth-observatory/night-lights-2012-map-79765/).
  It replaced one of unknown origin on December 25, 2026. The icon is drawn from both pictures.

## Code

`project.yml` generates `Overhead.xcodeproj`; run `xcodegen generate` after changing it or adding files.

- `Overhead/Orbit` works out positions (SGP4, checked against the website's satellite.js)
- `Overhead/Globe` draws the globe with Metal. Satellites are drawn 2,500 times bigger than
  they are, in proportion to each other. `Approach` brings the camera right up to one, and shrinks them
  to their actual size on the way. One narrower than a pixel lights only part of it
- `Overhead/Model` loads the data and holds the app's state
- `Overhead/Views` has the screens
- `tools/make-icon.py` draws the icon
