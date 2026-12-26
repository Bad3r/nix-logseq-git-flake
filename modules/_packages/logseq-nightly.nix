{
  lib,
  manifestPath,
  opamDefsSystems,
  opamNix,
  pkgs,
  system,
}:
let
  manifest = import ../../lib/loadManifest.nix {
    inherit lib manifestPath;
  };

  runtimeLibs = import ../../lib/runtime-libs.nix;
  logseqNodejs = pkgs.nodejs_24;
  desktopAssembly = import ./desktop/assembly.nix {
    inherit
      lib
      manifest
      pkgs
      runtimeLibs
      ;
  };
  # CLI-relevant patch basenames (manifest patches[] cli:true subset). build.nix
  # resolves these against patches/; the desktop workflow globs patches/ directly.
  cliPatches = map (p: p.file) (lib.filter (p: p.cli) manifest.patches);
  cli = pkgs.callPackage ./logseq-cli/package.nix {
    inherit (manifest)
      cliBundlePnpmDepsHash
      cliCljDepsHash
      cliOpamDefsRev
      cliOpamPinOverrides
      cliPnpmDepsHash
      cliSrcHash
      cliVersion
      logseqRev
      ;
    duneVersion = manifest.toolchain.dune;
    ocamlVersion = manifest.toolchain.ocaml;
    inherit
      cliPatches
      logseqNodejs
      opamDefsSystems
      opamNix
      pkgs
      system
      ;
  };
in
desktopAssembly
// {
  inherit (manifest) logseqRev;
  inherit cli logseqNodejs;
}
