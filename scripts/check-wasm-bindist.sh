#!/usr/bin/env bash
# Install a wasm32-wasi GHC bindist the way ghc-wasm-meta's setup.sh does and
# verify it is integer-native with no GMP anywhere, and uses wasm tail calls.
#
# Usage: check-wasm-bindist.sh BINDIST.tar.xz GHC_WASM_META_DIR TEST_DIR
# Runs on x86_64-linux and aarch64-darwin. Needs curl, jq, unzip, unzstd, xz
# and perl on the host. Installs into $PREFIX (default: a fresh temp dir).
set -euo pipefail

bindist=$(realpath "$1")
meta=$(realpath "$2")
tests=$(realpath "$3")
PREFIX=${PREFIX:-$(mktemp -d)/.ghc-wasm}
work=$(mktemp -d)

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

# The --host setup.sh would use.
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) host=x86_64-linux ;;
  Darwin-arm64) host=aarch64-apple-darwin ;;
  *) fail "unsupported host $(uname -s)-$(uname -m)" ;;
esac

# 1. The bindist ships no GMP library or header.
if tar tJf "$bindist" | grep -E '(^|/)(lib)?gmp[^/]*\.(a|so|dylib|h)$'; then
  fail "bindist contains GMP files (listed above)"
fi
pass "no GMP files in bindist"

# 2. Tooling (wasi-sdk, libffi-wasm, wasmtime, ...) from ghc-wasm-meta, then
#    install the bindist exactly as setup.sh does, minus --with-intree-gmp and
#    plus -mtail-call (configure regenerates the settings, so the build's
#    flags do not carry over).
PREFIX="$PREFIX" SKIP_GHC=1 "$meta/setup.sh"
for var in CONF_CC_OPTS_STAGE1 CONF_CC_OPTS_STAGE2; do
  # shellcheck disable=SC1091
  defaults=$(set +u; . "$PREFIX/env" > /dev/null; printf '%s' "${!var}")
  [[ -n "$defaults" ]] || fail "$PREFIX/env sets no $var"
  export "$var=$defaults -mtail-call"
done
export CONFIGURE_ARGS="--host=$host --target=wasm32-wasi --with-system-libffi"
mkdir "$work/ghc"
tar xJf "$bindist" -C "$work/ghc" --no-same-owner --strip-components=1
(
  cd "$work/ghc"
  sh -c ". $PREFIX/env && ./configure \$CONFIGURE_ARGS --prefix=$PREFIX/wasm32-wasi-ghc && RelocatableBuild=YES exec make install"
)
{ grep -lrIF "$PREFIX" "$PREFIX/wasm32-wasi-ghc" || true; } | while IFS= read -r f; do
  PREFIX="$PREFIX" perl -pi -e 's/\Q$ENV{PREFIX}\E/\$topdir\/..\/../g' "$f"
done
"$PREFIX/wasm32-wasi-ghc/bin/wasm32-wasi-ghc-pkg" recache
# shellcheck disable=SC1091
. "$PREFIX/env"

wasm32-wasi-ghc --version
wasm32-wasi-ghc --info

# 3. Package database: the bignum implementation must not link GMP. Newer
#    GHCs implement it in ghc-internal, so check both packages.
for p in ghc-bignum ghc-internal; do
  extra=$(wasm32-wasi-ghc-pkg field "$p" extra-libraries --simple-output 2>/dev/null || true)
  echo "$p extra-libraries: '$extra'"
  [[ "$extra" != *gmp* ]] || fail "$p links gmp"
done
pass "ghc-bignum and ghc-internal have no gmp extra-libraries"

# 4. No GMP symbols in any installed library. The positive control proves nm
#    can read these archives at all, so an empty grep means something.
libdir=$(wasm32-wasi-ghc --print-libdir)
find "$libdir/.." \( -name '*.a' -o -name '*.o' \) -print0 \
  | xargs -0 "$NM" -A 2>/dev/null > "$work/symbols.txt" || true
grep -Eq '_integerAdd_(info|closure)' "$work/symbols.txt" \
  || fail "positive control: integerAdd not found; nm output is not trustworthy"
if grep -E '__gmp[nzq]_' "$work/symbols.txt" > "$work/matches.txt"; then
  head -20 "$work/matches.txt"
  fail "GMP symbols in installed libraries (first 20 above)"
fi
pass "no GMP symbols in $(wc -l < "$work/symbols.txt") symbol lines"

# 5. Compile and run an Integer program; it also reports the backend name.
mkdir "$work/test"
cp "$tests/Bignum.hs" "$work/test/"
(
  cd "$work/test"
  wasm32-wasi-ghc -O -package ghc-bignum Bignum.hs -o bignum.wasm
  wasmtime run bignum.wasm > out.txt
)
diff -u "$tests/Bignum.stdout" "$work/test/out.txt" || fail "program output differs"
pass "Integer program output matches (backend: $(head -1 "$work/test/out.txt"))"

if grep -a -q -E '__gmp[nzq]_' "$work/test/bignum.wasm"; then
  fail "GMP symbol names in linked bignum.wasm"
fi
pass "no GMP symbol names in linked bignum.wasm"

# 6. The settings, the prebuilt libraries and the program use tail calls.
"$(dirname "$0")/check-wasm-tail-calls.sh" "$libdir" "$work/test/bignum.wasm" \
  || fail "missing wasm tail calls (above)"

echo "ALL CHECKS PASSED"
