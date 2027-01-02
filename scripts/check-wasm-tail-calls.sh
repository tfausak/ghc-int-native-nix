#!/usr/bin/env bash
# Verify that an installed wasm32-wasi GHC uses wasm tail calls: in its
# settings (so it emits them by default), in its prebuilt libraries, and in a
# program it linked. Reports every failure, then exits nonzero if any.
#
# Usage: check-wasm-tail-calls.sh LIBDIR PROGRAM.wasm
# LIBDIR is `wasm32-wasi-ghc --print-libdir`. Uses $OBJDUMP if set, else
# llvm-objdump. Shared by check-wasm-bindist.sh and the flake's check.
set -euo pipefail

libdir=$1
program=$2
objdump=${OBJDUMP:-llvm-objdump}
failed=

fail() { echo "FAIL: $*" >&2; failed=1; }
pass() { echo "ok: $*"; }

# Count return_call and return_call_indirect instructions.
count() {
  "$objdump" -d "$1" \
    | { grep -cE '[[:space:]]return_call(_indirect)?([[:space:]]|$)' || true; }
}

# GHC's native code generator looks for exactly this flag among the "C
# compiler flags" (doTailCall in compiler/GHC/CmmToAsm/Wasm.hs).
flags=$(grep -F '"C compiler flags"' "$libdir/settings" || true)
if grep -qE ', *"([^"]* )?-mtail-call( [^"]*)?"\)' <<< "$flags"; then
  pass "-mtail-call in the settings' C compiler flags"
else
  fail "-mtail-call missing from $libdir/settings: $flags"
fi

# Only the vanilla archives: way suffixes (_p, _debug, ...) follow an
# underscore, which versions and unit ID hashes do not contain.
for lib in rts ghc-internal base containers text; do
  archives=$(find -L "$libdir" -name "libHS$lib-[0-9]*.a" ! -name '*_*.a')
  if [[ -z "$archives" || "$archives" == *$'\n'* ]]; then
    fail "expected exactly one $lib archive, found: ${archives:-none}"
    continue
  fi
  n=$(count "$archives")
  if (( n > 0 )); then
    pass "$n return_call in $(basename "$archives")"
  else
    fail "no return_call in $(basename "$archives")"
  fi
done

n=$(count "$program")
if (( n > 0 )); then
  pass "$n return_call in $(basename "$program")"
else
  fail "no return_call in $(basename "$program")"
fi

[[ -z "$failed" ]]
