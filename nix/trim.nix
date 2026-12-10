# Shell for a postInstall that removes what this flake's one consumer does
# not use, to keep the packages (and the Cachix cache) small. The release
# bindists stay complete; this only trims the Nix packages.
#
# - Documentation: haddock HTML (with hyperlinked source), the user's guide,
#   man pages.
# - Profiling: profiled libraries and interfaces. `-prof` fails with these
#   compilers; profile with another GHC (e.g. nixpkgs').
# - Dynamic libraries, when `dynamic` is false: the wasm GHC uses them only
#   to run Template Haskell (and GHCi). Native GHCs link the `ghc`
#   executable itself against them, so they must stay there.
# - Duplicate executables: bindists install e.g. `haddock` and
#   `haddock-ghc-<version>` as two copies. One becomes a symlink.
{
  dynamic ? true,
}:
''
  echo "trimming $out"
  du -sh "$out"

  rm -rf "$out/doc" "$out/share/doc" "$out/share/man"

  find "$out" \( -type f -o -type l \) \( \
      -name '*.p_hi' -o -name '*.p_o' -o -name '*.p_dyn_hi' -o -name '*_p.a' \
      ${if dynamic then "" else "-o -name '*.dyn_hi' -o -name '*.dyn_o' -o -name '*.so'"} \
    \) -delete

  declare -A seen=()
  for f in "$out"/bin/* "$out"/bin/.*; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    h=$(sha256sum "$f" | cut -d' ' -f1)
    if [[ -n "''${seen[$h]:-}" ]]; then
      ln -sf "$(basename "''${seen[$h]}")" "$f"
    else
      seen[$h]=$f
    fi
  done

  du -sh "$out"
''
