{
  description = "Integer-native (no GMP) GHC bindists for Nix, built once and fetched from GitHub Releases";

  # ghc-wasm-meta supplies the wasm GHC derivation, wrappers and tools
  # (wasi-sdk, wasmtime, cabal, ...). We only swap in our own GHC bindist, and
  # use ghc-wasm-meta's own nixpkgs so everything else is identical to theirs.
  # CI pushes every package to this cache from main. Hits need the exact store
  # paths CI built, so do not override this flake's inputs with `follows`.
  nixConfig = {
    extra-substituters = [ "https://tfausak.cachix.org" ];
    extra-trusted-public-keys = [
      "tfausak.cachix.org-1:De2UA/+hOi8kIAUC/6Byb33XQj5lTVY2JzERcNf+k/I="
    ];
  };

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

      # Series (e.g. "9.10") with a "<prefix><series>" source for this system.
      seriesOf =
        prefix: system:
        lib.concatMap (
          name:
          lib.optional (lib.hasPrefix prefix name && sources.${name} ? ${system}) (
            lib.removePrefix prefix name
          )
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

                # Newer GHCs implement bignum in ghc-internal; check both.
                for p in ghc-bignum ghc-internal; do
                  extra=$(wasm32-wasi-ghc-pkg field "$p" extra-libraries --simple-output 2>/dev/null || true)
                  echo "$p extra-libraries: '$extra'"
                  [[ "$extra" != *gmp* ]] || fail "$p links gmp: $extra"
                done

                libdir=$(wasm32-wasi-ghc --print-libdir)
                find -L "$libdir/.." \( -name '*.a' -o -name '*.o' \) -print0 \
                  | xargs -0 llvm-nm -A 2>/dev/null > symbols.txt || true
                grep -Eq '_integerAdd_(info|closure)' symbols.txt \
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
          ) (seriesOf "wasm32-wasi-ghc-native-" system);

          ghc-musl-native =
            series:
            pkgs.callPackage ./nix/ghc-musl-native.nix {
              source = sources."ghc-musl-native-${series}".${system};
            };

          # Link a fully static Integer program, run it, and look for GMP.
          muslNoGmpCheck =
            series: ghc:
            pkgs.runCommand "ghc-musl-native-${series}-no-gmp"
              {
                nativeBuildInputs = [
                  ghc
                  pkgs.file
                ];
              }
              ''
                export HOME=$TMPDIR
                set -euo pipefail
                fail() { echo "FAIL: $*" >&2; exit 1; }
                nm=${ghc.cc.bintools}/bin/${ghc.cc.targetPrefix}nm

                # Newer GHCs implement bignum in ghc-internal; check both.
                for p in ghc-bignum ghc-internal; do
                  extra=$(ghc-pkg field "$p" extra-libraries --simple-output 2>/dev/null || true)
                  echo "$p extra-libraries: '$extra'"
                  [[ "$extra" != *gmp* ]] || fail "$p links gmp: $extra"
                done

                libdir=$(ghc --print-libdir)
                find -L "$libdir/.." \( -name '*.a' -o -name '*.o' \) -print0 \
                  | xargs -0 "$nm" -A 2>/dev/null > symbols.txt || true
                grep -Eq '_integerAdd_(info|closure)' symbols.txt \
                  || fail "positive control: integerAdd not found; nm output is not trustworthy"
                if grep -E '__gmp[nzq]_' symbols.txt | head -20 | grep .; then
                  fail "GMP symbols in installed libraries"
                fi

                cp ${./test/Bignum.hs} Bignum.hs
                ghc -O -static -optl-static -package ghc-bignum Bignum.hs -o bignum
                file bignum
                file bignum | grep -q 'statically linked' || fail "bignum is not statically linked"
                ./bignum > out.txt
                diff -u ${./test/Bignum.stdout} out.txt || fail "program output differs"
                "$nm" bignum > bignum-symbols.txt
                if grep -E '__gmp[nzq]_' bignum-symbols.txt | head -20 | grep .; then
                  fail "GMP symbols in linked bignum"
                fi

                touch $out
              '';

          musl = map (
            series:
            let
              s = attrSuffix series;
              ghc = ghc-musl-native series;
            in
            {
              packages."ghc-musl-native-${s}" = ghc;
              checks."ghc-musl-native-${s}" = muslNoGmpCheck series ghc;
            }
          ) (seriesOf "ghc-musl-native-" system);
        in
        lib.foldl' lib.recursiveUpdate {
          packages = { };
          checks = { };
        } (wasm ++ musl);

      bySystem = lib.genAttrs systems perSystem;
    in
    {
      packages = lib.mapAttrs (_: v: v.packages) bySystem;
      checks = lib.mapAttrs (_: v: v.checks) bySystem;
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
