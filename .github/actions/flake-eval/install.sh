#!/usr/bin/env bash
set -euo pipefail

git=$(command -v git)
repo=$1
sudo install -D -m 0755 "$(dirname "$0")/git-guard.sh" \
  /usr/local/libexec/review-git
printf '#!/bin/bash\nexec /usr/local/libexec/review-git %q %q "$@"\n' "$git" "$repo" |
  sudo tee /usr/local/bin/review-git >/dev/null
sudo chmod 0755 /usr/local/bin/review-git
review-git log -n 1 --oneline >/dev/null
