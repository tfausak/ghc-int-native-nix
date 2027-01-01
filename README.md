# ghc-int-native-nix

Integer-native GHC for Nix: compilers built with GHC's `native` bignum backend,
so nothing they produce links GMP. They are prebuilt and fetched with
`fetchurl`, so consumers never build GHC.

## Why

- GMP is LGPL. Statically linking it into a distributed binary (a static musl
  executable, a `.wasm` module) is not acceptable for some projects. The native
  bignum backend removes it.
- [ghc-wasm-meta] ships integer-native wasm GHC only as its `native` flavour,
  which tracks GHC `master` and exists only for x86_64-linux. Its release
  flavours (`9.14`, ...) and every other host use GMP.
- nixpkgs has `pkgsMusl.haskell.compiler.native-bignum.*`, but it is not in
  cache.nixos.org, so using it means building GHC.
- Upstream publishes integer-native bindists only for static musl Linux and
  Windows. Every macOS GHC outside Nix uses GMP, so a macOS executable built
  for distribution statically links it.

For Linux dev shells and CI, nixpkgs' `haskell.compiler.native-bignum.ghc9142`
is cached and fine. This flake fills the gaps: wasm, static musl, and a macOS
bindist that works without Nix.

## Outputs

| Output | Systems | What |
|---|---|---|
| `wasm32-wasi-ghc-native-<series>` | x86_64-linux, aarch64-darwin | wasm32-wasi cross GHC: ghc-wasm-meta's own derivation with our bindist as `src` |
| `wasm32-wasi-cabal-native-<series>` | same | ghc-wasm-meta's matching `wasm32-wasi-cabal` wrapper |
| `all_native_<series>` | same | Same bundle as ghc-wasm-meta's `all_<series>` (GHC, cabal, wasi-sdk, wasmtime, node, binaryen, ...) with our GHC |
| `ghc-musl-native-<series>` | x86_64-linux | GHC that links fully static musl executables |
| `ghc-darwin-native-<series>` | aarch64-darwin | GHC for macOS, from our bindist |

`<series>` is `9_14`. The native compilers are GHC 9.14.2. The wasm compiler
reports 9.14.1.20261206, but it is not older in substance: it is built from
the [haskell-wasm GHC fork]'s `ghc-9.14` branch, which is 9.14.2-rc3 plus
further fixes, some of them for wasm. Between rc3 and the 9.14.2 release, upstream
changed only version strings, documentation and the minimum boot GHC. The fork
has not taken that commit, so its version is still 9.14.1 plus a
commit date.

Which systems actually have a bindist is whatever `sources.json` lists; the
flake only exposes those.

The packages leave out what their one consumer does not use, which keeps them
(and the binary cache) about a third of their size: documentation, profiling
libraries (`-prof` fails; profile with another GHC, such as nixpkgs'), and,
for wasm, the dynamic libraries that only Template Haskell and GHCi use
(`nix/trim.nix`). The release bindists are complete.

The wasm outputs reuse ghc-wasm-meta (a flake input) and its pinned nixpkgs, so
everything except the GHC bindist, and the `-mtail-call` it is configured with
(see below), is identical to ghc-wasm-meta's.

## Wasm tail calls

The wasm GHC uses the [tail call extension], which ghc-wasm-meta's bindists
do not: its RTS and boot libraries (`ghc-internal`, `base`, `containers`,
`text`, ...) contain `return_call` instructions, and it emits them by default.
Without the extension, every Haskell tail call returns to a trampoline in the
RTS, which then makes the call.

The cost is a higher floor for whatever runs the `.wasm` files. ghc-wasm-meta
leaves tail calls off because WebKit supports them only since Safari 18.2, and
because a user reported that they occasionally crash iOS WebKit web views.
There is no flavour without them: the libraries are prebuilt, so changing your
own flags cannot remove them. If you need older WebKit, use ghc-wasm-meta's
GHC.

GHC's wasm backend emits tail calls only if `-mtail-call` is among the "C
compiler flags" in its `settings` file (`-optc-mtail-call` has no effect on
it). Those come from `CONF_CC_OPTS_STAGE2` at configure time, and installing a
bindist runs `configure` again. So the flag is appended to ghc-wasm-meta's
defaults in three places: the build (`scripts/build-bindist.sh`), the Nix
install (`flake.nix`) and the release check (`scripts/check-wasm-bindist.sh`).
If you install a release tarball without Nix, do the same, or the compiler
will not emit tail calls in your code (its libraries still contain them):

```sh
. ~/.ghc-wasm/env
export CONF_CC_OPTS_STAGE1="$CONF_CC_OPTS_STAGE1 -mtail-call"
export CONF_CC_OPTS_STAGE2="$CONF_CC_OPTS_STAGE2 -mtail-call"
```

## Usage

```nix
{
  inputs.ghc-int-native-nix.url = "github:tfausak/ghc-int-native-nix";

  outputs = { nixpkgs, ghc-int-native-nix, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      native = ghc-int-native-nix.packages.${system};
    in {
      # wasm: wasm32-wasi-ghc, wasm32-wasi-cabal, wasmtime, ...
      devShells.${system}.wasm = pkgs.mkShell {
        packages = [ native.all_native_9_14 ];
      };

      # Static Linux executables:
      #   ghc -static -optl-static Main.hs
      #   cabal build --enable-executable-static
      devShells.${system}.static = pkgs.mkShell {
        packages = [ native.ghc-musl-native-9_14 pkgs.cabal-install ];
      };
    };
}
```

For the static GHC, C libraries your packages link against must be static
musl builds too (e.g. `pkgs.pkgsStatic.zlib`).

On macOS, `ghc-darwin-native-9_14` works in a dev shell, but executables it
builds load libffi and libiconv from the Nix store, as with any Nix GHC. For an
executable to distribute, install the release tarball without Nix; its
executables load only `/usr/lib` libraries:

```sh
url=$(jq -r '."ghc-darwin-native-9.14"."aarch64-darwin".url' sources.json)
curl -fsSL "$url" | tar xJ
cd ghc-9.14.2-*
./configure --prefix="$HOME/.ghc-native" && make install
```

Check the download against the `hash` in `sources.json` (SRI, base64
SHA-256).

## Binary cache

CI builds every output on `main` and pushes it to the
[`tfausak` Cachix cache](https://tfausak.cachix.org), so the compilers are
downloaded already installed instead of being installed from the bindist on
each machine. All of it fits within Cachix's free plan. CI pins each package
it pushes (latest revision only), so when the cache fills, Cachix's garbage
collection evicts only paths `main` no longer builds. The flake's `nixConfig`
lists the cache; Nix asks before using it unless you are a trusted user. To
configure it yourself (e.g. in `nix.conf` or a NixOS module):

```
extra-substituters = https://tfausak.cachix.org
extra-trusted-public-keys = tfausak.cachix.org-1:De2UA/+hOi8kIAUC/6Byb33XQj5lTVY2JzERcNf+k/I=
```

or run `cachix use tfausak`.

**Do not override this flake's inputs with `follows`** (e.g.
`ghc-int-native-nix.inputs.ghc-wasm-meta.follows = ...`). The cache only has
the exact store paths CI built from this flake's own lock file. Another
nixpkgs changes every path: the musl GHC's settings record the C compiler of
`pkgsStatic` from whichever nixpkgs evaluates it, and the wasm bundle is built
from ghc-wasm-meta's nixpkgs. With `follows` you get correct compilers, but
nothing comes from the cache.

## Where the compilers come from

**wasm** bindists are built here, by `.github/workflows/build.yml`, from the
[haskell-wasm GHC fork]'s release branches (e.g. `ghc-9.14`). The fork
carries wasm fixes that upstream tags may lack, so each release records the
exact fork commit. The build follows GHC's own CI: it reads the branch's
upstream wasm release job definition and changes only the bignum backend
(`scripts/job-env.py`) and the C compiler flags, which gain `-mtail-call`
(`scripts/build-bindist.sh`). Linux builds run in GHC's CI image; macOS builds run
on the host with GHC's Nix toolchain. Releases are published on this
repository's GitHub Releases as `wasm32-wasi-ghc-<version>-native-<YYYYMMDD>`.

**musl** comes from upstream GHC: its release pipeline publishes an
integer-native, fully static Alpine bindist
(`ghc-<version>-x86_64-alpine3_12-linux-static-int_native`).
`nix/ghc-musl-native.nix` fetches it from downloads.haskell.org (hash from
upstream's `SHA256SUMS`) and installs it against nixpkgs' `pkgsStatic` musl
toolchain. Nothing is built or hosted here for it.

**macOS** bindists are built here, by `.github/workflows/build-darwin.yml`,
from an upstream GHC release tag (e.g. `ghc-9.14.2-release`).
The build follows the tag's own `release-aarch64-darwin-release` job, changing
only the bignum backend (`scripts/job-env.py`): it runs on the host with the
Nix toolchain from the tag's `.gitlab/darwin/toolchain.nix`, linking against
the macOS SDK, so the bindist is like upstream's and needs no Nix. Releases
are published as `ghc-darwin-<version>-native-<YYYYMMDD>`.
`nix/ghc-darwin-native.nix` installs the same tarball against nixpkgs'
toolchain.

`sources.json` records every bindist: URL, hash, version and, for the ones
built here, the GHC commit (and, for wasm, the ghc-wasm-meta commit).

## How "no GMP" is checked

`test/Bignum.hs` does `Integer` arithmetic and prints the bignum backend's
name; its expected output (`test/Bignum.stdout`) starts with `native`. Each
check compiles and runs it (under wasmtime for wasm; linked with
`-static -optl-static` for musl, which must yield a statically linked
executable; on macOS, checked with `otool -L`), then fails on any of:

- GMP files in the bindist (wasm, before release);
- `gmp` in `ghc-bignum`'s or `ghc-internal`'s `extra-libraries`;
- `__gmp*` symbols in any installed library (with a positive control, so an
  empty search means something) or in the linked program.

These run on each bindist built here before it is released
(`scripts/check-wasm-bindist.sh`, `scripts/check-darwin-bindist.sh`), and as
`nix flake check` for every output (`ci.yml`, on pull requests and `main`).
The macOS bindist check runs on a runner without Nix, installs with
`./configure && make install`, and also fails if anything installed mentions
`/nix/store` or if the program loads a library outside `/usr/lib`.

The wasm checks also require tail calls, with
`scripts/check-wasm-tail-calls.sh`: `-mtail-call` in the installed settings,
and `return_call` instructions in the RTS, `ghc-internal`, `base`,
`containers` and `text` archives (each on its own) and in the linked program,
which must still run under wasmtime.

## Maintenance

**New wasm release** (e.g. the fork's `ghc-9.14` branch moved): run the
`build` workflow from `main` (Actions → build → Run workflow, or
`gh workflow run build.yml -f ghc_ref=ghc-9.14`). It builds both systems
(about 75 minutes on Linux), checks them, publishes one release, opens a PR
updating `sources.json`, and runs the flake checks against the published
assets on that PR's branch. GitHub does not run CI on PRs opened by a
workflow, so those checks appear in the build run, not on the PR. Merge the
PR.

**New macOS release** (e.g. a new upstream tag): run the `build-darwin`
workflow (`gh workflow run build-darwin.yml -f ghc_ref=ghc-9.14.2-release`).
It builds, checks, publishes, and opens a `sources.json` PR the same way.

Limits: one release per artifact, GHC version and UTC day (tags are
immutable), and a release needs every system to succeed.

**Another GHC series**: the flake carries one series at a time. wasm needs
only a `build` run with `ghc_ref=ghc-<series>`; the flake picks the series up
from `sources.json`. For musl, add a `ghc-musl-native-<series>` entry to
`sources.json` with the upstream URL and the SRI form of its `SHA256SUMS`
hash. For macOS, run `build-darwin` with `ghc_ref=ghc-<version>-release`.
Once consumers have moved, remove the old series' entries.

[ghc-wasm-meta]: https://gitlab.haskell.org/haskell-wasm/ghc-wasm-meta
[tail call extension]: https://github.com/WebAssembly/tail-call/blob/main/proposals/tail-call/Overview.md
[haskell-wasm GHC fork]: https://gitlab.haskell.org/haskell-wasm/ghc
