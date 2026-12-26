#!/usr/bin/env bash
set -euo pipefail

repo=$1
base=$2
head=$3
directory=$4
preview="$directory/preview.json"
rules="$directory/rules.json"
range=(--repo "$repo" --from "$base" --to "$head" --format json)

ocr delegate preview "${range[@]}" >"$preview"
if ! jq -e --arg base "$base" --arg head "$head" '
  def paths: type == "array" and all(.[]; type == "string" and length > 0 and index("\u0000") == null);
  .schema_version == "1" and .mode == "range" and .from == $base and .to == $head
  and (.merge_base | type == "string" and test("^[0-9a-f]{40}$"))
  and (.reviewable_files | type == "array")
  and ([.reviewable_files[].path] | paths and (unique == sort))
' "$preview" >/dev/null; then
  echo "::error::OCR preview returned invalid review metadata."
  exit 1
fi

mapfile -d '' -t files < <(jq -j '.reviewable_files[].path + "\u0000"' "$preview")
if (("${#files[@]}" == 0)); then
  printf '{"schema_version":"1","groups":[]}\n' >"$rules"
else
  ocr delegate rule "${range[@]}" -- "${files[@]}" >"$rules"
fi

if ! jq -e --slurpfile preview "$preview" '
  .schema_version == "1" and (.groups | type == "array")
  and all(.groups[]; (.files | type == "array" and all(.[]; type == "string")))
  and ([.groups[].files[]] | sort == ([$preview[0].reviewable_files[].path] | sort))
' "$rules" >/dev/null; then
  echo "::error::OCR rule groups do not match the preview."
  exit 1
fi

printf 'directory=%s\ncount=%s\n' "$directory" "${#files[@]}" >>"$GITHUB_OUTPUT"
