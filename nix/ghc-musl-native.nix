# Upstream GHC's own integer-native, fully static Alpine bindist
# (ghc-<version>-x86_64-alpine3_12-linux-static-int_native), installed against
# nixpkgs' static musl toolchain. The GHC executables are statically linked,
# so they run on any x86_64 Linux; the C toolchain recorded in GHC's settings
# is pkgsStatic's, so `-static -optl-static` (cabal: --enable-executable-static)
# yields fully static musl executables with no GMP.
{
  lib,
  stdenvNoCC,
  fetchurl,
  pkgsStatic,
  source, # { url, hash, version, ... } from sources.json
}:
let
  cc = pkgsStatic.stdenv.cc;
  inherit (cc) bintools targetPrefix;
  tool = pkg: name: "${pkg}/bin/${targetPrefix}${name}";
in
stdenvNoCC.mkDerivation {
  pname = "ghc-musl-native";
  inherit (source) version;

  src = fetchurl { inherit (source) url hash; };

  configurePlatforms = [ ];
  configureFlags = [
    "--disable-ld-override"
    "CC=${tool cc "cc"}"
    "CXX=${tool cc "c++"}"
    "LD=${tool bintools "ld"}"
    "AR=${tool bintools "ar"}"
    "NM=${tool bintools "nm"}"
    "RANLIB=${tool bintools "ranlib"}"
    "OBJDUMP=${tool bintools "objdump"}"
    "STRIP=${tool bintools "strip"}"
  ];

  dontBuild = true;
  enableParallelInstalling = true;

  # The executables are static; there is nothing to patch, and stripping
  # GHC's libraries breaks them.
  dontPatchELF = true;
  dontStrip = true;
  # audit-tmpdir runs patchelf on every ELF file, which only prints errors
  # for static executables (they have no RPATH to audit).
  noAuditTmpdir = true;

  postInstall = import ./trim.nix { };

  passthru = { inherit cc; };

  meta = {
    description = "Integer-native (no GMP) GHC ${source.version} that links fully static musl executables";
    homepage = "https://www.haskell.org/ghc/";
    license = lib.licenses.bsd3;
    platforms = [ "x86_64-linux" ];
    mainProgram = "ghc";
  };
}
