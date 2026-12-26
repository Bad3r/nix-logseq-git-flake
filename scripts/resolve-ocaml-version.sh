#!/usr/bin/env bash
set -euo pipefail

# Read the Dune-generated dependency from stdin. An optional source locator
# lets ranges use the compiler tested by the same revision's desktop workflow.
if [[ $# != 0 && ($# != 2 || ($1 != --git && $1 != --rev)) ]]; then
  echo 'Usage: resolve-ocaml-version.sh [--git CHECKOUT | --rev LOGSEQ_SHA] < cli/logseq-cli.opam' >&2
  exit 2
fi
if [[ ${1:-} == --rev && ! $2 =~ ^[0-9a-f]{40}$ ]]; then
  echo 'ERROR: --rev requires a full lowercase Logseq commit SHA.' >&2
  exit 2
fi

resolve_constraint() {
  LC_ALL=C awk -v preferred="$1" -F '"' '
  function compare_component(left, right) {
    sub(/^0+/, "", left)
    sub(/^0+/, "", right)
    if (length(left) != length(right)) return length(left) < length(right) ? -1 : 1
    if ("n" left == "n" right) return 0
    return "n" left < "n" right ? -1 : 1
  }

  function compare_versions(left, right, left_parts, right_parts, left_count, right_count, i, order) {
    left_count = split(left, left_parts, /[.]/)
    right_count = split(right, right_parts, /[.]/)
    for (i = 1; i <= left_count && i <= right_count; i++) {
      order = compare_component(left_parts[i], right_parts[i])
      if (order != 0) return order
    }
    # Opam orders 5.5 before 5.5.0.
    return left_count - right_count
  }

  function within_upper(candidate, upper, inclusive, order) {
    if (upper == "") return 1
    order = compare_versions(candidate, upper)
    return order < 0 || (order == 0 && inclusive)
  }

  function select_compiler( lower, upper, inclusive) {
    if ((NF != 5 && NF != 7) || $NF !~ /^[[:space:]]*[}][[:space:]]*$/ ||
        $4 !~ /^[0-9]+[.][0-9]+([.][0-9]+)?$/) return ""
    if ($3 ~ /^[[:space:]]*[{][[:space:]]*=[[:space:]]*$/) {
      return NF == 5 && $4 ~ /[.][0-9]+[.]/ ? "exact:" $4 : ""
    }
    if ($3 !~ /^[[:space:]]*[{][[:space:]]*>=[[:space:]]*$/) return ""
    lower = $4 ~ /[.][0-9]+[.]/ ? $4 : $4 ".0"

    if (NF == 7) {
      if ($5 !~ /^[[:space:]]*&[[:space:]]*<=?[[:space:]]*$/ ||
          $6 !~ /^[0-9]+[.][0-9]+([.][0-9]+)?$/) return ""
      upper = $6
      inclusive = $5 ~ /<=/
    }
    if (!within_upper(lower, upper, inclusive)) return ""
    if (preferred != "" && compare_versions(preferred, lower) >= 0 &&
        within_upper(preferred, upper, inclusive)) return "range:" preferred
    return "range:" lower
  }

  /^[[:space:]]*depends:[[:space:]]*\[[[:space:]]*$/ {
    sections++
    in_depends = 1
    next
  }
  in_depends && /^[[:space:]]*\][[:space:]]*$/ { in_depends = 0; next }
  in_depends && /^[[:space:]]*"ocaml"/ {
    count++
    version = select_compiler()
  }
  END {
    if (in_depends || sections != 1 || count != 1 || version == "") exit 1
    print version
  }
'
}

# Read only a literal OCAML_VERSION in the workflow's top-level env block.
read_ci_compiler() {
  LC_ALL=C awk -v quote="'" '
    /^env:[[:space:]]*$/ { in_env = 1; next }
    /^[^[:space:]#]/ { in_env = 0 }
    in_env && /^  OCAML_VERSION[[:blank:]]*:/ {
      count++
      sub(/^  OCAML_VERSION[[:blank:]]*:[[:space:]]*/, "")
      sub(/[[:space:]]*$/, "")
      if ($0 ~ /^".*"$/ || (substr($0, 1, 1) == quote && substr($0, length($0), 1) == quote)) {
        $0 = substr($0, 2, length($0) - 2)
      }
      if ($0 ~ /^[0-9]+[.][0-9]+[.][0-9]+$/) preferred = $0
    }
    END { if (count == 1 && preferred != "") print preferred }
  '
}

opam_source="$(cat)"
if ! selection="$(resolve_constraint "" <<<"$opam_source")"; then
  printf '%s\n' \
    'ERROR: could not select an OCaml compiler from cli/logseq-cli.opam. Use one exact version or an inclusive lower bound with an optional upper bound.' \
    'Choose a compatible exact X.Y.Z pin in cli/dune-project and regenerate cli/logseq-cli.opam, or extend scripts/resolve-ocaml-version.sh for the unsupported form.' >&2
  exit 1
fi

if [[ $selection == range:* && $# == 2 ]]; then
  workflow_path=.github/workflows/build-desktop-release.yml
  fallback_reason="No unique literal OCAML_VERSION found in $workflow_path"
  preferred=""
  if [[ $1 == --git ]]; then
    workflow_entry="$(git -C "$2" ls-tree --name-only HEAD -- "$workflow_path")"
    if [[ -n $workflow_entry ]]; then
      preferred="$(git -C "$2" show "HEAD:$workflow_path" | read_ci_compiler)"
    else
      fallback_reason="No $workflow_path at the selected revision"
    fi
  else
    workflow_file="$(mktemp)"
    trap 'rm -f "$workflow_file"' EXIT
    status="$(curl -sSL -o "$workflow_file" -w '%{http_code}' \
      "https://raw.githubusercontent.com/logseq/logseq/$2/$workflow_path")"
    case "$status" in
    200) preferred="$(read_ci_compiler <"$workflow_file")" ;;
    404) fallback_reason="No $workflow_path at the selected revision (HTTP 404)" ;;
    *)
      echo "ERROR: could not read $workflow_path for Logseq $2 (HTTP $status)." >&2
      exit 1
      ;;
    esac
  fi
  if [[ -z $preferred ]]; then
    printf '%s. Using lower bound %s.\n' "$fallback_reason" "${selection#*:}" >&2
  else
    selection="$(resolve_constraint "$preferred" <<<"$opam_source")"
    if [[ ${selection#*:} != "$preferred" ]]; then
      printf 'CI compiler %s falls outside the declared range. Using lower bound %s.\n' "$preferred" "${selection#*:}" >&2
    fi
  fi
fi
printf '%s\n' "${selection#*:}"
