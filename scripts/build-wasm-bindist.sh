#!/usr/bin/env bash
# Build an integer-native wasm32-wasi GHC bindist inside GHC's own CI image,
# the same way upstream's wasm release job does.
#
# Run from the root of a GHC checkout, inside the image named by CI_IMAGE, with
# the variables printed by wasm-job-env.py plus GHC_WASM_META_BRANCH set.
# Writes "$BIN_DIST_NAME.tar.xz" and "phase-timings.tsv" to the checkout root.
set -euo pipefail

: "${BIN_DIST_NAME:?}" "${BIGNUM_BACKEND:?}" "${CROSS_TARGET:?}" "${GHC_WASM_META_BRANCH:?}"

if [[ "$BIGNUM_BACKEND" != native ]] || [[ " $CONFIGURE_ARGS " == *" --with-intree-gmp "* ]]; then
  echo "refusing to build: not configured for the native bignum backend" >&2
  exit 1
fi

id
sudo chown "$(id -u):$(id -g)" -R .

printf 'phase\tseconds\n' > phase-timings.tsv
phase() {
  local start end
  start=$(date +%s)
  .gitlab/ci.sh "$1"
  end=$(date +%s)
  printf '%s\t%s\n' "$1" "$((end - start))" >> phase-timings.tsv
}

phase setup
phase configure
phase build_hadrian

cat phase-timings.tsv
ls -l "$BIN_DIST_NAME.tar.xz"
