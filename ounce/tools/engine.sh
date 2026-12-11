#!/bin/sh
# Makes Ounce's engine: nxnative's tracked files at HEAD (everything but ounce/ and .github/) in a git repository of its
# own, with the patches of ounce/patches/nx2apple applied in the order of its series (git am -3). The checkout itself is
# never changed (zero-touch upstream). Made again only when HEAD's upstream trees or the patches change.
# Usage: ounce/tools/engine.sh <output dir>   (prints the engine's path, <output dir>/engine)
set -eu
ROOT=$(git -C "$(dirname "$0")" rev-parse --show-toplevel)
[ $# -eq 1 ] || { echo "usage: $0 <output dir>" >&2; exit 64; }
mkdir -p "$1"; E=$(cd "$1" && pwd)/engine
P=$ROOT/ounce/patches/nx2apple
UP=$(git -C "$ROOT" ls-tree --name-only HEAD | grep -vx 'ounce\|\.github')
KEY=$({ cat "$0"; for t in $UP; do git -C "$ROOT" rev-parse "HEAD:$t"; done; cat "$P/series"; for p in $(grep -v '^#' "$P/series"); do cat "$P/$p"; done; } | shasum | cut -c1-16)
if [ "$(cat "$E/.ounce-engine-key" 2>/dev/null)" = "$KEY" ]; then echo "$E"; exit 0; fi
rm -rf "$E.new"; mkdir -p "$E.new"
git -C "$ROOT" archive HEAD $UP | tar -x -C "$E.new"
cd "$E.new"
G="git -c user.name=ounce -c user.email=engine@ounce-nx.dev -c commit.gpgsign=false"
$G init -q; $G add -A; $G commit -q -m "nxnative $(git -C "$ROOT" rev-parse --short=12 HEAD)"
for p in $(grep -v '^#' "$P/series"); do
    $G am -3 -q "$P/$p" > /dev/null 2>&1 || { $G am --abort > /dev/null 2>&1; echo "engine: $p does not apply to this nxnative (see ounce/patches/README.md)" >&2; exit 1; }
done
# The patches it carries, as NX2Apple's scripts/patches.py lists them (build_ipa.sh: DMForkPatches in Info.plist)
grep -v '^#' "$P/series" | sed 's/\.patch$//' > dm/fork_patches.txt
$G add dm/fork_patches.txt; $G commit -q -m "ounce: the list of the engine's patches"
echo "$KEY" > .ounce-engine-key
cd /; rm -rf "$E"; mv "$E.new" "$E"
echo "$E"
