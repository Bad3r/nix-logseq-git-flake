# nix-logseq-git-flake

Nix flake for Logseq nightly packages.

The flake packages Logseq Desktop and builds the CLI from upstream OCaml/Melange
source. Linux and macOS publish independently. The flake selects a matching
desktop and CLI for each system. Existing flake inputs, package names and
overlay settings stay the same.

Supported systems:

- `x86_64-linux`
- `aarch64-linux`
- `aarch64-darwin`

## Outputs

| Output       | Binary       | Notes                                                 |
| ------------ | ------------ | ----------------------------------------------------- |
| `logseq`     | `logseq`     | Desktop app                                           |
| `logseq-cli` | `logseq-cli` | CLI for Logseq DB graphs                              |
| `default`    | both         | Symlink join of desktop and CLI packages              |
| overlay      | n/a          | Exposes the same packages under `pkgs.logseq-nightly` |

The flake also exports `homeManagerModules.default`, which installs a
generated theme plugin (see [Theme Plugin](#theme-plugin)).

## Quick Use

```bash
nix run --accept-flake-config github:Bad3r/nix-logseq-git-flake#logseq
nix run --accept-flake-config github:Bad3r/nix-logseq-git-flake#logseq-cli -- --help
```

The flake advertises its Cachix cache through `nixConfig`, so
`--accept-flake-config` enables:

```nix
extra-substituters = [ "https://nix-logseq-git-flake.cachix.org" ];
extra-trusted-public-keys = [
  "nix-logseq-git-flake.cachix.org-1:DSBNW07PSRyCvS926tpIWahb53OIydwwZhsP6LhJNZo="
];
```

## Flake Usage

Add the input:

```nix
{
  inputs.logseq-nightly = {
    url = "github:Bad3r/nix-logseq-git-flake";
    inputs.nixpkgs.follows = "nixpkgs";
  };
}
```

Use the packages directly from a module where `inputs` and `pkgs` are in scope:

```nix
environment.systemPackages = [
  inputs.logseq-nightly.packages.${pkgs.stdenv.hostPlatform.system}.logseq
  inputs.logseq-nightly.packages.${pkgs.stdenv.hostPlatform.system}.logseq-cli
];
```

Or use the overlay:

```nix
nixpkgs.overlays = [ inputs.logseq-nightly.overlays.default ];

environment.systemPackages = [
  pkgs.logseq-nightly.logseq
  pkgs.logseq-nightly.logseq-cli
];
```

## Theme Plugin

`homeManagerModules.default` adds `programs.logseq.themePlugin`, which renders
a dark theme from a semantic palette into a theme-only plugin under
`~/.logseq/plugins/<name>/`. Unset colours keep a VS Code Dark palette, and
the accent tones derive from `accent`; the twelve neutral keys (`background`
through `text`) form one ordered scale, so replace them together. The options
in `modules/_home-manager/theme-plugin.nix` list every key, and `extraCss`
appends custom rules.

The layout follows VS Code: the top bar, both sidebars, and dialogs sit on
`sidebar` around `background` content with `border` edges, menus on `popup`,
and list hover and selection are translucent `bright` overlays.

```nix
{ inputs, ... }:
{
  imports = [ inputs.logseq-nightly.homeManagerModules.default ];
  programs.logseq.themePlugin = {
    enable = true;
    name = "my-theme";
    colors.accent = "#4fc1ff";
  };
}
```

After activation, restart Logseq, switch to dark mode, and pick the theme once
in the theme picker (`t i`); changing `name` requires picking it again. The
`checks.<system>.logseq-theme-plugin` check fails when a nightly stops using a
variable or selector the theme relies on.

## CLI

Upstream's CLI self-identifies as `logseq`; this flake installs the wrapper as
`logseq-cli` so it can coexist with the desktop launcher.

```bash
logseq-cli --help
logseq-cli doctor
logseq-cli example <command>
```

`doctor` is a smoke check for the OCaml/Melange CLI runtime and the bundled
shadow-cljs `db-worker-node.js`. The db-worker requires `keytar`, whose native binding is
built from source with node-gyp (and `libsecret` on Linux); the
`logseq-cli-help` check boots the worker so a missing binding fails the build.

Current command groups include:

- Graph inspect and edit: `list`, `show`, `search`, `query`, `upsert`, `remove`.
- Graph management: `graph`, `graph backup`, `server`, `doctor`.
- Sync and auth: `sync`, `login`, `logout`.
- Utilities: `agent`, `completion`, `debug`, `example`, `skill`.

Global options include `-g/--graph`, `-o/--output`, `--root-dir`, `--config`,
`--timeout-ms`, `--profile`, `-v/--verbose`, and `--version`.

## Maintenance

[Nightly Build](.github/workflows/nightly.yml) runs daily at 03:23 UTC.
Both Linux architectures must build before it publishes the default GitHub
release and updates [the Linux manifest](data/logseq-nightly.json).

[macOS Nightly](.github/workflows/nightly-macos.yml) runs separately at
01:35 UTC. It builds the upstream revision in the Linux manifest at the
start of the run. One native runner builds and validates the candidate
before a separate `nightly-macos-*` release becomes public.
A runner shortage leaves the Mac desktop and CLI on their previous revision.
Update the flake input as usual to pick up either platform's latest validated pair.

Both nightly workflows publish only from `main`. Each publisher can push
one generated commit limited to its own files. If `main` advances during
validation, only changes to the other platform's generated data can be
carried forward. A shared `flake.lock` change requires fresh validation
for a pending Mac update. Linux can still refresh the lock after a Mac
release, which can change the Mac derivations and require a rebuild even
when the Mac desktop and CLI revision stays pinned.

[PR Build](.github/workflows/pr-build.yml) validates the selected Linux pair
and Darwin independently for builds from `logseq/logseq`. Its combined
prerelease can wait for all selected builds.

For a direct Mac download, read the URL from
[the Mac manifest](data/darwin/logseq-nightly.json). GitHub's latest release
contains the Linux archives.

```bash
jq -r '.assets["aarch64-darwin"].url' data/darwin/logseq-nightly.json
```

Each manifest pins the desktop URLs and hashes, upstream revision and version,
CLI source and dependency hashes. `scripts/update-nightly.sh` refreshes Linux.
`scripts/update-darwin.sh` snapshots the matching CLI inputs, opam solve and
CLI patches under `data/darwin/`. Update both producers and
[lib/loadManifest.nix](lib/loadManifest.nix) together for schema changes.

The workflows share portable pnpm downloads, Maven artifacts, Git sources
and the source plus three fixed-output CLI dependency paths in Cachix.
Native opam switches and Electron downloads use platform-specific caches.
After Mac publication, a separate runner warms Cachix from the published
commit. This keeps the cache write token away from upstream desktop scripts.
If that runner is unavailable, users may have to build locally.

Useful local checks:

```bash
nix build .#logseq
nix build .#logseq-cli
nix build .#checks.x86_64-linux.logseq-runtime-assets
nix build .#checks.x86_64-linux.logseq-cli-help
bash .github/scripts/test-push-nightly.sh
nix flake check --accept-flake-config --no-build --offline
nix fmt
```

On Linux, `logseq-cli` takes its OCaml/Melange closure from the materialized
opam-nix solve in `modules/_packages/logseq-cli/opam-defs.json`. On macOS, it uses
`data/darwin/opam-defs.json`. In both cases,
evaluating it needs no import-from-derivation (IFD).
`scripts/update-nightly.sh` regenerates it from
`.#logseq-cli.opamDefs` and stamps `cliOpamDefsRev`. Evaluation fails when the
stamp differs from `logseqRev`. `opam-deps.nix` derives the closure from
`cli/logseq-cli.opam` and checks that the `ocaml`, `dune`, and `melange`
toolchain entries are present before the build proceeds.

The Darwin desktop package is validated by the `validate-aarch64-darwin`
workflow job, which builds the package on macOS, verifies the app signature, and
runs a bounded launch probe.

## License

[AGPL-3.0-or-later](LICENSE)
