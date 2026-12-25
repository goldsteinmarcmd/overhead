#!/usr/bin/env bash
# Puts new satellite data into the app, ready for an App Store update.
#
#   ios/tools/update-data.sh                 download, rebuild, test, 1.0 -> 1.1
#   ios/tools/update-data.sh --keep-version  same, but stay on this version (for
#                                            refreshing before a version goes out)
#   ios/tools/update-data.sh --version 2.0   same, but choose the version
#   ios/tools/update-data.sh --skip-fetch    use the data already in ../data
#
# The build number goes up every time, because App Store Connect refuses repeats.
# Version numbers change only after the tests pass. Nothing is committed or uploaded.
set -euo pipefail
cd "$(dirname "$0")/.."

fetch=1 version=next
while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-fetch) fetch=0 ;;
    --keep-version) version=keep ;;
    --version)
      version="${2:-}"; shift
      [[ "$version" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || { echo "--version needs a number like 1.2" >&2; exit 1; } ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

for tool in node xcodegen xcodebuild; do
  command -v "$tool" >/dev/null || { echo "$tool is not installed" >&2; exit 1; }
done

data=Overhead/Resources/Data/catalog.json
before=$(mktemp -d)
trap 'rm -rf "$before"' EXIT
cp "$data" "$before/catalog.json"

if [[ $fetch == 1 ]]; then
  echo "== Downloading (this also refreshes the website's data files)"
  ../fetch.sh --all
fi

echo "== Building the app's data"
node tools/build-app-data.js

echo "== Testing"
node tools/test-update.js
node tools/test-pack.js
xcodegen generate --quiet
phone=$(xcrun simctl list devices available -j | node -e '
  const all = JSON.parse(require("fs").readFileSync(0, "utf8")).devices;
  const phones = Object.entries(all)
    .filter(([runtime]) => runtime.includes("iOS"))
    .sort(([a], [b]) => b.localeCompare(a, undefined, { numeric: true }))
    .flatMap(([, devices]) => devices.filter((d) => d.name.startsWith("iPhone")));
  console.log((phones.find((d) => d.state === "Booted") || phones[0] || {}).udid || "");')
[[ -n "$phone" ]] || { echo "No iPhone simulator found. Add one in Xcode > Settings > Components." >&2; exit 1; }
log="$before/test.log"
if ! xcodebuild test -project Overhead.xcodeproj -scheme Overhead -destination "id=$phone" \
    CODE_SIGNING_ALLOWED=NO > "$log" 2>&1; then
  grep -E "error:|failed" "$log" | sort -u | head -20 >&2
  echo "Tests failed, so the version was not changed." >&2
  exit 1
fi
grep -E "Executed [0-9]+ tests" "$log" | tail -1

setting() { sed -nE "s/^ +$1: \"([^\"]+)\"$/\1/p" project.yml; }
old=$(setting MARKETING_VERSION)
build=$(( $(setting CURRENT_PROJECT_VERSION) + 1 ))
case "$version" in
  keep) version=$old ;;
  next) IFS=. read -r major minor _ <<< "$old"; version="$major.$(( minor + 1 ))" ;;
esac
sed -i '' -E \
  -e "s/^( +MARKETING_VERSION: )\"[^\"]+\"$/\1\"$version\"/" \
  -e "s/^( +CURRENT_PROJECT_VERSION: )\"[^\"]+\"$/\1\"$build\"/" project.yml
xcodegen generate --quiet

node - "$before/catalog.json" "$data" "$version" "$build" <<'JS'
const [, , oldFile, newFile, version, build] = process.argv;
const [a, b] = [oldFile, newFile].map((f) => JSON.parse(require('fs').readFileSync(f, 'utf8')));
const had = new Set(a.satellites.norad), has = new Set(b.satellites.norad);
const added = b.satellites.norad.filter((n) => !had.has(n)).length;
const gone = a.satellites.norad.filter((n) => !has.has(n)).length;
const day = (iso) => new Date(iso).toLocaleDateString('en-US', { dateStyle: 'long' });
console.log(`
Version ${version} (build ${build}) is ready.
  Satellites  ${a.count.toLocaleString()} -> ${b.count.toLocaleString()}  (${added} new, ${gone} gone)
  Orbits      ${day(a.orbitsAsOf)} -> ${day(b.orbitsAsOf)}

"What's New" text for the App Store:
  Orbits updated to ${day(b.orbitsAsOf)}, for ${b.count.toLocaleString()} satellites${added ? `, ${added.toLocaleString()} of them new` : ''}.

Next: open Overhead.xcodeproj, then Product > Archive > Distribute App.`);
JS
