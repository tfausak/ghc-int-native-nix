# ghc-int-native-nix

Integer-native GHC (the `native` bignum backend, so no GMP) for Nix, built once
here and published as bindists on GitHub Releases. Consumers fetch them with
`fetchurl` and never build GHC.

## Outputs

Per system, for each series with a published bindist (see `sources.json`):

| Output | What |
|---|---|
| `wasm32-wasi-ghc-native-9_10` | wasm32-wasi cross GHC: ghc-wasm-meta's derivation with our bindist as `src` |
| `wasm32-wasi-cabal-native-9_10` | ghc-wasm-meta's matching cabal wrapper |
| `all_native_9_10` | Same bundle as ghc-wasm-meta's `all_9_10` (wasi-sdk, wasmtime, cabal, node, ...) with our GHC |
| `ghc-musl-native-9_10`, `-9_12`, `-9_14` | x86_64-linux only: GHC whose `-static -optl-static` (cabal `--enable-executable-static`) output is a fully static musl executable |

Systems: x86_64-linux, aarch64-darwin (wasm); x86_64-linux (musl).

```nix
{
  inputs.ghc-int-native-nix.url = "github:tfausak/ghc-int-native-nix";
  # devShell: packages = [ ghc-int-native-nix.packages.${system}.all_native_9_10 ];
}
```

## Where the musl GHC comes from

Upstream GHC's release pipeline already publishes an integer-native, fully
static Alpine bindist (`ghc-<version>-x86_64-alpine3_12-linux-static-int_native`).
`nix/ghc-musl-native.nix` fetches it from downloads.haskell.org (hash from
upstream's `SHA256SUMS`, recorded in `sources.json` with `"upstream": true`)
and installs it against nixpkgs' `pkgsStatic` musl toolchain. Nothing is built
or hosted here for it. The flake check links `test/Bignum.hs` statically and
looks for GMP, as for wasm.

## How the wasm bindists are made

`.github/workflows/build.yml` (manual dispatch):

1. **build** (x86_64-linux and aarch64-darwin): checks out the haskell-wasm
   GHC fork's release branch and builds it the way GHC's own CI does (in its
   CI image on Linux, with its Nix toolchain on Darwin), using that branch's
   upstream wasm release job definition with only the bignum backend changed
   (`scripts/wasm-job-env.py`). The build fails if configure enables in-tree
   GMP.
2. **check**: installs the bindist as ghc-wasm-meta's `setup.sh` would, then
   fails on any GMP: files in the bindist, `ghc-bignum` `extra-libraries`,
   `__gmp*` symbols in installed libraries or the linked program, or wrong
   output from `test/Bignum.hs` (which also prints the backend name).
3. **release**: publishes an immutable release
   `wasm32-wasi-ghc-<version>-native-<YYYYMMDD>` and opens a PR updating
   `sources.json`.
4. **verify**: runs `ci.yml` (`nix flake check`, which repeats the GMP checks
   through the flake) on that PR's branch.
