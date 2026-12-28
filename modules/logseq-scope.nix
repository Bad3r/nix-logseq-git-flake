{ config, inputs, ... }:
{
  perSystem =
    {
      lib,
      pkgs,
      system,
      ...
    }:
    {
      _module.args.logseqNightly = import ./_packages/logseq-nightly.nix {
        inherit lib pkgs system;
        opamNix = inputs.opam-nix;
        opamDefsSystems = lib.filter (s: lib.hasSuffix "-linux" s) config.systems;
      };
    };
}
