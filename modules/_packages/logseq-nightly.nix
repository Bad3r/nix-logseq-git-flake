{
  lib,
  opamDefsSystems,
  opamNix,
  pkgs,
  system,
}:
let
  darwin = pkgs.stdenv.hostPlatform.isDarwin;
  patchDir = if darwin then ../../data/darwin/patches else ../../patches;
  manifest = import ../../lib/loadManifest.nix {
    inherit lib darwin;
    manifestPath =
      if darwin then ../../data/darwin/logseq-nightly.json else ../../data/logseq-nightly.json;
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
  # Linux can drop a patch before the next Darwin build succeeds.
  cliPatches = map (p: patchDir + "/${p.file}") (lib.filter (p: p.cli) manifest.patches);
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
    opamDefsSystems = if darwin then [ system ] else opamDefsSystems;
    duneVersion = manifest.toolchain.dune;
    ocamlVersion = manifest.toolchain.ocaml;
    inherit
      cliPatches
      logseqNodejs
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
