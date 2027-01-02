#!/usr/bin/env bash
# Build an integer-native GHC bindist (for wasm, one that also uses wasm tail
# calls) the same way upstream's release job does: inside GHC's CI image on Linux, on the host on Darwin (where ci.sh
# takes its toolchain from Nix).
#
# Run from the root of a GHC checkout with the variables printed by
# job-env.py set, plus GHC_WASM_META_BRANCH for wasm. Arguments: the
# PRE_SCRIPT written by job-env.py and, for wasm on Darwin, a ghc-wasm-meta
# checkout. Writes "$BIN_DIST_NAME.tar.xz" and "phase-timings.tsv" to the
# checkout root.
set -euo pipefail

pre_script=$1
meta_dir=${2:-}

: "${BIN_DIST_NAME:?}" "${BIGNUM_BACKEND:?}"
wasm=
if [[ "${CROSS_TARGET:-}" == wasm32-wasi* ]]; then
  wasm=1
  : "${GHC_WASM_META_BRANCH:?}"
fi

fail() { echo "FAIL: $*" >&2; exit 1; }

if [[ "$BIGNUM_BACKEND" != native ]] || [[ " $CONFIGURE_ARGS " == *" --with-intree-gmp "* ]]; then
  fail "not configured for the native bignum backend"
fi

id
echo "--- job pre-script:"
cat "$pre_script"
bash -euo pipefail "$pre_script"

if [[ -n "$wasm" && "$(uname)" == Darwin ]]; then
  # On Darwin, ci.sh discards the job's CONFIGURE_ARGS and takes the default
  # from ghc-wasm-meta's env file, which includes --with-intree-gmp. Install
  # that env where ci.sh looks for it (so ci.sh skips its own copy), pinned
  # to GHC_WASM_META_BRANCH, and drop the flag.
  : "${CI_JOB_ID:?}"
  [[ -n "$meta_dir" ]] || fail "Darwin needs a ghc-wasm-meta checkout argument"
  prefix=/tmp/ghc-wasm-ci-$CI_JOB_ID/.ghc-wasm
  PREFIX=$prefix SKIP_GHC=1 "$meta_dir/setup.sh"
  perl -pi -e 's/ --with-intree-gmp//g' "$prefix/env"
  if grep -q with-intree-gmp "$prefix/env"; then
    fail "could not remove --with-intree-gmp from $prefix/env"
  fi
fi

printf 'phase\tseconds\n' > phase-timings.tsv
phase() {
  local start end
  start=$(date +%s)
  .gitlab/ci.sh "$1"
  end=$(date +%s)
  printf '%s\t%s\n' "$1" "$((end - start))" >> phase-timings.tsv
}

phase setup

if [[ -n "$wasm" ]]; then
  # Build with wasm tail calls: GHC's wasm backend emits them only if
  # -mtail-call is among the C compiler flags given to configure. ci.sh
  # sources ghc-wasm-meta's env file, which keeps these variables if they are
  # set and otherwise applies its own defaults, so export those defaults plus
  # the flag. Read them only now: on Linux, `ci.sh setup` replaces the env
  # file in the CI image with the one from GHC_WASM_META_BRANCH.
  case "$(uname)" in
    Linux) env_file=/home/ghc/.ghc-wasm/env ;;
    Darwin) env_file=$prefix/env ;;
  esac
  grep -E 'CONF_CC_OPTS_STAGE[12]=' "$env_file"
  for var in CONF_CC_OPTS_STAGE1 CONF_CC_OPTS_STAGE2; do
    # shellcheck disable=SC1090
    defaults=$(set +u; . "$env_file" > /dev/null; printf '%s' "${!var}")
    [[ -n "$defaults" ]] || fail "$env_file sets no $var"
    export "$var=$defaults -mtail-call"
    echo "$var=${!var}"
  done
fi

phase configure
grep -E '^(intree-gmp|bignum)' hadrian/cfg/system.config || true
grep -Eq '^intree-gmp *= *NO$' hadrian/cfg/system.config \
  || fail "configure enabled in-tree GMP"
if [[ -n "$wasm" ]]; then
  # hadrian generates the settings file from this.
  grep -F 'tgtCCompiler =' hadrian/cfg/default.target || true
  grep -Eq 'tgtCCompiler =.*"-mtail-call"' hadrian/cfg/default.target \
    || fail "configure dropped -mtail-call"
fi
phase build_hadrian

cat phase-timings.tsv
ls -l "$BIN_DIST_NAME.tar.xz"
