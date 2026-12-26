# Repository Guidelines

## Project Structure

This flake packages Logseq nightlies for `x86_64-linux`, `aarch64-linux`, and
`aarch64-darwin`. GitHub Actions builds the desktop archives. Nix packages those
archives and compiles the CLI from upstream OCaml/Melange source.

`flake.nix` automatically imports flake-parts modules from `modules/`. Put
explicitly imported helpers in underscore-prefixed directories. Desktop and CLI
packaging live in `modules/_packages/desktop/` and `modules/_packages/logseq-cli/`.
Use `lib/` for shared helpers and `modules/_home-manager/` for the theme plugin.

## Development Commands

Run these commands from the repository root.

- `nix develop` opens the development shell and installs Git hooks.
- `nix build .#logseq` builds the desktop package.
- `nix build .#logseq-cli` builds the standalone CLI.
- `nix run .#logseq-cli -- --help` displays the packaged CLI's commands.
- `nix fmt` formats files with treefmt, using nixfmt, shfmt, and dprint.

## Testing

Add focused Nix checks under `modules/_checks/` and register them in
`modules/checks.nix`. Follow the pattern `cli-graph-query.nix` →
`logseq-cli-graph-query`. Run that check on x86 Linux with
`nix build .#checks.x86_64-linux.logseq-cli-graph-query`. For persistence
changes, write to a temporary graph, restart the worker, and query the saved data.

Use `nix flake check --no-build` for evaluation. Run `nix flake check` to build
the checks for the current system.

## Nightly Updates

`data/logseq-nightly.json` pins desktop assets, hashes, and the upstream revision.
For schema changes, update `scripts/update-nightly.sh` and `lib/loadManifest.nix`
together. Stamp both clients with the full `logseqRev`. Mismatched revisions
cause the clients to restart their shared database worker.

Document the bug and removal condition in each `patches/logseq-*.patch` header.
Set `cli: true` in the manifest for patches that affect CLI compilation.
