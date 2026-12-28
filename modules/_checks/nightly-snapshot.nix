{ pkgs }:
pkgs.runCommand "logseq-nightly-snapshot"
  {
    nativeBuildInputs = [
      pkgs.jq
      pkgs.diffutils
    ];
  }
  ''
    set -euo pipefail
    mkdir -p data patches modules/_packages/logseq-cli
    manifest=data/logseq-nightly.json
    solve=modules/_packages/logseq-cli/opam-defs.json
    export LOGSEQ_REV=1111111111111111111111111111111111111111
    export LOGSEQ_VERSION=alpha+nightly.20261223 NIGHTLY_TAG=nightly-macos-20261222-1-1
    export ASSET_URL_AARCH64_DARWIN="https://example.invalid/logseq-$LOGSEQ_VERSION.tar.gz"
    export ASSET_SHA256_AARCH64_DARWIN=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAE=
    export PUBLISHED_AT=2026-12-23T00:00:01Z
    update() { bash ${../../scripts/update-darwin.sh}; }

    jq -n --arg rev "$LOGSEQ_REV" '{
      logseqRev: $rev, cliOpamDefsRev: $rev,
      assets: {"x86_64-linux": {}, "aarch64-linux": {}},
      patches: [{file:"logseq-example.patch", cli:true}]
    }' > "$manifest"
    echo original > "$solve"
    echo first > patches/logseq-example.patch
    cp "$manifest" original.json
    update
    cmp original.json "$manifest"
    cmp "$solve" data/darwin/opam-defs.json
    cmp patches/logseq-example.patch data/darwin/patches/logseq-example.patch
    jq -e '
      .logseqRev == env.LOGSEQ_REV and .cliOpamDefsRev == .logseqRev and
      .cliVersion == env.LOGSEQ_VERSION and .logseqVersion == .cliVersion and
      (.assets | keys) == ["aarch64-darwin"] and
      (.assets["aarch64-darwin"].url | contains("%2B"))
    ' data/darwin/logseq-nightly.json

    # A later Linux solve and patch removal must leave the last Mac pair usable.
    cp -R data/darwin saved
    next=2222222222222222222222222222222222222222
    jq --arg rev "$next" '.logseqRev = $rev | .cliOpamDefsRev = $rev | .patches = []' \
      original.json > "$manifest"
    echo replacement > "$solve"
    rm patches/logseq-example.patch
    if update 2>diagnostic; then
      echo "Accepted an old archive against a newer CLI" >&2
      exit 1
    fi
    grep -F "Mac archive revision does not match" diagnostic
    diff -r saved data/darwin
    export LOGSEQ_REV="$next"
    update
    cmp "$solve" data/darwin/opam-defs.json
    test ! -e data/darwin/patches/logseq-example.patch
    touch "$out"
  ''
