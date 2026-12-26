#!/usr/bin/env bash
# Strip the job token before Claude can read the runner's Nix configuration.
set -euo pipefail

for config in "$@"; do
  if [[ -e $config || -L $config ]]; then
    config=$(realpath -e -- "$config")
    test -f "$config"
    sed -i '/access-tokens/d' "$config"
    status=0
    grep -q 'access-tokens' "$config" || status=$?
    if [[ $status != 1 ]]; then
      echo "::error::could not verify token removal in $config"
      exit 1
    fi
  fi
done
