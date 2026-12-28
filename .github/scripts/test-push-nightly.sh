#!/usr/bin/env bash
set -euo pipefail

script="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/push-nightly.sh"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT

export GITHUB_REF=refs/heads/main GITHUB_REPOSITORY=fixture/repo GITHUB_SERVER_URL=https://github.com
export GITHUB_RUN_ID=1234 GITHUB_RUN_ATTEMPT=1 GH_TOKEN=test-only
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0 GIT_ALLOW_PROTOCOL=file
export GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
export GITHUB_SHA GIT_CONFIG_GLOBAL fixture
unset GIT_CONFIG_PARAMETERS GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
linux_manifest=data/logseq-nightly.json
darwin_manifest=data/darwin/logseq-nightly.json

gh() {
  [[ $* == "api --method POST repos/fixture/repo/statuses/"* ]] || return 1
  printf '%s\n' "$4" >>"$fixture/status"
  if [[ -f $fixture/race && $(wc -l <"$fixture/status") == 1 ]]; then
    git -C "$fixture/other" push -q origin HEAD:refs/heads/main
  fi
}
export -f gh

setup() {
  fixture="$scratch/$1"
  mkdir -p -- "$fixture"
  GIT_CONFIG_GLOBAL="$fixture/gitconfig"
  git init --bare -q -b main "$fixture/remote"
  git config --global "url.$fixture/remote.insteadOf" 'https://github.com/fixture/repo.git'
  git init -q -b main "$fixture/candidate"
  cd -- "$fixture/candidate"
  git remote add origin "$fixture/remote"
  mkdir -p -- data/darwin
  printf 'old\n' >"$linux_manifest"
  printf 'old\n' >"$darwin_manifest"
  printf 'lock A\n' >flake.lock
  printf 'packaging A\n' >flake.nix
  git add -- "$linux_manifest" "$darwin_manifest" flake.lock flake.nix
  git commit -qm base
  GITHUB_SHA="$(git rev-parse HEAD)"
  git push -q origin HEAD:refs/heads/main
  git clone -q "$fixture/remote" "$fixture/other"
}

write_commit() {
  local repo=$1 path=$2 text=$3
  printf '%s\n' "$text" >"$repo/$path"
  git -C "$repo" add -- "$path"
  git -C "$repo" commit -qm "Update $path"
}

remote_git() {
  git --git-dir="$fixture/remote" "$@"
}

expect_ref_cleanup() {
  test "$(remote_git branch --format='%(refname:short)')" = main
}

expect_rejection() {
  local platform=$1 error=$2
  if bash "$script" "$platform" >"$fixture/result" 2>&1; then
    echo "Unexpected publication in ${fixture##*/}" >&2
    return 1
  fi
  grep -F -- "$error" "$fixture/result" >/dev/null || {
    cat "$fixture/result" >&2
    return 1
  }
  expect_ref_cleanup
}

setup feature-ref
write_commit . "$linux_manifest" new
GITHUB_REF=refs/heads/feature expect_rejection linux 'must run from main'
test ! -e "$fixture/status"
test "$(remote_git rev-parse main)" = "$GITHUB_SHA"

setup feature-history
write_commit . flake.nix feature
write_commit . "$linux_manifest" new
expect_rejection linux 'exactly one generated commit'
test ! -e "$fixture/status"
test "$(remote_git rev-parse main)" = "$GITHUB_SHA"

setup multiple-generated-commits
write_commit . "$linux_manifest" first
write_commit . "$linux_manifest" second
expect_rejection linux 'exactly one generated commit'
test ! -e "$fixture/status"
test "$(remote_git rev-parse main)" = "$GITHUB_SHA"

setup wrong-path
write_commit . "$darwin_manifest" new
expect_rejection linux 'Unexpected linux path'
test ! -e "$fixture/status"
test "$(remote_git rev-parse main)" = "$GITHUB_SHA"

setup rename
git mv -f -- flake.nix "$linux_manifest"
git commit -qm 'Move packaging code'
expect_rejection linux 'Unexpected linux path'
test ! -e "$fixture/status"
test "$(remote_git rev-parse main)" = "$GITHUB_SHA"

for changed_input in flake.lock flake.nix; do
  setup "drift-before-status-$changed_input"
  write_commit . "$darwin_manifest" new
  write_commit "$fixture/other" "$changed_input" B
  git -C "$fixture/other" push -q origin HEAD:refs/heads/main
  expect_rejection darwin "$changed_input"
  test ! -e "$fixture/status"
  test "$(remote_git show "main:$darwin_manifest")" = old
  test "$(remote_git show "main:$changed_input")" = B

  setup "drift-after-status-$changed_input"
  write_commit . "$darwin_manifest" new
  pre_race_candidate="$(git rev-parse HEAD)"
  write_commit "$fixture/other" "$changed_input" B
  touch "$fixture/race"
  expect_rejection darwin "$changed_input"
  test "$(cat "$fixture/status")" = "repos/fixture/repo/statuses/$pre_race_candidate"
  test "$(remote_git show "main:$darwin_manifest")" = old
  test "$(remote_git show "main:$changed_input")" = B
done

for platform in linux darwin; do
  setup "safe-concurrent-$platform"
  git switch -q --detach "$GITHUB_SHA"
  if [[ $platform == linux ]]; then
    candidate_path=$linux_manifest
    other_path=$darwin_manifest
  else
    candidate_path=$darwin_manifest
    other_path=$linux_manifest
  fi
  write_commit . "$candidate_path" new
  pre_race_candidate="$(git rev-parse HEAD)"
  write_commit "$fixture/other" "$other_path" new
  touch "$fixture/race"
  bash "$script" "$platform" >"$fixture/result" 2>&1 || {
    cat "$fixture/result" >&2
    exit 1
  }
  test "$(remote_git show "main:$linux_manifest")" = new
  test "$(remote_git show "main:$darwin_manifest")" = new
  test "$(wc -l <"$fixture/status")" = 2
  test "$(head -n 1 "$fixture/status")" = "repos/fixture/repo/statuses/$pre_race_candidate"
  test "$(tail -n 1 "$fixture/status")" = "repos/fixture/repo/statuses/$(remote_git rev-parse main)"
  expect_ref_cleanup
done

setup check-darwin-allows-linux-update
write_commit "$fixture/other" "$linux_manifest" new
git -C "$fixture/other" push -q origin HEAD:refs/heads/main
bash "$script" --check darwin >"$fixture/result" 2>&1 || {
  cat "$fixture/result" >&2
  exit 1
}
test ! -e "$fixture/status"
expect_ref_cleanup

for changed_input in flake.lock flake.nix; do
  setup "check-darwin-rejects-$changed_input"
  write_commit "$fixture/other" "$changed_input" B
  git -C "$fixture/other" push -q origin HEAD:refs/heads/main
  if bash "$script" --check darwin >"$fixture/result" 2>&1; then
    echo "Unexpected --check darwin success for $changed_input drift" >&2
    exit 1
  fi
  grep -F -- "$changed_input" "$fixture/result" >/dev/null || {
    cat "$fixture/result" >&2
    exit 1
  }
  test ! -e "$fixture/status"
  expect_ref_cleanup
done

setup check-linux-rejects-flake-nix
write_commit "$fixture/other" flake.nix B
git -C "$fixture/other" push -q origin HEAD:refs/heads/main
if bash "$script" --check linux >"$fixture/result" 2>&1; then
  echo "Unexpected --check linux success for flake.nix drift" >&2
  exit 1
fi
grep -F -- flake.nix "$fixture/result" >/dev/null || {
  cat "$fixture/result" >&2
  exit 1
}
test ! -e "$fixture/status"
expect_ref_cleanup

setup remote-error-redacts-token
git config --global --remove-section "url.$fixture/remote"
git config --global "url.$fixture/missing-remote.insteadOf" 'https://github.com/fixture/repo.git'
if bash "$script" --check linux >"$fixture/result" 2>&1; then
  echo "Unexpected success against missing remote" >&2
  exit 1
fi
encoded_auth="$(printf 'x-access-token:%s' "$GH_TOKEN" | base64 | tr -d '\r\n')"
if grep -F -- "$GH_TOKEN" "$fixture/result" >/dev/null ||
  grep -F -- "$encoded_auth" "$fixture/result" >/dev/null; then
  echo "GH_TOKEN leaked into failure output" >&2
  exit 1
fi

setup staging-lease-preserves-foreign-ref
write_commit . "$linux_manifest" new
write_commit "$fixture/other" flake.nix foreign
foreign_ref="automation/nightly-manifest-${GITHUB_RUN_ID}-${GITHUB_RUN_ATTEMPT}-1"
foreign_sha="$(git -C "$fixture/other" rev-parse HEAD)"
git -C "$fixture/other" push -q origin "HEAD:refs/heads/${foreign_ref}"
if bash "$script" linux >"$fixture/result" 2>&1; then
  echo "Unexpected publication over existing staging ref" >&2
  exit 1
fi
grep -Eq 'non-fast-forward|fetch first' "$fixture/result" || {
  cat "$fixture/result" >&2
  exit 1
}
test "$(remote_git rev-parse "refs/heads/${foreign_ref}")" = "$foreign_sha"
test "$(remote_git rev-parse refs/heads/main)" = "$GITHUB_SHA"
echo 'Nightly publication rejected invalid commits and stale validation and preserved both concurrent snapshots'
