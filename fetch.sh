#!/usr/bin/env bash
# Refresh CelesTrak GP element sets into data/raw-gp-*.csv
# Usage: ./fetch.sh [--gcat] [--enrichment] [--satmeta] [--downloads]
#   --gcat        rebuild data/gcat.json (purpose, owner, mass, size from GCAT)
#   --enrichment  rebuild data/enrichment.json from UCS (+ narrative links)
#   --satmeta     rebuild data/satmeta.json (SATCAT + SatNOGS + CEOS instruments)
#   --downloads   rebuild downloads/ (public CSV/JSON bundle) after the data files
#   --all         everything above, with build.js run in between
set -euo pipefail
cd "$(dirname "$0")"
DATA=data
# CSV, not TLE: CelesTrak leaves catalog numbers above 99999 out of FORMAT=tle,
# which is every satellite catalogued since July 2026.
BASE='https://celestrak.org/NORAD/elements/gp.php'
UA="${OVERHEAD_UA:-OverheadSatCatalog/1.0 (+https://github.com/goldsteinmarcmd/overhead; research use)}"

WANT_GCAT=0
WANT_BUILD=0
WANT_ENRICHMENT=0
WANT_SATMETA=0
WANT_DOWNLOADS=0
for arg in "$@"; do
  case "$arg" in
    --gcat) WANT_GCAT=1 ;;
    --all) WANT_GCAT=1; WANT_BUILD=1; WANT_ENRICHMENT=1; WANT_SATMETA=1; WANT_DOWNLOADS=1 ;;
    --enrichment) WANT_ENRICHMENT=1 ;;
    --excerpts) ;; # accepted for old commands; excerpts now always come along
    --satmeta) WANT_SATMETA=1 ;;
    --downloads) WANT_DOWNLOADS=1 ;;
    *) echo "Unknown flag: $arg" >&2; exit 1 ;;
  esac
done

# Not named GROUPS: bash reserves that name for the caller's group ids, so the
# assignment is silently ignored and the loop fetches GROUP=<gid> nonsense.
CELESTRAK_GROUPS=(
  active
  stations
  starlink
  oneweb
  iridium-NEXT
  gps-ops
  glo-ops
  galileo
  beidou
  geo
  intelsat
  ses
  weather
  goes
  resource
  science
  planet
  spire
  military
)

# Objects worth showing that are not in the active list: dossier subjects that
# have stopped working but are still in orbit, plus a few dead landmarks.
EXTRA_CATNR=(
  5       # Vanguard 1
  25867   # Chandra
  25994   # Terra
  26620   # SAC-C
  27540   # INTEGRAL
  29108   # CALIPSO
  43476   # GRACE-FO 1
  43477   # GRACE-FO 2
)

mkdir -p "$DATA"

# fetch_gp <query> <out>. CelesTrak answers 403 when the data has not changed
# since your last download (it updates every 2 hours); then the copy we have is
# current. An existing file is only ever replaced by a valid CSV.
fetch_gp() {
  local query="$1" out="$2" tmp="$2.part" code
  code=$(curl -sSL --retry 3 --retry-delay 2 --max-time 180 -A "$UA" \
    -w '%{http_code}' "${BASE}?${query}&FORMAT=csv" -o "$tmp")
  if [[ "$code" == 200 ]] && head -1 "$tmp" | grep -q '^OBJECT_NAME,OBJECT_ID,EPOCH'; then
    mv "$tmp" "$out"
  elif [[ "$code" == 403 && -s "$out" ]] && grep -q 'has not updated' "$tmp"; then
    echo "    already current"
    rm -f "$tmp"
  else
    echo "    FAILED (HTTP $code): $(head -c 160 "$tmp" | tr '\n' ' ')" >&2
    rm -f "$tmp"
    return 1
  fi
}

echo "Fetching ${#CELESTRAK_GROUPS[@]} CelesTrak GP groups…"
for g in "${CELESTRAK_GROUPS[@]}"; do
  out="$DATA/raw-gp-${g}.csv"
  echo "  $g → $out"
  fetch_gp "GROUP=${g}" "$out"
  # Be polite to CelesTrak
  sleep 0.4
done

echo "Fetching ${#EXTRA_CATNR[@]} extra objects…"
extra="$DATA/raw-gp-extra.csv"
: > "$extra.new"
for n in "${EXTRA_CATNR[@]}"; do
  one="$DATA/.extra-$n.csv"
  if fetch_gp "CATNR=${n}" "$one"; then
    if [[ ! -s "$extra.new" ]]; then head -1 "$one" > "$extra.new"; fi
    tail -n +2 "$one" >> "$extra.new"
  elif [[ -s "$extra" ]] && grep -Eq "^([^,]*,){11}$n," "$extra"; then
    # Column 12 is NORAD_CAT_ID. Keep what we had rather than lose the object.
    echo "    keeping previous elements for $n" >&2
    if [[ ! -s "$extra.new" ]]; then head -1 "$extra" > "$extra.new"; fi
    grep -E "^([^,]*,){11}$n," "$extra" >> "$extra.new"
  else
    echo "    $n has no elements — if it reentered, remove it from EXTRA_CATNR" >&2
  fi
  rm -f "$one"
  sleep 0.4
done
mv "$extra.new" "$extra"

if [[ "$WANT_GCAT" -eq 1 ]]; then
  echo "Building GCAT purpose / owner / mass…"
  arch -arm64 node scripts/build-gcat.js
fi

if [[ "$WANT_BUILD" -eq 1 ]]; then
  arch -arm64 node build.js
else
  echo "Done elements. Run: node build.js"
fi

if [[ "$WANT_ENRICHMENT" -eq 1 ]]; then
  echo "Building enrichment (UCS + narrative links)…"
  # Filters on catalog.json, so run build.js first to cover new objects.
  arch -arm64 node scripts/build-enrichment.js
fi

if [[ "$WANT_SATMETA" -eq 1 ]]; then
  echo "Building SATCAT / SatNOGS / CEOS satmeta…"
  arch -arm64 node scripts/build-satmeta.js
fi

if [[ "$WANT_DOWNLOADS" -eq 1 ]]; then
  echo "Building public download bundle…"
  arch -arm64 node scripts/build-downloads.js
fi
