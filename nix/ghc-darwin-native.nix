# Our integer-native aarch64-darwin GHC bindist (built by build-darwin.yml
# from upstream's release recipe), installed against nixpkgs' Darwin
# toolchain, the way nixpkgs installs upstream's darwin bindists
# (pkgs/development/compilers/ghc/*-binary.nix).
#
# The bindist itself expects the system's libffi and libiconv in /usr/lib.
# nixpkgs' SDK has neither, so here they come from nixpkgs, and executables
# built with this package load them from the Nix store. To build an
# executable for distribution, install the release tarball without Nix
# (./configure && make install): it then loads only /usr/lib libraries.
{
  lib,
  stdenv,
  fetchurl,
  perl,
  coreutils,
  libffi,
  libiconv,
  source, # { url, hash, version, ... } from sources.json
}:
let
  inherit (source) version;
  cc = stdenv.cc;
  runtimeDeps = [
    cc
    cc.bintools
    # otool and install_name_tool, unwrapped
    cc.bintools.bintools
    coreutils
  ];
in
stdenv.mkDerivation {
  pname = "ghc-darwin-native";
  inherit version;

  src = fetchurl { inherit (source) url hash; };

  nativeBuildInputs = [ perl ];

  # rts records the build machine's SDK as where libffi lives. Point it at
  # nixpkgs' libffi, and add nixpkgs' libiconv (which ghc-internal links):
  # every package depends on rts, so its library dirs are on every link line.
  postUnpack = ''
    export NIX_LDFLAGS+=" -no_dtrace_dof"
    rts_conf=$(echo "$sourceRoot"/lib/package.conf.d/rts-*.conf)
    grep -q '/usr/include/ffi' "$rts_conf"
    sed -i \
      -e 's@^\( *\)[^ ]*/SDKs/MacOSX[^/]*\.sdk/usr/lib$@\1${lib.getLib libffi}/lib\n\1${lib.getLib libiconv}/lib@' \
      -e 's@[^ ]*/SDKs/MacOSX[^/]*\.sdk/usr/include/ffi$@${lib.getDev libffi}/include@' \
      "$rts_conf"
    if grep -n '/SDKs/' "$rts_conf"; then
      echo "rts still refers to the build machine's SDK" >&2
      exit 1
    fi
  '';

  postConfigure = ''
    patchShebangs mk/
  '';

  # GHC has a patched config.sub and bindists' platforms should always work.
  dontUpdateAutotoolsGnuConfigScripts = true;
  configurePlatforms = [ ];
  dontBuild = true;
  # Stripping GHC's libraries breaks them.
  dontStrip = true;

  postInstall = ''
    # GHC's settings name the C toolchain by bare name; put it on PATH.
    for i in "$out/bin/"*; do
      test ! -h "$i" || continue
      isScript "$i" || continue
      sed -i -e '2i export PATH="${lib.makeBinPath runtimeDeps}:$PATH"' "$i"
    done

    # ld64 cannot read the archives `ar -L` makes with llvm-ar.
    # https://gitlab.haskell.org/ghc/ghc/-/issues/23188
    sed -i -e 's/,("ar supports -L", "YES")/,("ar supports -L", "NO")/' "$out/lib/ghc-${version}/lib/settings"
  ''
  + import ./trim.nix { };

  postFixup = ''
    package_db=("$out"/lib/ghc-*/lib/package.conf.d)
    "$out/bin/ghc-pkg" --package-db="$package_db" recache
  '';

  doInstallCheck = true;
  installCheckPhase = ''
    cd $TMP
    mkdir test-ghc
    cd test-ghc
    cat > main.hs << EOF
    {-# LANGUAGE TemplateHaskell #-}
    module Main where
    main = putStrLn \$([|"yes"|])
    EOF
    env -i $out/bin/ghc --make main.hs
    [ "$(./main)" == yes ]
  '';

  passthru = {
    inherit cc;
    targetPrefix = "";
    enableShared = true;
    llvmPackages = null;
    haskellCompilerName = "ghc-${version}";
    hadrian = null;
  };

  meta = {
    description = "Integer-native (no GMP) GHC ${version} for macOS";
    homepage = "https://www.haskell.org/ghc/";
    license = lib.licenses.bsd3;
    platforms = [ "aarch64-darwin" ];
    mainProgram = "ghc";
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
  };
}
