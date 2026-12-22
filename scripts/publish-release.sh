#!/usr/bin/env bash
# Publish checked bindists of one artifact as one GitHub release and record
# them in sources.json (in the working tree; committing is the caller's job).
#
# Usage: publish-release.sh ARTIFACTS_DIR ARTIFACT
# ARTIFACT is the sources.json key prefix, e.g. wasm32-wasi-ghc-native or
# ghc-darwin-native. ARTIFACTS_DIR holds one directory per system, each with
# build-info.json and the bindist it names. Needs gh, jq, openssl; GH_TOKEN and GITHUB_REPOSITORY
# set. Writes tag=... and series=... to $GITHUB_OUTPUT if set.
set -euo pipefail

fail() { echo "FAIL: $*" >&2; exit 1; }

dir=$1
artifact=$2
case "$artifact" in
  wasm32-wasi-ghc-native) what="wasm32-wasi GHC" ;;
  ghc-darwin-native) what="macOS GHC" ;;
  *) fail "unknown artifact $artifact" ;;
esac
assets=$(mktemp -d)
mapfile -t infos < <(find "$dir" -name build-info.json | sort)
(( ${#infos[@]} > 0 )) || fail "no build-info.json under $dir"

version=
for info in "${infos[@]}"; do
  subdir=$(jq -r .ghcSubdir "$info")
  [[ "$subdir" =~ ^ghc-([0-9][0-9.]*[0-9])- ]] || fail "no version in bindist directory $subdir"
  v=${BASH_REMATCH[1]}
  [[ -z "$version" || "$version" == "$v" ]] || fail "mixed versions: $version vs $v"
  version=$v
done
base=$(cut -d. -f1-3 <<< "$version")
series=$(cut -d. -f1-2 <<< "$version")
tag="${artifact%-native}-$base-native-$(date -u +%Y%m%d)"
key="$artifact-$series"
url_base="https://github.com/$GITHUB_REPOSITORY/releases/download/$tag"

if gh release view "$tag" > /dev/null 2>&1; then
  fail "release $tag already exists; releases are immutable, try again tomorrow or delete it"
fi

notes=$(mktemp)
{
  echo "Integer-native (no GMP) $what \`$version\`."
  echo
  echo "| System | Asset | GHC commit | ghc-wasm-meta commit | Hash |"
  echo "|---|---|---|---|---|"
} > "$notes"

for info in "${infos[@]}"; do
  system=$(jq -r .system "$info")
  name=$(jq -r .bin_dist_name "$info")
  want=$(jq -r .sriHash "$info")
  asset="$key-$system.tar.xz"
  cp "$(dirname "$info")/$name.tar.xz" "$assets/$asset"
  got="sha256-$(openssl dgst -sha256 -binary "$assets/$asset" | base64)"
  [[ "$got" == "$want" ]] || fail "$asset hash $got does not match build-info $want"
  jq --arg asset "$asset" '. + {asset: $asset}' "$info" > "$assets/$asset.build-info.json"

  jq -S \
    --arg key "$key" --arg system "$system" \
    --arg url "$url_base/$asset" --arg hash "$want" \
    --arg version "$version" --arg subdir "$(jq -r .ghcSubdir "$info")" \
    --arg release "$tag" \
    --arg ghc "$(jq -r .ghc_commit "$info")" \
    --arg ghc_release "$(jq -r '.ghc_release_commit // ""' "$info")" \
    --arg meta "$(jq -r '.ghc_wasm_meta_commit // ""' "$info")" \
    '.[$key][$system] = ({url: $url, hash: $hash, version: $version,
       ghcSubdir: $subdir, release: $release, ghcCommit: $ghc}
       + if $ghc_release == "" then {} else {ghcReleaseCommit: $ghc_release} end
       + if $meta == "" then {} else {ghcWasmMetaCommit: $meta} end)' \
    sources.json > sources.json.new
  mv sources.json.new sources.json

  echo "| $system | \`$asset\` | $(jq -r '"`\(.ghc_commit)`" + if (.ghc_release_commit // "") == "" then "" else " + `\(.ghc_release_commit)`" end' "$info") | \`$(jq -r '.ghc_wasm_meta_commit // "-"' "$info")\` | \`$want\` |" >> "$notes"
done

{
  echo
  echo "Built by ${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/${GITHUB_RUN_ID:-unknown}."
  echo "Each bindist passed its scripts/check-*-bindist.sh before upload."
} >> "$notes"

gh release create "$tag" \
  --title "$tag" \
  --notes-file "$notes" \
  ${GITHUB_SHA:+--target "$GITHUB_SHA"} \
  "$assets"/*

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  echo "tag=$tag" >> "$GITHUB_OUTPUT"
  echo "series=$series" >> "$GITHUB_OUTPUT"
fi
echo "published $tag"
