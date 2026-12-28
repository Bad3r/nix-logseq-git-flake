#!/usr/bin/env bash
# render-pr-build-report.sh - Render a Markdown PR comment for a pr-build run.
#
# All inputs via environment variables. Requires jq on PATH (available on all
# GitHub Actions runners; install locally with nix run nixpkgs#jq for testing).
#
# Required:
#   SOURCE_REPO  - owner/repo of the PR source (e.g. logseq/logseq)
#   PR_NUMBER    - PR number (e.g. 42)
#   RUN_URL      - URL of the Actions run (for log links)
#   OUTPUT_PATH  - file path to write the rendered report
#
# Optional (graceful degradation when absent or empty):
#   SEL_X64           - "true"/"false" whether x86_64-linux was selected
#   SEL_ARM           - "true"/"false" whether aarch64-linux was selected
#   SEL_DARWIN        - "true"/"false" whether aarch64-darwin was selected
#   ASSETS_JSON       - compact JSON array from resolve-build-metadata outputs
#   RELEASE_URL       - URL of the GitHub release
#   KEEP_RELEASE      - "true"/"false" whether assets are kept after the run
#   VALIDATE_MODE     - "auto" or "skip"
#   CANONICAL_REPO    - "true"/"false" exact match for logseq/logseq
#   LINUX_BUILD_RESULT       - result of the Linux reusable build
#   LINUX_VALIDATION_RESULT  - result of the Linux validation job
#   DARWIN_BUILD_RESULT     - result of the Darwin reusable build
#   DARWIN_VALIDATION_RESULT - outcome of the native Darwin validation step
#   VERSION           - Logseq version string
#   REVISION          - upstream commit SHA (40 hex chars)

set -euo pipefail

: "${SOURCE_REPO:?SOURCE_REPO must be set}"
: "${PR_NUMBER:?PR_NUMBER must be set}"
: "${RUN_URL:?RUN_URL must be set}"
: "${OUTPUT_PATH:?OUTPUT_PATH must be set}"

SEL_X64="${SEL_X64:-false}"
SEL_ARM="${SEL_ARM:-false}"
SEL_DARWIN="${SEL_DARWIN:-false}"
ASSETS_JSON="${ASSETS_JSON:-[]}"
RELEASE_URL="${RELEASE_URL:-}"
KEEP_RELEASE="${KEEP_RELEASE:-true}"
VALIDATE_MODE="${VALIDATE_MODE:-auto}"
CANONICAL_REPO="${CANONICAL_REPO:-false}"
LINUX_BUILD_RESULT="${LINUX_BUILD_RESULT:-skipped}"
LINUX_VALIDATION_RESULT="${LINUX_VALIDATION_RESULT:-skipped}"
DARWIN_BUILD_RESULT="${DARWIN_BUILD_RESULT:-skipped}"
DARWIN_VALIDATION_RESULT="${DARWIN_VALIDATION_RESULT:-skipped}"
VERSION="${VERSION:-}"
REVISION="${REVISION:-}"

# --- Helpers ---

# Look up a system in ASSETS_JSON; print the matching object or empty string.
lookup_asset() {
  local system="$1"
  if [ "$ASSETS_JSON" = "[]" ] || [ -z "$ASSETS_JSON" ]; then
    echo ""
    return
  fi
  jq -c --arg s "$system" '.[] | select(.system == $s)' <<<"$ASSETS_JSON" 2>/dev/null || echo ""
}

# Render one table row. Arguments: system label, selected ("true"/"false").
render_row() {
  local system="$1" label="$2" sel="$3"
  if [ "$sel" != "true" ]; then
    printf '| %s | not selected | |\n' "$label"
    return
  fi
  local asset
  asset="$(lookup_asset "$system")"
  if [ -n "$asset" ]; then
    local url tarball hash tarball_name
    url="$(jq -r '.url' <<<"$asset")"
    tarball="$(jq -r '.tarball' <<<"$asset")"
    hash="$(jq -r '.sha256' <<<"$asset")"
    # PR-controlled version text can inject Markdown link or table syntax through the tarball basename.
    tarball_name="$(basename "$tarball" | tr -cd 'A-Za-z0-9._-')"
    [ -n "$tarball_name" ] || tarball_name="artifact"
    # shellcheck disable=SC2016
    printf '| %s | built | [%s](%s) `%s` |\n' "$label" "$tarball_name" "$url" "$hash"
  else
    printf '| %s | failed ([logs](%s)) | |\n' "$label" "$RUN_URL"
  fi
}

render_validation() {
  local platform="$1" selected="$2" build="$3" result="$4" missing_arch="$5"
  if [ "$VALIDATE_MODE" = "skip" ]; then
    printf '%s validation skipped because validate=skip.\n\n' "$platform"
  elif [ "$CANONICAL_REPO" != "true" ]; then
    printf '%s validation skipped because it requires a logseq/logseq source.\n\n' "$platform"
  elif [ "$selected" != "true" ]; then
    printf '%s validation skipped because %s.\n\n' "$platform" "$missing_arch"
  else
    case "$result" in
    success) printf '%s validation passed.\n\n' "$platform" ;;
    failure) printf '%s validation failed. [Logs](%s)\n\n' "$platform" "$RUN_URL" ;;
    cancelled) printf '%s validation was cancelled. [Logs](%s)\n\n' "$platform" "$RUN_URL" ;;
    *)
      if [ "$build" = "success" ]; then
        printf '%s validation did not run. [Logs](%s)\n\n' "$platform" "$RUN_URL"
      else
        printf '%s validation did not run to completion. [Build logs](%s)\n\n' "$platform" "$RUN_URL"
      fi
      ;;
    esac
  fi
}

# --- Header ---

{
  printf '## Logseq test build: %s#%s\n\n' "$SOURCE_REPO" "$PR_NUMBER"

  if [ -n "$REVISION" ]; then
    rev7="${REVISION:0:7}"
    version_str=""
    safe_version="${VERSION//\`/}"
    [ -n "$safe_version" ] && version_str=" (version \`${safe_version}\`)"
    # shellcheck disable=SC2016
    printf 'Built from [`%s`](https://github.com/%s/commit/%s)%s by [pr-build](%s)\n\n' \
      "$rev7" "$SOURCE_REPO" "$REVISION" "$version_str" "$RUN_URL"
  fi

  # --- Per-system table ---

  printf '| System | Result | Download |\n'
  printf '| --- | --- | --- |\n'
  render_row x86_64-linux x86_64-linux "$SEL_X64"
  render_row aarch64-linux aarch64-linux "$SEL_ARM"
  render_row aarch64-darwin aarch64-darwin "$SEL_DARWIN"
  printf '\n'

  # --- Flake validation ---

  both_linux=false
  if [ "$SEL_X64" = "true" ] && [ "$SEL_ARM" = "true" ]; then
    both_linux=true
  fi
  render_validation Linux "$both_linux" "$LINUX_BUILD_RESULT" "$LINUX_VALIDATION_RESULT" "it requires both Linux builds"
  render_validation Darwin "$SEL_DARWIN" "$DARWIN_BUILD_RESULT" "$DARWIN_VALIDATION_RESULT" "the Darwin build was not selected"

  # --- Release link ---

  if [ -n "$RELEASE_URL" ]; then
    if [ "$KEEP_RELEASE" = "true" ]; then
      printf 'Release: %s (assets kept for testing)\n\n' "$RELEASE_URL"
    else
      printf 'Release: %s (deleted after this run)\n\n' "$RELEASE_URL"
    fi
  else
    printf 'Release: not published\n\n'
  fi

  # --- Footer ---

  printf '_This is an unsigned, unofficial test build of unreviewed PR code. Install at your own risk._\n'

} >"$OUTPUT_PATH"
