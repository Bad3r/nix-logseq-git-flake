#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! $2 =~ ^sha256-[A-Za-z0-9+/]{43}=$ ]]; then
  echo "Usage: seed-desktop.sh ARCHIVE SHA256_SRI" >&2
  exit 1
fi
archive=$1
hash=$2
payload="$(mktemp -d)"
trap 'rm -rf -- "$payload"' EXIT

tar -xzf "$archive" -C "$payload"
actual_hash="$(nix hash path --type sha256 --sri "$payload")"
if [[ $actual_hash != "$hash" ]]; then
  echo "Extracted desktop hash is $actual_hash, expected $hash" >&2
  exit 1
fi

# The desktop fetchzip derives its fixed-output path from the recursive hash
# and the name "source". Seed it before the release URL is available.
expected_path="$(nix-store --print-fixed-path --recursive sha256 "$hash" source)"
actual_path="$(nix store add --name source "$payload")"
if [[ $actual_path != "$expected_path" ]]; then
  echo "Desktop store path is $actual_path, expected $expected_path" >&2
  exit 1
fi
printf '%s\n' "$actual_path"
