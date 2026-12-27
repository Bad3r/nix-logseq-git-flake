#!/usr/bin/env bash
# Run in the same checkout that built the Mac archive. Keep its CLI inputs
# together even after Linux advances the solve or drops an upstream patch.
set -euo pipefail

: "${LOGSEQ_REV:?must be set}"
: "${LOGSEQ_VERSION:?must be set}"
: "${NIGHTLY_TAG:?must be set}"
: "${PUBLISHED_AT:?must be set}"
: "${ASSET_URL_AARCH64_DARWIN:?must be set}"
: "${ASSET_SHA256_AARCH64_DARWIN:?must be set}"

base=data/logseq-nightly.json
dest=data/darwin
if ! jq -e --arg rev "$LOGSEQ_REV" '
  .logseqRev == $rev and .cliOpamDefsRev == $rev and ($rev | test("^[0-9a-f]{40}$"))
' "$base" >/dev/null; then
  echo "Mac archive revision does not match the CLI source and opam solve" >&2
  exit 1
fi
if [[ ! $ASSET_SHA256_AARCH64_DARWIN =~ ^sha256-[a-zA-Z0-9+/]{43}=$ ]]; then
  echo "Invalid Mac archive hash" >&2
  exit 1
fi

snapshot="$(mktemp -d)"
trap 'rm -rf "$snapshot"' EXIT
jq --arg tag "$NIGHTLY_TAG" --arg published "$PUBLISHED_AT" \
  --arg version "$LOGSEQ_VERSION" --arg url "${ASSET_URL_AARCH64_DARWIN//+/%2B}" \
  --arg hash "$ASSET_SHA256_AARCH64_DARWIN" '
  .tag = $tag | .publishedAt = $published |
  .assets = {"aarch64-darwin": {url: $url, sha256: $hash}} |
  .logseqVersion = $version | .cliVersion = $version
' "$base" >"$snapshot/logseq-nightly.json"
cp modules/_packages/logseq-cli/opam-defs.json "$snapshot/"
mkdir "$snapshot/patches"
jq -r '.patches[] | select(.cli) | .file' "$base" >"$snapshot/files"
while IFS= read -r file; do
  [[ $file =~ ^logseq-[A-Za-z0-9._-]+\.patch$ ]] || exit 1
  cp "patches/$file" "$snapshot/patches/"
done <"$snapshot/files"

mkdir -p "$dest/patches"
cp "$snapshot/"*.json "$dest/"
for patch in "$dest"/patches/logseq-*.patch; do
  if [[ -f $patch && ! -f "$snapshot/patches/${patch##*/}" ]]; then
    rm "$patch"
  fi
done
cp -R "$snapshot/patches/." "$dest/patches/"
