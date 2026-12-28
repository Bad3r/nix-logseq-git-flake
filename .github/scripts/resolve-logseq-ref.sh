#!/usr/bin/env bash
set -euo pipefail

repo="${1:?repository required}"
ref="${2:?source ref required}"
if [[ ! $repo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
  echo "logseq_repo must be OWNER/REPO, got: $repo" >&2
  exit 1
fi

if [[ $ref =~ ^[0-9a-f]{40}$ ]]; then
  printf '%s\n' "$ref"
  exit 0
fi
if ! git check-ref-format --allow-onelevel "$ref"; then
  echo "Invalid source ref: $ref" >&2
  exit 1
fi

# Match full ref names because ls-remote patterns also match suffixes.
# Prefer the branch, then a peeled tag, a lightweight tag, and an exact ref.
rev="$(git ls-remote "https://github.com/${repo}.git" \
  "refs/heads/$ref" "refs/tags/$ref^{}" "refs/tags/$ref" "$ref^{}" "$ref" |
  awk -v r="$ref" '
    $2 == "refs/heads/" r      { head = $1 }
    $2 == "refs/tags/" r "^{}" { peeled = $1 }
    $2 == "refs/tags/" r       { tag = $1 }
    $2 == r "^{}"             { literal_peeled = $1 }
    $2 == r                   { literal = $1 }
    END {
      if (head != "")                print head
      else if (peeled != "")         print peeled
      else if (tag != "")            print tag
      else if (literal_peeled != "") print literal_peeled
      else                           print literal
    }')"
if [[ ! $rev =~ ^[0-9a-f]{40}$ ]]; then
  echo "Could not resolve '$ref' on $repo" >&2
  exit 1
fi
printf '%s\n' "$rev"
