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

      # "9.14" -> "9_14"
      attrSuffix = lib.replaceStrings [ "." ] [ "_" ];

      # Series (e.g. "9.14") with a "<prefix><series>" source for this system.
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
            (pkgs.callPackage "${ghc-wasm-meta}/pkgs/wasm32-wasi-ghc.nix" { flavour = series; }).overrideAttrs
              (old: {
                name = "wasm32-wasi-ghc-native-${series}";
                src = pkgs.fetchurl { inherit (src) url hash; };
                # Installing regenerates GHC's settings, so the flag the
                # bindist was built with has to be given again: GHC emits wasm
                # tail calls only if it is among the C compiler flags. The
                # variables hold wasi-sdk's setup hook's defaults.
                preConfigure = ''
                  for var in CONF_CC_OPTS_STAGE1 CONF_CC_OPTS_STAGE2; do
                    [[ -n "''${!var:-}" ]] || { echo "$var is not set" >&2; exit 1; }
                    export "$var=''${!var} -mtail-call"
                  done
                ''
                + old.preConfigure;
                postInstall = old.postInstall + import ./nix/trim.nix { dynamic = false; };
                passthru = {
                  inherit (src) version ghcCommit ghcWasmMetaCommit;
                };
              });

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

          # Compile and run an Integer program, look for GMP everywhere, and
          # require wasm tail calls in the libraries and the program.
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
                if grep -E '__gmp[nzq]_' symbols.txt > matches.txt; then
                  head -20 matches.txt
                  fail "GMP symbols in installed libraries"
                fi

                cp ${./test/Bignum.hs} Bignum.hs
                wasm32-wasi-ghc -O -package ghc-bignum Bignum.hs -o bignum.wasm
                wasmtime run bignum.wasm > out.txt
                diff -u ${./test/Bignum.stdout} out.txt || fail "program output differs"
                if grep -a -q -E '__gmp[nzq]_' bignum.wasm; then
                  fail "GMP symbol names in linked bignum.wasm"
                fi

                bash ${./scripts/check-wasm-tail-calls.sh} "$libdir" bignum.wasm \
                  || fail "missing wasm tail calls (above)"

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

          # Compile and run an Integer program with a native (non-wasm) GHC,
          # and look for GMP in its package database, its libraries and the
          # program. `postLink` runs in the directory holding `bignum`.
          nativeNoGmpCheck =
            {
              name,
              ghc,
              ghcFlags,
              postLink ? "",
              nativeBuildInputs ? [ ],
            }:
            pkgs.runCommand "${name}-no-gmp"
              {
                nativeBuildInputs = [ ghc ] ++ nativeBuildInputs;
              }
              ''
                export HOME=$TMPDIR
                set -euo pipefail
                fail() { echo "FAIL: $*" >&2; exit 1; }
                bintools=${ghc.cc.bintools}/bin/${ghc.cc.targetPrefix}
                nm=''${bintools}nm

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
                if grep -E '__gmp[nzq]_' symbols.txt > matches.txt; then
                  head -20 matches.txt
                  fail "GMP symbols in installed libraries"
                fi

                cp ${./test/Bignum.hs} Bignum.hs
                ghc -O ${ghcFlags} -package ghc-bignum Bignum.hs -o bignum
                ${postLink}
                ./bignum > out.txt
                diff -u ${./test/Bignum.stdout} out.txt || fail "program output differs"
                "$nm" bignum > bignum-symbols.txt
                if grep -E '__gmp[nzq]_' bignum-symbols.txt > matches.txt; then
                  head -20 matches.txt
                  fail "GMP symbols in linked bignum"
                fi

                touch $out
              '';

          # Link a fully static Integer program, run it, and look for GMP.
          muslNoGmpCheck =
            series: ghc:
            nativeNoGmpCheck {
              name = "ghc-musl-native-${series}";
              inherit ghc;
              ghcFlags = "-static -optl-static";
              nativeBuildInputs = [ pkgs.file ];
              postLink = ''
                file bignum
                file bignum | grep -q 'statically linked' || fail "bignum is not statically linked"
              '';
            };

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

          ghc-darwin-native =
            series:
            pkgs.callPackage ./nix/ghc-darwin-native.nix {
              source = sources."ghc-darwin-native-${series}".${system};
            };

          # Link an Integer program, run it, and look for GMP, including in
          # the dylibs it loads.
          darwinNoGmpCheck =
            series: ghc:
            nativeNoGmpCheck {
              name = "ghc-darwin-native-${series}";
              inherit ghc;
              ghcFlags = "";
              postLink = ''
                "${ghc.cc.bintools.bintools}/bin/otool" -L bignum
                if "${ghc.cc.bintools.bintools}/bin/otool" -L bignum | grep -i gmp; then
                  fail "bignum loads GMP"
                fi
              '';
            };

          darwin = map (
            series:
            let
              s = attrSuffix series;
              ghc = ghc-darwin-native series;
            in
            {
              packages."ghc-darwin-native-${s}" = ghc;
              checks."ghc-darwin-native-${s}" = darwinNoGmpCheck series ghc;
            }
          ) (seriesOf "ghc-darwin-native-" system);
        in
        lib.foldl' lib.recursiveUpdate {
          packages = { };
          checks = { };
        } (wasm ++ musl ++ darwin);

      bySystem = lib.genAttrs systems perSystem;
    in
    {
      packages = lib.mapAttrs (_: v: v.packages) bySystem;
      checks = lib.mapAttrs (_: v: v.checks) bySystem;
      formatter = lib.genAttrs systems (system: nixpkgs.legacyPackages.${system}.nixfmt);
    };
}
