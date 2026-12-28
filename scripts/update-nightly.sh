#!/usr/bin/env bash
# Compute manifest hashes and materialize the CLI solve for the selected platform.
# The default updates the Linux nightly. --pr-linux and --pr-darwin keep only
# cli: true patches that apply cleanly to LOGSEQ_REV.
#
# Required environment variables:
#   LOGSEQ_REV                  - upstream commit SHA
#   LOGSEQ_VERSION              - version string (e.g. 2.0.0-alpha+nightly.20260127)
#   ASSET_URL_X86_64            - x86_64 desktop tarball download URL
#   ASSET_SHA256_X86_64         - SRI hash of the x86_64 desktop tarball
#   ASSET_URL_AARCH64           - aarch64 desktop tarball download URL
#   ASSET_SHA256_AARCH64        - SRI hash of the aarch64 desktop tarball
#   NIGHTLY_TAG                 - release tag (e.g. nightly-20260127)
#
# For --pr-darwin, substitute ASSET_URL_AARCH64_DARWIN and
# ASSET_SHA256_AARCH64_DARWIN for the four Linux asset variables above.

set -euo pipefail

MANIFEST="data/logseq-nightly.json"
TOOLCHAIN_MANIFEST="$MANIFEST"
OPAM_SOLVE="modules/_packages/logseq-cli/opam-defs.json"
OPAM_BASE_SYSTEM=x86_64-linux
PR_MODE=false
case "${1:-}" in
"") ;;
--pr-linux)
  PR_MODE=true
  ;;
--pr-darwin)
  PR_MODE=true
  MANIFEST="data/darwin/logseq-nightly.json"
  OPAM_SOLVE="data/darwin/opam-defs.json"
  OPAM_BASE_SYSTEM=aarch64-darwin
  ;;
*)
  echo "Usage: update-nightly.sh [--pr-linux | --pr-darwin]" >&2
  exit 2
  ;;
esac

# ── Phase 1: Validate inputs ────────────────────────────────────────
echo "::group::Phase 1: Validate inputs"
: "${LOGSEQ_REV:?must be set}"
: "${LOGSEQ_VERSION:?must be set}"
: "${NIGHTLY_TAG:?must be set}"

# The manifest requires percent-encoding a literal "+" in an asset URL.
asset_entry() {
  local url_var="$1" hash_var="$2"
  local url="${!url_var:?must be set}" hash="${!hash_var:?must be set}"
  if [[ $hash != sha256-* ]]; then
    echo "ERROR: $hash_var must be an SRI hash beginning with sha256- (got: '$hash')" >&2
    return 1
  fi
  jq -cn --arg url "${url//+/%2B}" --arg sha256 "$hash" '{$url, $sha256}'
}
if [ "$OPAM_BASE_SYSTEM" = aarch64-darwin ]; then
  : "${ASSET_URL_AARCH64_DARWIN:?must be set}"
  : "${ASSET_SHA256_AARCH64_DARWIN:?must be set}"
  darwin_asset="$(asset_entry ASSET_URL_AARCH64_DARWIN ASSET_SHA256_AARCH64_DARWIN)"
  ASSETS_JSON="$(jq -cn --argjson darwin "$darwin_asset" '{"aarch64-darwin": $darwin}')"
else
  : "${ASSET_URL_X86_64:?must be set}"
  : "${ASSET_SHA256_X86_64:?must be set}"
  : "${ASSET_URL_AARCH64:?must be set}"
  : "${ASSET_SHA256_AARCH64:?must be set}"
  x64_asset="$(asset_entry ASSET_URL_X86_64 ASSET_SHA256_X86_64)"
  arm_asset="$(asset_entry ASSET_URL_AARCH64 ASSET_SHA256_AARCH64)"
  ASSETS_JSON="$(jq -cn --argjson x64 "$x64_asset" --argjson arm "$arm_asset" '{"x86_64-linux": $x64, "aarch64-linux": $arm}')"
fi
PUBLISHED_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
echo "All inputs validated"
echo "  LOGSEQ_REV=$LOGSEQ_REV"
echo "  LOGSEQ_VERSION=$LOGSEQ_VERSION"
echo "  NIGHTLY_TAG=$NIGHTLY_TAG"
echo "  PUBLISHED_AT=$PUBLISHED_AT"
echo "::endgroup::"

# ── Phase 2: Compute CLI source hash ────────────────────────────────
echo "::group::Phase 2: Compute CLI source hash (nix-prefetch-github)"
CLI_SRC_HASH=$(nix shell nixpkgs#nix-prefetch-github nixpkgs#nix-prefetch-git -c \
  nix-prefetch-github logseq logseq --rev "$LOGSEQ_REV" --json | jq -r '.hash')
# jq -r turns a missing key into the literal string "null"; written into the
# manifest, that only surfaces at the next flake eval (Phase 5's placeholder
# build), buried in a hash-extraction failure. Fail here with the value instead.
if [[ $CLI_SRC_HASH != sha256-* ]]; then
  echo "ERROR: nix-prefetch-github did not return an SRI hash for $LOGSEQ_REV (got: '$CLI_SRC_HASH')" >&2
  exit 1
fi
echo "  cliSrcHash=$CLI_SRC_HASH"
echo "::endgroup::"

# ── Phase 3: Resolve CLI version ─────────────────────────────────────
# Upstream rewrote the CLI as an OCaml/Melange project under `cli/` (no
# standalone JS package.json to read a version from). `scripts/prepare-cli-package.mjs`
# stamps the prepared package with CLI_PACKAGE_VERSION, which the nightly build
# sets to LOGSEQ_VERSION. Mirror that here.
echo "::group::Phase 3: Resolve CLI version"
CLI_VERSION="$LOGSEQ_VERSION"
echo "  cliVersion=$CLI_VERSION"
echo "::endgroup::"

# ── Phase 3b: Resolve opam pin-depends branch refs ──────────────────
# Upstream cli/logseq-cli.opam (logseq/logseq 3684727952e6) pins some deps
# (melange-edn, humanize, ...) at the mutable `#main` branch. opam-nix refuses a
# git pin without an explicit 40-char sha1 in pure evaluation mode, so opam-deps.nix
# rewrites each branch ref to a commit before resolving. Resolve those branches to
# their current HEAD here so the pin advances every nightly with LOGSEQ_REV instead
# of freezing at a hardcoded commit. Entries already pinned to a sha1 are left alone,
# so this self-clears once upstream restores explicit commits.
#
# Resolve a branch/tag fragment to a commit sha1 on $remote. awk matches $2
# exactly because `git ls-remote <pattern>` tail-matches, so a bare `main` also
# returns refs/heads/feature/main and a positional NR==1 pick could grab the
# wrong ref. Prefer a branch head, then a peeled annotated tag
# (refs/tags/<f>^{} is the commit the tag points at; opam-nix needs a commit,
# not the tag object), then a lightweight tag or an already-qualified ref.
resolve_ref_sha() {
  local remote="$1" frag="$2"
  git ls-remote "$remote" \
    "refs/heads/$frag" "refs/tags/$frag^{}" "refs/tags/$frag" "$frag" |
    awk -v f="$frag" '
      $2 == "refs/heads/" f      { head = $1 }
      $2 == "refs/tags/" f "^{}" { peeled = $1 }
      $2 == "refs/tags/" f       { tag = $1 }
      $2 == f                    { bare = $1 }
      END {
        if (head != "")        print head
        else if (peeled != "") print peeled
        else if (tag != "")    print tag
        else if (bare != "")   print bare
      }'
}
echo "::group::Phase 3b: Resolve OCaml compiler and opam pin-depends branch refs"
OPAM_RAW_URL="https://raw.githubusercontent.com/logseq/logseq/${LOGSEQ_REV}/cli/logseq-cli.opam"
OPAM_TMP="$(mktemp)"
trap 'rm -f "$OPAM_TMP"' EXIT
curl -fsSL "$OPAM_RAW_URL" -o "$OPAM_TMP"
OCAML_VERSION="$(bash scripts/resolve-ocaml-version.sh --rev "$LOGSEQ_REV" <"$OPAM_TMP")"
echo "  ocamlVersion=$OCAML_VERSION"
CLI_OPAM_PIN_OVERRIDES="[]"
# pin-depends URLs are the only git+<proto>://...#<frag> tokens; dev-repo carries no
# fragment and is excluded. `|| true`: no git pins is a valid opam file, not an error.
while IFS= read -r url; do
  frag="${url##*#}"
  if [[ $frag =~ ^[0-9a-f]{40}$ ]]; then
    continue
  fi
  base="${url%#*}"
  remote="${base#git+}"
  sha="$(resolve_ref_sha "$remote" "$frag")"
  if [[ ! $sha =~ ^[0-9a-f]{40}$ ]]; then
    echo "ERROR: could not resolve ${remote} ref ${frag} to a commit sha1" >&2
    exit 1
  fi
  CLI_OPAM_PIN_OVERRIDES="$(jq -c --arg from "$url" --arg to "${base}#${sha}" \
    '. + [{ from: $from, to: $to }]' <<<"$CLI_OPAM_PIN_OVERRIDES")"
  echo "  ${url} -> ${base}#${sha}"
done < <(grep -oE 'git\+[a-z]+://[^"#]+#[^"]+' "$OPAM_TMP" | sort -u || true)
echo "  cliOpamPinOverrides=$CLI_OPAM_PIN_OVERRIDES"
echo "::endgroup::"

# ── Phase 3c: Update toolchain + regenerate patches[] ────────────────
# Carry forward the maintainer-pinned tools and record the new revision's
# OCaml compiler for the materialized solve. Carry forward each patch's cli
# flag (default false for a newly added patch).
echo "::group::Phase 3c: Update toolchain + regenerate patches[]"
TOOLCHAIN="$(jq -c '.toolchain' "$TOOLCHAIN_MANIFEST")"
if [ "$TOOLCHAIN" = "null" ] || [ -z "$TOOLCHAIN" ]; then
  echo "ERROR: $TOOLCHAIN_MANIFEST has no .toolchain block to preserve" >&2
  exit 1
fi
for key in node pnpm java clojure dune; do
  value="$(jq -r --arg k "$key" '.toolchain[$k] // ""' "$TOOLCHAIN_MANIFEST")"
  if [ -z "$value" ]; then
    echo "ERROR: $TOOLCHAIN_MANIFEST .toolchain.${key} is missing or empty" >&2
    exit 1
  fi
done
if ! jq -e '.dune | type == "string" and test("\\A[0-9]+[.][0-9]+[.][0-9]+\\z")' <<<"$TOOLCHAIN" >/dev/null; then
  echo "ERROR: $TOOLCHAIN_MANIFEST .toolchain.dune must be a numeric X.Y.Z version" >&2
  exit 1
fi
TOOLCHAIN="$(jq -c --arg ocaml "$OCAML_VERSION" '.ocaml = $ocaml' <<<"$TOOLCHAIN")"
# Enumerate patches/logseq-*.patch by basename, merging the prior cli flag by
# filename (default false for a newly added file). One jq pass slurps the
# basenames (-Rcs) and resolves each cli flag with `any` over OLD_PATCHES, so a
# duplicate prior entry still collapses to a single boolean. `|| continue` (not
# `&& basename`) keeps the loop status zero when patches/ is empty; otherwise
# pipefail would propagate the failed `[ -e ]` test and abort the script.
PATCHES_JSON="[]"
CLI_PATCH_CANDIDATES=""
if [ "$PR_MODE" = true ]; then
  # Capture before Phase 4 overwrites data/logseq-nightly.json in --pr-linux mode.
  jq -e '.patches | type == "array"' data/logseq-nightly.json >/dev/null
  CLI_PATCH_CANDIDATES="$(jq -r '.patches[] | select(.cli) | .file' data/logseq-nightly.json)"
else
  OLD_PATCHES="$(jq -c '.patches // []' "$MANIFEST")"
  PATCHES_JSON="$(
    for patch in patches/logseq-*.patch; do
      [ -e "$patch" ] || continue
      basename "$patch"
    done | jq -Rcs --argjson old "$OLD_PATCHES" '
    split("\n")
    | map(select(length > 0))
    | map(. as $f | { file: $f, cli: (any($old[]; .file == $f and .cli)) })
  '
  )"
fi
echo "  toolchain=$TOOLCHAIN"
echo "  patches=$PATCHES_JSON"
echo "::endgroup::"

# ── Phase 4: Write manifest with placeholder hashes ─────────────────
echo "::group::Phase 4: Write manifest (placeholder pnpm/vendor hashes)"
PLACEHOLDER="sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="
jq -n \
  --arg tag "$NIGHTLY_TAG" \
  --arg publishedAt "$PUBLISHED_AT" \
  --argjson assets "$ASSETS_JSON" \
  --arg logseqRev "$LOGSEQ_REV" \
  --arg logseqVersion "$LOGSEQ_VERSION" \
  --arg cliSrcHash "$CLI_SRC_HASH" \
  --argjson cliOpamPinOverrides "$CLI_OPAM_PIN_OVERRIDES" \
  --arg cliOpamDefsRev "$LOGSEQ_REV" \
  --arg cliPnpmDepsHash "$PLACEHOLDER" \
  --arg cliBundlePnpmDepsHash "$PLACEHOLDER" \
  --arg cliCljDepsHash "$PLACEHOLDER" \
  --arg cliVersion "$CLI_VERSION" \
  --argjson toolchain "$TOOLCHAIN" \
  --argjson patches "$PATCHES_JSON" \
  '{
    tag: $tag,
    publishedAt: $publishedAt,
    assets: $assets,
    logseqRev: $logseqRev,
    logseqVersion: $logseqVersion,
    cliSrcHash: $cliSrcHash,
    cliOpamPinOverrides: $cliOpamPinOverrides,
    cliOpamDefsRev: $cliOpamDefsRev,
    cliPnpmDepsHash: $cliPnpmDepsHash,
    cliBundlePnpmDepsHash: $cliBundlePnpmDepsHash,
    cliCljDepsHash: $cliCljDepsHash,
    cliVersion: $cliVersion,
    toolchain: $toolchain,
    patches: $patches
  }' >"$MANIFEST"
echo "  Wrote $MANIFEST with placeholder cliPnpmDepsHash, cliBundlePnpmDepsHash, cliCljDepsHash"
echo "::endgroup::"

# ── Phase 4a: Select applicable cli: true patches in PR mode ────────
if [ "$PR_MODE" = true ]; then
  echo "::group::Phase 4a: Select applicable CLI patches"
  CLI_SRC="$(nix build --no-link --print-out-paths ".#logseq-cli.src")"
  PATCH_BIN="$(nix build --inputs-from . --no-link --print-out-paths nixpkgs#gnupatch)/bin/patch"
  PATCH_WORKDIR="$(mktemp -d)"
  trap 'rm -rf -- "$OPAM_TMP" "$PATCH_WORKDIR"' EXIT
  cp -R "$CLI_SRC/." "$PATCH_WORKDIR/"
  chmod -R u+w "$PATCH_WORKDIR"
  repo_root="$PWD"
  while IFS= read -r file; do
    [ -n "$file" ] || continue
    [[ $file =~ ^logseq-[A-Za-z0-9._-]+\.patch$ ]] || continue
    [ -f "patches/$file" ] || continue
    patch_path="${repo_root}/patches/${file}"
    if (cd "$PATCH_WORKDIR" && "$PATCH_BIN" -p1 --batch --forward --dry-run <"$patch_path" >/dev/null 2>&1); then
      (cd "$PATCH_WORKDIR" && "$PATCH_BIN" -p1 --batch --forward <"$patch_path" >/dev/null)
      PATCHES_JSON="$(jq -c --arg file "$file" '. + [{ file: $file, cli: true }]' <<<"$PATCHES_JSON")"
      echo "  keeping CLI patch: $file"
    else
      echo "::warning::Skipping CLI patch ${file} because it does not apply cleanly to ${LOGSEQ_REV}" >&2
    fi
  done <<<"$CLI_PATCH_CANDIDATES"
  if [ "$OPAM_BASE_SYSTEM" = aarch64-darwin ]; then
    mkdir -p data/darwin/patches
    selected_files="$(jq -r '.[].file' <<<"$PATCHES_JSON")"
    for existing in data/darwin/patches/logseq-*.patch; do
      [ -e "$existing" ] || continue
      if ! grep -qxF "${existing##*/}" <<<"$selected_files"; then
        rm -f "$existing"
      fi
    done
    while IFS= read -r file; do
      [ -n "$file" ] || continue
      cp "patches/$file" "data/darwin/patches/$file"
    done <<<"$selected_files"
    git add -N -- data/darwin/patches/ 2>/dev/null || true
  fi
  jq --argjson patches "$PATCHES_JSON" '.patches = $patches' "$MANIFEST" >"${MANIFEST}.tmp"
  mv "${MANIFEST}.tmp" "$MANIFEST"
  echo "  patches=$PATCHES_JSON"
  echo "::endgroup::"
fi

# ── Phase 4b: Materialize the logseq-cli opam solve ─────────────────
# opam-deps.nix reads opam-defs.json instead of solving through
# import-from-derivation. Re-solve against the new logseqRev, pin overrides,
# and the opam-repository input from the refreshed flake.lock; the manifest
# above already stamps cliOpamDefsRev with this logseqRev. Verify that the Linux
# solves agree after removing the build environment opam-deps.nix injects per system.
# Darwin keeps its own solve.
# jq -S keeps the output sorted and in the formatter's layout.
echo "::group::Phase 4b: Materialize the logseq-cli opam solve"
OPAM_DEFS="$(nix build --no-link --print-out-paths ".#logseq-cli.opamDefs")"
jq -S 'del(.__opam_nix_env)' "$OPAM_DEFS/$OPAM_BASE_SYSTEM.json" >"${OPAM_SOLVE}.tmp"
for defs in "$OPAM_DEFS"/*.json; do
  if ! jq -S 'del(.__opam_nix_env)' "$defs" | cmp -s - "${OPAM_SOLVE}.tmp"; then
    echo "ERROR: the opam solve for $(basename "$defs" .json) differs from $OPAM_BASE_SYSTEM. Regenerate per-system solves to account for the difference" >&2
    rm -f "${OPAM_SOLVE}.tmp"
    exit 1
  fi
done
mv "${OPAM_SOLVE}.tmp" "$OPAM_SOLVE"
echo "  $(jq 'del(.__opam_nix_regen) | length' "$OPAM_SOLVE") packages, identical across $(find "$OPAM_DEFS" -name '*.json' | wc -l) systems"
echo "::endgroup::"

# Helper: build a single FOD with a placeholder hash, parse the real
# `got: sha256-...` line from the failure. Targets one FOD attr at a
# time so the parsed hash is unambiguous even if Nix were to schedule
# unrelated builds in parallel (`logseq-cli` transitively pulls in
# both cliPnpmDeps and cliCljDeps; building one passthru attr forces
# Nix to evaluate only that subgraph).
# A failure without a `got:` line means the fetch itself broke. Maven
# Central has answered GitHub runners with transient 429s and 404s for
# artifacts it serves, so such a failure is retried with backoff before
# the run gives up.
extract_hash_from_build_failure() {
  local field="$1"
  local target="$2"
  local max_attempts=3
  local attempt output exit_code hash
  for ((attempt = 1; attempt <= max_attempts; attempt++)); do
    set +e
    output=$(nix build ".#${target}" 2>&1)
    exit_code=$?
    set -e
    if [ "$exit_code" -eq 0 ]; then
      echo "ERROR: build of $target succeeded with placeholder $field — should not happen" >&2
      return 1
    fi
    hash=$(echo "$output" | sed -n 's/.*got: *\(sha256-[A-Za-z0-9+/=]\{44\}\).*/\1/p' | head -1)
    if [ -n "$hash" ]; then
      echo "$hash"
      return 0
    fi
    if [ "$attempt" -lt "$max_attempts" ]; then
      local delay=$((30 * 3 ** (attempt - 1)))
      echo "::warning title=$field fetch failed::attempt $attempt/$max_attempts of $target failed without a hash; retrying in ${delay}s" >&2
      echo "$output" | tail -n 25 >&2
      sleep "$delay"
    fi
  done
  echo "ERROR: could not extract $field from build output after $max_attempts attempts" >&2
  echo "$output" >&2
  return 1
}

# ── Phase 5: Resolve cliPnpmDepsHash ────────────────────────────────
echo "::group::Phase 5: Resolve cliPnpmDepsHash"
PNPM_HASH=$(extract_hash_from_build_failure cliPnpmDepsHash logseq-cli.cliPnpmDeps)
echo "  cliPnpmDepsHash=$PNPM_HASH"
jq --arg hash "$PNPM_HASH" '.cliPnpmDepsHash = $hash' "$MANIFEST" >"${MANIFEST}.tmp"
mv "${MANIFEST}.tmp" "$MANIFEST"
echo "::endgroup::"

# ── Phase 6: Resolve cliBundlePnpmDepsHash ──────────────────────────
# cli/pnpm-lock.yaml (vite + transit-js) is a separate workspace from the root
# lock; the OCaml CLI's `dune build @bundle` runs cli/node_modules/.bin/vite.
echo "::group::Phase 6: Resolve cliBundlePnpmDepsHash"
BUNDLE_PNPM_HASH=$(extract_hash_from_build_failure cliBundlePnpmDepsHash logseq-cli.cliBundlePnpmDeps)
echo "  cliBundlePnpmDepsHash=$BUNDLE_PNPM_HASH"
jq --arg hash "$BUNDLE_PNPM_HASH" '.cliBundlePnpmDepsHash = $hash' "$MANIFEST" >"${MANIFEST}.tmp"
mv "${MANIFEST}.tmp" "$MANIFEST"
echo "::endgroup::"

# ── Phase 7: Resolve cliCljDepsHash ─────────────────────────────────
# cliCljDeps (Maven + git-deps for the db-worker shadow-cljs release) is
# independent of the pnpm FODs, so order between them does not matter.
echo "::group::Phase 7: Resolve cliCljDepsHash"
CLJ_DEPS_HASH=$(extract_hash_from_build_failure cliCljDepsHash logseq-cli.cliCljDeps)
echo "  cliCljDepsHash=$CLJ_DEPS_HASH"
jq --arg hash "$CLJ_DEPS_HASH" '.cliCljDepsHash = $hash' "$MANIFEST" >"${MANIFEST}.tmp"
mv "${MANIFEST}.tmp" "$MANIFEST"
echo "::endgroup::"

# ── Summary ──────────────────────────────────────────────────────────
echo ""
echo "=== Manifest updated ==="
echo "  tag:                        $NIGHTLY_TAG"
echo "  logseqRev:                  $LOGSEQ_REV"
echo "  logseqVersion:              $LOGSEQ_VERSION"
echo "  assets:                     $ASSETS_JSON"
echo "  cliSrcHash:                 $CLI_SRC_HASH"
echo "  cliPnpmDepsHash:            $PNPM_HASH"
echo "  cliBundlePnpmDepsHash:      $BUNDLE_PNPM_HASH"
echo "  cliCljDepsHash:             $CLJ_DEPS_HASH"
echo "  cliVersion:                 $CLI_VERSION"
echo "  cliOpamDefsRev:             $LOGSEQ_REV"
echo "  toolchain:                  $TOOLCHAIN"
echo "  patches:                    $PATCHES_JSON"
