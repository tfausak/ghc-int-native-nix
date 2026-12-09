#!/usr/bin/env bash
# Install an aarch64-darwin GHC bindist the way a user without Nix would
# (./configure && make install, with the system's Xcode toolchain) and verify
# it is integer-native, has no GMP anywhere, and links executables that load
# only system libraries.
#
# Usage: check-darwin-bindist.sh BINDIST.tar.xz TEST_DIR
# Installs into $PREFIX (default: a fresh temp dir).
set -euo pipefail

bindist=$(realpath "$1")
tests=$(realpath "$2")
PREFIX=${PREFIX:-$(mktemp -d)/ghc}
work=$(mktemp -d)

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "ok: $*"; }

[[ "$(uname -s)-$(uname -m)" == Darwin-arm64 ]] || fail "run this on aarch64-darwin"

# Keep Nix and Homebrew out of the toolchain, as on a machine without them.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
unset CC CXX LD AR NM RANLIB NIX_CFLAGS_COMPILE NIX_LDFLAGS DYLD_LIBRARY_PATH

# 1. The bindist ships no GMP library or header.
if tar tJf "$bindist" | grep -E '(^|/)(lib)?gmp[^/]*\.(a|so|dylib|h)$'; then
  fail "bindist contains GMP files (listed above)"
fi
pass "no GMP files in bindist"

# 2. Install it.
mkdir "$work/ghc"
tar xJf "$bindist" -C "$work/ghc" --no-same-owner --strip-components=1
(
  cd "$work/ghc"
  ./configure --prefix="$PREFIX"
  make install
)
export PATH="$PREFIX/bin:$PATH"
ghc --version
ghc --info

# 3. Nothing installed refers to the Nix store the build's toolchain came from.
if grep -rl /nix/store "$PREFIX" > "$work/matches.txt"; then
  head -20 "$work/matches.txt"
  fail "installed files refer to /nix/store (first 20 above)"
fi
pass "no /nix/store references in the installation"

# 4. Package database: the bignum implementation must not link GMP. Newer
#    GHCs implement it in ghc-internal, so check both packages.
for p in ghc-bignum ghc-internal; do
  extra=$(ghc-pkg field "$p" extra-libraries --simple-output 2>/dev/null || true)
  echo "$p extra-libraries: '$extra'"
  [[ "$extra" != *gmp* ]] || fail "$p links gmp"
done
pass "ghc-bignum and ghc-internal have no gmp extra-libraries"

# 5. No GMP symbols in any installed library. The positive control proves nm
#    can read these archives at all, so an empty grep means something.
libdir=$(ghc --print-libdir)
find "$libdir/.." \( -name '*.a' -o -name '*.o' -o -name '*.dylib' \) -print0 \
  | xargs -0 nm -A 2>/dev/null > "$work/symbols.txt" || true
grep -Eq '_integerAdd_(info|closure)' "$work/symbols.txt" \
  || fail "positive control: integerAdd not found; nm output is not trustworthy"
if grep -E '__gmp[nzq]_' "$work/symbols.txt" > "$work/matches.txt"; then
  head -20 "$work/matches.txt"
  fail "GMP symbols in installed libraries (first 20 above)"
fi
pass "no GMP symbols in $(wc -l < "$work/symbols.txt") symbol lines"

# 6. Compile and run an Integer program; it also reports the backend name.
mkdir "$work/test"
cp "$tests/Bignum.hs" "$work/test/"
(
  cd "$work/test"
  ghc -O -package ghc-bignum Bignum.hs -o bignum
  ./bignum > out.txt
)
diff -u "$tests/Bignum.stdout" "$work/test/out.txt" || fail "program output differs"
pass "Integer program output matches (backend: $(head -1 "$work/test/out.txt"))"

nm "$work/test/bignum" > "$work/bignum-symbols.txt"
if grep -E '__gmp[nzq]_' "$work/bignum-symbols.txt" > "$work/matches.txt"; then
  head -20 "$work/matches.txt"
  fail "GMP symbols in linked bignum"
fi
pass "no GMP symbols in linked bignum"

# 7. The program loads only libraries that ship with macOS.
otool -L "$work/test/bignum"
if otool -L "$work/test/bignum" | tail -n +2 | grep -v -E '^[[:space:]]+/usr/lib/'; then
  fail "bignum loads libraries outside /usr/lib (above)"
fi
pass "bignum loads only /usr/lib libraries"

echo "ALL CHECKS PASSED"
