#!/usr/bin/env bash
set -euo pipefail

# Stable keys invalidate only actions consuming Bazel's stable-status.txt.
commit=$(git rev-parse --verify HEAD)
changes=$(git status --porcelain)
dirty=false
if [[ -n "$changes" ]]; then
    dirty=true
fi
printf 'STABLE_GRPC_LITE_COMMIT %s\nSTABLE_GRPC_LITE_DIRTY %s\n' "$commit" "$dirty"
