#!/usr/bin/env bash
set -euo pipefail

preview=$1
summary="$RUNNER_TEMP/ocr-summary.md"
count=$(jq -er '.reviewable_files | length' "$preview")
reviewed=0
if ((count == 0)); then
  body='OCR selected no reviewable files.'
  model=''
else
  if [[ ! -f ${EXECUTION_FILE:-} || ! -r $EXECUTION_FILE ]]; then
    echo "::error::Claude's review execution file is missing or unreadable."
    exit 1
  fi
  if ! result=$(jq -ce '[.[] | select(.type == "result")] | last
    | select(.subtype == "success" and .is_error == false)' "$EXECUTION_FILE"); then
    echo "::error::Claude did not finish this review."
    exit 1
  fi
  model=$(jq -r '.modelUsage // {} | to_entries | max_by(.value.costUSD // 0) | .key // "unknown"' <<<"$result")
  if ! body=$(jq -er --slurpfile preview "$preview" '
    def text: type == "string" and test("\\S");
    def severity: . == "critical" or . == "high" or . == "medium" or . == "low";
    .result | try fromjson catch empty
    | select(type == "object" and keys == ["findings", "reviewed", "skipped", "status", "summary_markdown"])
    | select(.status == "completed" and (.summary_markdown | type == "string"))
    | select((.reviewed | type == "array" and all(.[]; text))
        and (.skipped | type == "array" and all(.[]; (.path | text) and (.reason | text)))
        and (.findings | type == "array" and all(.[]; (.severity | severity) and (.markdown | text))))
    | select((.reviewed + [.skipped[].path] | sort) == ([$preview[0].reviewable_files[].path] | sort))
    | (.reviewed | length) as $reviewed
    | (.skipped | length) as $skipped
    | ($reviewed + $skipped) as $total
    | .findings as $findings
    | [["Total files: \($total)", "Reviewed files: \($reviewed)", "Skipped files: \($skipped)",
         "Coverage: \(($reviewed * 100 / $total) | floor)%"] | join(" · ")] +
      [["critical", "high", "medium", "low"]
       | map(. as $severity | "\($severity): \([$findings[] | select(.severity == $severity)] | length)")
       | join(" · ")] +
      ["",
       (.skipped[] | "- Skipped \(.path | @json): \(.reason)"),
       (.findings[] | "- **\(.severity)** \(.markdown)"),
       (if ($findings | length) == 0 and $skipped == 0 then "No issues found." else empty end),
       "",
       .summary_markdown]
    | join("\n")
  ' <<<"$result"); then
    echo "::error::Claude returned invalid review JSON or incomplete file coverage."
    exit 1
  fi
  reviewed=$(jq -er '.result | fromjson | .reviewed | length' <<<"$result")
fi

{
  echo "### Open Code Review (delegated)"
  echo
  echo "Head commit: $HEAD_SHA"
  if [[ -n $model ]]; then
    echo "Model: $model"
  fi
  echo
  printf '%s\n' "$body"
} >"$summary"
gh pr comment "$PR_NUMBER" --repo "$GITHUB_REPOSITORY" --body-file "$summary"
if ((count > 0 && reviewed == 0)); then
  echo "::error::Claude skipped every selected file."
  exit 1
fi
