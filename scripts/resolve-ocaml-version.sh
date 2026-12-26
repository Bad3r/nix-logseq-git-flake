#!/usr/bin/env bash
set -euo pipefail

# Read the Dune-generated dependency from stdin. Older revisions declare the
# compiler used by their CI as a lower bound.
if ! version="$(LC_ALL=C awk '
  /^[[:space:]]*depends:[[:space:]]*\[[[:space:]]*$/ { in_depends = 1; next }
  in_depends && /^[[:space:]]*\][[:space:]]*$/ { in_depends = 0; next }
  in_depends && /^[[:space:]]*"ocaml"([[:space:]]|[{]|$)/ {
    count++
    if ($0 ~ /^[[:space:]]*"ocaml"[[:space:]]*[{][[:space:]]*(=|>=)[[:space:]]*"[0-9]+\.[0-9]+\.[0-9]+"[[:space:]]*[}][[:space:]]*$/) {
      match($0, /[0-9]+\.[0-9]+\.[0-9]+/)
      version = substr($0, RSTART, RLENGTH)
    }
  }
  END {
    if (in_depends || count != 1 || version == "") exit 1
    print version
  }
')"; then
  echo 'ERROR: cli/logseq-cli.opam depends must contain one OCaml constraint of the form "ocaml" {= "X.Y.Z"} or "ocaml" {>= "X.Y.Z"}' >&2
  exit 1
fi
printf '%s\n' "$version"
