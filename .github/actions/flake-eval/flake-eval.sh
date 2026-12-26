#!/usr/bin/env bash
# flake-eval - pure evaluation of one attribute of a flake, for the review
# agents that action.yml in this directory installs it for.
#
# Usage:
#   flake-eval.sh <pinned-flake-url> [--json | --raw] <attribute> [<apply-expression>]
#
# The launcher fixes the commit. The agent supplies the attribute and optional
# apply expression without access to Nix's other command-line options.

set -euo pipefail

usage() {
  echo "usage: flake-eval [--json | --raw] <attribute> [<apply-expression>]" >&2
  exit 2
}

if [ "$#" -lt 1 ]; then
  usage
fi
flake=$1
shift

format=()
case "${1:-}" in
--json | --raw)
  format=("$1")
  shift
  ;;
esac

if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || [ -z "$1" ] || [[ $1 == -* ]]; then
  usage
fi

args=("${format[@]}")
if [ "$#" -eq 2 ]; then
  args+=(--apply "$2")
fi

exec env -i HOME="$HOME" PATH="$PATH" \
  timeout --kill-after=5s 120s nix eval --no-accept-flake-config \
  --no-update-lock-file --option allow-import-from-derivation false \
  "${args[@]}" -- "$flake#$1"
