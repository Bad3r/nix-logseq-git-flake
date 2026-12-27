#!/usr/bin/env bash
set -euo pipefail

die() {
  echo "ERROR: $*" >&2
  exit 1
}

[[ ${GITHUB_REF:-} == refs/heads/main ]] || die "Nightly publication must run from main"
case ${1:-} in
linux) other_platform=darwin ;;
darwin) other_platform=linux ;;
*) die "Usage: push-nightly.sh linux|darwin" ;;
esac
[[ $# == 1 ]] || die "Pass exactly one publisher platform"
platform=$1

check_commit_parent() {
  local expected_parent=$1
  local -a ancestry
  read -r -a ancestry <<<"$(git rev-list --parents --max-count=1 HEAD)"
  [[ ${#ancestry[@]} == 2 && ${ancestry[1]} == "$expected_parent" ]] ||
    die "Expected exactly one generated commit on $expected_parent"
}

check_paths() {
  local allowed_platform=$1 before=$2 after=$3 path
  git diff --no-ext-diff --ignore-submodules=none --name-only --no-renames -z "$before" "$after" -- >"$path_list"
  while IFS= read -r -d '' path; do
    case "$allowed_platform:$path" in
    linux:data/logseq-nightly.json | linux:modules/_packages/logseq-cli/opam-defs.json | linux:flake.lock) ;;
    darwin:data/darwin/logseq-nightly.json | darwin:data/darwin/opam-defs.json) ;;
    darwin:data/darwin/patches/*)
      [[ $path =~ ^data/darwin/patches/logseq-[a-zA-Z0-9._-]+\.patch$ ]] ||
        die "Unexpected $allowed_platform path $(printf '%q' "$path") in $before..$after"
      ;;
    *) die "Unexpected $allowed_platform path $(printf '%q' "$path") in $before..$after" ;;
    esac
  done <"$path_list"
}

check_commit_parent "$GITHUB_SHA"
if ! git diff --no-ext-diff --ignore-submodules=none --quiet ||
  ! git diff --no-ext-diff --ignore-submodules=none --cached --quiet; then
  die "Nightly publication requires a clean tracked worktree"
fi

repo_url="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
staging_branch=
path_list="$(mktemp)"
cleanup_staging_branch() {
  [[ -n $staging_branch ]] || return 0
  git push "$repo_url" ":refs/heads/${staging_branch}" ||
    echo "WARNING: could not delete staging ref ${staging_branch}" >&2
  staging_branch=
}
cleanup() {
  cleanup_staging_branch
  rm -f -- "$path_list"
}
trap cleanup EXIT

check_paths "$platform" "$GITHUB_SHA" HEAD
[[ -s $path_list ]] || die "Nightly publication commit is empty"
parent=$GITHUB_SHA

# Only the other platform's generated files can change the validation base.
for attempt in 1 2 3; do
  git fetch "$repo_url" main
  base="$(git rev-parse FETCH_HEAD)"
  git merge-base --is-ancestor "$GITHUB_SHA" "$base" ||
    die "Workflow revision $GITHUB_SHA is no longer an ancestor of main"
  check_paths "$other_platform" "$GITHUB_SHA" "$base"
  if [[ $platform == darwin ]]; then
    git diff --no-ext-diff --quiet "$GITHUB_SHA" "$base" -- flake.lock ||
      die "Main changed flake.lock after Darwin validation"
  fi
  if [[ $base != "$parent" ]]; then
    git rebase --no-autostash --onto "$base" "$parent"
  fi
  check_commit_parent "$base"
  check_paths "$platform" "$base" HEAD
  [[ -s $path_list ]] || die "Replayed nightly publication commit is empty"
  parent=$base
  commit_sha="$(git rev-parse HEAD)"
  candidate_ref="automation/nightly-manifest-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-${attempt}"
  git push "$repo_url" "HEAD:refs/heads/${candidate_ref}"
  staging_branch=$candidate_ref

  # Branch protection requires this status on the exact commit pushed to main.
  gh api --method POST "repos/${GITHUB_REPOSITORY}/statuses/${commit_sha}" \
    -f state=success \
    -f context="test-build-required" \
    -f description="Nightly workflow validated this manifest bump." \
    -f target_url="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"

  if git push "$repo_url" HEAD:refs/heads/main; then
    exit 0
  fi
  remote_head="$(git ls-remote "$repo_url" refs/heads/main | cut -f1)"
  if [[ -z $remote_head || $remote_head == "$base" || $attempt == 3 ]]; then
    exit 1
  fi
  echo "main advanced during publication, retrying the manifest push" >&2
  cleanup_staging_branch
done
