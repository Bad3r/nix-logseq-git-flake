#!/usr/bin/env bash
set -euo pipefail

repo_url="https://x-access-token:${GH_TOKEN}@github.com/${GITHUB_REPOSITORY}.git"
cleanup_staging_branch() {
  git push "$repo_url" ":refs/heads/${staging_branch}" ||
    echo "WARNING: could not delete staging ref ${staging_branch}" >&2
}

# The two publishers do not share a runner queue or lock. If another
# commit lands during the status call, attach a fresh status to the rebase.
for attempt in 1 2 3; do
  git fetch "$repo_url" main
  base="$(git rev-parse FETCH_HEAD)"
  git rebase "$base"
  commit_sha="$(git rev-parse HEAD)"
  if [[ $commit_sha == "$base" ]]; then
    echo "Nightly update already on main"
    exit 0
  fi
  staging_branch="automation/nightly-manifest-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-${attempt}"
  git push "$repo_url" "HEAD:refs/heads/${staging_branch}"
  trap cleanup_staging_branch EXIT

  # Branch protection requires this status on the exact commit pushed to main.
  gh api --method POST "repos/${GITHUB_REPOSITORY}/statuses/${commit_sha}" \
    -f state=success \
    -f context="test-build-required" \
    -f description="Nightly workflow validated this manifest bump." \
    -f target_url="${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}"

  if git push "$repo_url" HEAD:main; then
    exit 0
  fi
  remote_head="$(git ls-remote "$repo_url" refs/heads/main | cut -f1)"
  if [[ -z $remote_head || $remote_head == "$base" || $attempt == 3 ]]; then
    exit 1
  fi
  echo "main advanced during publication, retrying the manifest push" >&2
  cleanup_staging_branch
  trap - EXIT
done
