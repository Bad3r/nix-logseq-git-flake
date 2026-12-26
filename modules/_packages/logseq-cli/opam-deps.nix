{
  cliOpamDefsRev,
  cliOpamPinOverrides,
  duneVersion,
  lib,
  logseqRev,
  ocamlVersion,
  opamDefsSystems,
  opamNix,
  pkgs,
  src,
  system,
}:
# Resolve the OCaml/Melange dependency closure for the upstream `cli/` dune
# project. logseq/logseq dbd220c95d
# (https://github.com/logseq/logseq/commit/dbd220c95d) migrated the CLI from
# ClojureScript to OCaml compiled via Melange. The melange* libraries and the
# git pins (cli/logseq-cli.opam pin-depends: humanize, rrbvec, ...) are absent
# from nixpkgs, so opam-nix builds each dependency from the pinned
# opam-repository (flake input) as its own derivation. The manifest's
# toolchain.ocaml records the compiler declared by the pinned cli/logseq-cli.opam.
# toolchain.dune mirrors the upstream native build pin (logseq/logseq 0f29469803).
#
# The solve is materialized: resolving through buildOpamProject is
# import-from-derivation, so every evaluation of logseq-cli (including a
# consumer's `nix flake check --no-build`) would build opam2json, the solver and
# one opam2json run per package before the derivation exists. `opamDefs`
# (passthru `logseq-cli.opamDefs`) runs materializeOpamProject once per flake
# system and scripts/update-nightly.sh commits the shared result as
# opam-defs.json; evaluation only reads that JSON.
#
# materializeOpamProject reads the committed cli/logseq-cli.opam (do not use the
# dune-project path: it bootstraps opam-file generation with a dune older than the
# `(lang dune 3.23)` cli/dune-project declares, which aborts). dune >= 3.23 is
# pulled in as a resolved dependency. The flake
# does not build the project's @install target (that omits the Vite bundle step);
# build.nix instead runs `dune build @bundle` with this closure on PATH/OCAMLPATH.
# opam-nix derivations carry setup hooks that assemble OCAMLPATH across propagated
# deps, so dune resolves melange.ppx/js/node and the in-tree virtual spec library
# compiles from source.
let
  on = opamNix.lib.${system};
  # Upstream cli/logseq-cli.opam (since logseq/logseq 3684727952e6) pins some
  # pin-depends (melange-edn, humanize, ...) at a mutable `#main` branch. opam-nix's
  # fetchGitURL refuses a git pin whose fragment is not a 40-char sha1 in pure
  # evaluation mode and throws "[opam-nix] a git dependency without an explicit
  # sha1 is not supported in pure evaluation mode". Native opam (the desktop build
  # legs) accepts the branch ref, so only this opam-nix path needs explicit revs.
  # scripts/update-nightly.sh resolves each branch ref to its current commit and
  # records the rewrites in manifest.cliOpamPinOverrides ({from,to} URL pairs), so
  # the pin advances with logseqRev every nightly instead of freezing. Apply those
  # rewrites before opam-nix reads the file. When the override list is empty (every
  # pin already a sha1) the project is read in place, unchanged.
  pinRewrites = lib.concatMapStringsSep "\n" (
    o:
    "substituteInPlace \"$out/logseq-cli.opam\" --replace-fail ${lib.escapeShellArg o.from} ${lib.escapeShellArg o.to}"
  ) cliOpamPinOverrides;
  cliProject =
    if cliOpamPinOverrides == [ ] then
      "${src}/cli"
    else
      pkgs.runCommandLocal "logseq-cli-opam-project" { } ''
        cp -R ${src}/cli "$out"
        chmod -R u+w "$out"
        ${pinRewrites}
      '';
  projectName = "logseq-cli";
  # opam's platform variables filter `depends:` and `available:` during the solve
  # and parameterize each package's build. Overriding them lets one Linux runner
  # solve for every system, using opam-nix's own host-to-variable mapping.
  # update-nightly.sh fails when the per-system solves differ, so one committed
  # solve serves every system with only its build env injected here.
  platformEnv =
    target:
    let
      vars = import "${opamNix}/src/global-variables.nix" (lib.systems.elaborate target);
    in
    {
      inherit (vars)
        arch
        os
        os-distribution
        os-family
        os-version
        ;
    };
  opamDefs = pkgs.linkFarm "logseq-cli-opam-defs" (
    map (target: {
      name = "${target}.json";
      path =
        on.materializeOpamProject
          {
            resolveArgs.env = platformEnv target;
            regenCommand = "scripts/update-nightly.sh";
          }
          projectName
          "${cliProject}"
          {
            ocaml-base-compiler = ocamlVersion;
            dune = duneVersion;
          };
    }) opamDefsSystems
  );
  defs = lib.importJSON ./opam-defs.json;
  # The committed solve determines the versions used at build time.
  solvedCompiler = defs.ocaml-base-compiler.version or null;
  solvedDune = defs.dune.version or "missing";
  defsFile =
    lib.throwIf (solvedCompiler != ocamlVersion)
      "opam-defs.json was solved with ocaml-base-compiler ${toString solvedCompiler}, not manifest toolchain.ocaml ${ocamlVersion}; re-solve with scripts/update-nightly.sh Phase 4b, or copy the jq -S output of .#logseq-cli.opamDefs without __opam_nix_env into opam-defs.json."
      (
        lib.throwIf (solvedDune != duneVersion)
          "opam-defs.json Dune version is ${solvedDune}. Manifest toolchain.dune requires ${duneVersion}. Re-solve with scripts/update-nightly.sh Phase 4b or regenerate with .#logseq-cli.opamDefs."
          (
            builtins.toFile "logseq-cli-opam-defs-${system}.json" (
              builtins.toJSON (defs // { __opam_nix_env = platformEnv system; })
            )
          )
      );
  baseScope = on.materializedDefsToScope {
    inherit pkgs;
    sourceMap.${projectName} = cliProject;
  } defsFile;
  # Inria serves an HTML busy page for this archive. Remove this override once
  # the original URL reliably returns the archive or the solve uses a new URL.
  menhirArchive = "https://gitlab.inria.fr/fpottier/menhir/-/archive/20260209/archive.tar.gz";
  menhirPackages = lib.filterAttrs (_: def: (def.url.section.src or null) == menhirArchive) defs;
  menhirSource =
    name: def:
    let
      invalid = throw "${name}: expected one SHA-512 checksum for ${menhirArchive}.";
      checksum = lib.findSingle (
        entry: builtins.isString entry && builtins.match "sha512=[0-9a-f]{128}" entry != null
      ) invalid invalid (lib.toList (def.url.section.checksum or [ ]));
      sha512 = lib.removePrefix "sha512=" checksum;
    in
    pkgs.fetchurl {
      name = "menhir-20260209.tar.gz";
      url = "https://opam.ocaml.org/cache/sha512/${builtins.substring 0 2 sha512}/${sha512}";
      inherit sha512;
    };
  # melc locates its own stdlib relative to its binary: `melc -where` yields
  # $out/lib/melange/{melange,js/melange}. opam-nix installs OCaml libraries
  # under OCAMLFIND_DESTDIR ($out/lib/ocaml/<ver>/site-lib) instead.
  scope = baseScope.overrideScope (
    _final: prev:
    {
      melange = prev.melange.overrideAttrs (old: {
        postInstall = (old.postInstall or "") + ''
          if [ ! -d "$OCAMLFIND_DESTDIR/melange" ]; then
            echo "melange: $OCAMLFIND_DESTDIR/melange missing; cannot create the lib/melange compat link" >&2
            exit 1
          fi
          ln -s "$OCAMLFIND_DESTDIR/melange" "$out/lib/melange"
        '';
      });
    }
    # OCaml 5.5.2 ships gen_ocaml_config.ml itself. The opam-nix overlay
    # (afacdaa2) still reads the share path from the separate ocaml-config
    # package. Remove this override once opam-nix handles its absence.
    // lib.optionalAttrs (!(defs ? ocaml-config)) {
      ocaml = prev.ocaml.overrideAttrs (_: {
        opam__ocaml_config__share = null;
      });
    }
    // lib.mapAttrs (
      name: def:
      prev.${name}.overrideAttrs (_: {
        src = menhirSource name def;
      })
    ) menhirPackages
  );
  # Take the closure from the resolved root package rather than naming each
  # library: buildInputs is opam-nix's own mapping of cli/logseq-cli.opam
  # `depends:` onto scope entries, so a dependency upstream adds reaches
  # `dune build @bundle` without an edit here. A hand-listed set dropped
  # `rrbvec` (logseq/logseq 322cb65ac4), failing every nightly from 2026-07-13
  # with `Error: Library "rrbvec" not found`. Unresolvable names come back null.
  closure = builtins.filter (dep: dep != null) scope.${projectName}.buildInputs;
  # These entries are structural to `dune build @bundle`; fail during
  # evaluation if one stops landing in the resolved root package inputs.
  missing = lib.subtractLists (map lib.getName closure) [
    "ocaml"
    "dune"
    "melange"
  ];
  ocamlBuildInputs =
    lib.throwIf (cliOpamDefsRev != logseqRev)
      "opam-defs.json was solved for logseq ${cliOpamDefsRev}, not manifest logseqRev ${logseqRev}; re-solve with scripts/update-nightly.sh Phase 4b, or copy the jq -S output of .#logseq-cli.opamDefs without __opam_nix_env into opam-defs.json and set cliOpamDefsRev."
      (
        lib.throwIf (missing != [ ])
          "opam-nix did not resolve ${lib.concatStringsSep ", " missing} for ${projectName}; check cli/logseq-cli.opam depends:."
          closure
      );
in
{
  inherit ocamlBuildInputs opamDefs;
  # Cachix GC evicts never-downloaded paths first, which includes the small
  # `opam` file outputs every package references; one missing reference hides
  # the whole OCaml closure. The nightly pushes and pins this farm's closure.
  opamClosure = pkgs.linkFarmFromDrvs "logseq-cli-opam-closure" ocamlBuildInputs;
}
