{
  description = "Integer-native (no GMP) GHC bindists for Nix, built once and fetched from GitHub Releases";

  # ghc-wasm-meta supplies the wasm GHC derivation, wrappers and tools
  # (wasi-sdk, wasmtime, cabal, ...). We only swap in our own GHC bindist, and
  # use ghc-wasm-meta's own nixpkgs so everything else is identical to theirs.
  inputs.ghc-wasm-meta.url = "github:haskell-wasm/ghc-wasm-meta";

  outputs =
    { self, ghc-wasm-meta }:
    let
      inherit (ghc-wasm-meta.inputs) nixpkgs;
      inherit (nixpkgs) lib;

      # { "<artifact>-<series>" = { "<system>" = { url, hash, ... }; }; }
      sources = lib.importJSON ./sources.json;

      systems = [
        "x86_64-linux"
        "aarch64-darwin"
      ];

      # "9.10" -> "9_10"
      attrSuffix = lib.replaceStrings [ "." ] [ "_" ];

      # Series (e.g. "9.10") that have a wasm bindist for this system.
      wasmSeries =
        system:
        lib.concatMap (
          name:
          let
            series = lib.removePrefix "wasm32-wasi-ghc-native-" name;
          in
          lib.optional (lib.hasPrefix "wasm32-wasi-ghc-native-" name && sources.${name} ? ${system}) series
        ) (lib.attrNames sources);

      perSystem =
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
          meta = ghc-wasm-meta.packages.${system};

          wasm32-wasi-ghc =
            series:
            let
              src = sources."wasm32-wasi-ghc-native-${series}".${system};
            in
            (pkgs.callPackage "${ghc-wasm-meta}/pkgs/wasm32-wasi-ghc.nix" { flavour = series; }).overrideAttrs {
              name = "wasm32-wasi-ghc-native-${series}";
              src = pkgs.fetchurl { inherit (src) url hash; };
              passthru = {
                inherit (src) version ghcCommit ghcWasmMetaCommit;
              };
            };

          # Same bundle as ghc-wasm-meta's `all_<flavour>`, with our GHC.
          all =
            series: ghc:
            pkgs.symlinkJoin {
              name = "ghc-wasm-native-${series}";
              paths = [
                pkgs.alex
                pkgs.happy
                ghc
                meta.wasi-sdk
                pkgs.cacert
                meta.nodejs
                meta.npm-deps
                meta.binaryen
                meta.wasmtime
                meta.cabal
                meta."wasm32-wasi-cabal-${attrSuffix series}"
              ];
            };

          # Compile and run an Integer program, and look for GMP everywhere.
          noGmpCheck =
            series: bundle:
            pkgs.runCommand "wasm32-wasi-ghc-native-${series}-no-gmp"
              {
                nativeBuildInputs = [ bundle ];
              }
              ''
                export HOME=$TMPDIR
                set -euo pipefail
                fail() { echo "FAIL: $*" >&2; exit 1; }

                extra=$(wasm32-wasi-ghc-pkg field ghc-bignum extra-libraries --simple-output)
                [[ "$extra" != *gmp* ]] || fail "ghc-bignum links gmp: $extra"

                libdir=$(wasm32-wasi-ghc --print-libdir)
                find -L "$libdir/.." \( -name '*.a' -o -name '*.o' \) -print0 \
                  | xargs -0 llvm-nm -A 2>/dev/null > symbols.txt || true
                grep -q ghczmbignum_GHCziNumziInteger_integerAdd symbols.txt \
                  || fail "positive control: integerAdd not found; nm output is not trustworthy"
                if grep -E '__gmp[nzq]_' symbols.txt | head -20 | grep .; then
                  fail "GMP symbols in installed libraries"
                fi

                cp ${./test/Bignum.hs} Bignum.hs
                wasm32-wasi-ghc -O -package ghc-bignum Bignum.hs -o bignum.wasm
                wasmtime run bignum.wasm > out.txt
                diff -u ${./test/Bignum.stdout} out.txt || fail "program output differs"
                if grep -a -q -E '__gmp[nzq]_' bignum.wasm; then
                  fail "GMP symbol names in linked bignum.wasm"
                fi

                touch $out
              '';

          wasm = lib.concatMap (
            series:
            let
              s = attrSuffix series;
              ghc = wasm32-wasi-ghc series;
              bundle = all series ghc;
            in
            [
              {
                packages."wasm32-wasi-ghc-native-${s}" = ghc;
                packages."wasm32-wasi-cabal-native-${s}" = meta."wasm32-wasi-cabal-${s}";
                packages."all_native_${s}" = bundle;
                checks."wasm32-wasi-ghc-native-${s}" = noGmpCheck series bundle;
              }
            ]
          ) (wasmSeries system);
        in
        lib.foldl' lib.recursiveUpdate {
          packages = { };
          checks = { };
        } wasm;

      bySystem = lib.genAttrs systems perSystem;
    in
    {
      packages = lib.mapAttrs (_: v: v.packages) bySystem;
      checks = lib.mapAttrs (_: v: v.checks) bySystem;
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
