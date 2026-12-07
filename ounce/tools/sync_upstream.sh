#!/bin/sh
# Bring nxnative's latest main into Ounce: fetch the upstream remote, merge it, then check that no nxnative file
# differs from upstream (check_untouched.py). Ounce never edits upstream files, so the merge has no conflicts;
# if it has one, something under an upstream path was changed by mistake and the merge is aborted.
# Usage: ounce/tools/sync_upstream.sh [upstream branch, default main]
set -eu
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
cd "$ROOT"
BRANCH=${1:-main}
git remote get-url upstream > /dev/null 2>&1 || git remote add upstream https://github.com/seedds/nxnative.git
git remote set-url --push upstream DISABLED   # Ounce never pushes to nxnative
[ -z "$(git status --porcelain)" ] || { echo 'FAIL: the working tree has changes; commit or stash them first' >&2; exit 1; }
git fetch upstream "$BRANCH"
before=$(git rev-parse HEAD)
if ! git merge --no-edit -m "upstream: merge nxnative $(git rev-parse --short "upstream/$BRANCH")" "upstream/$BRANCH"; then
    git merge --abort
    echo 'FAIL: the merge conflicted, so an upstream file was changed in Ounce; run ounce/tools/check_untouched.py' >&2
    exit 1
fi
python3 ounce/tools/check_untouched.py --upstream "upstream/$BRANCH"
echo "nxnative commits merged: $(git rev-list --count "$before..HEAD")"
