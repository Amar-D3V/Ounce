#!/bin/sh
# Prints the key of the hosts that fit this checkout's committed sources: a hash of the trees a host is built from
# (nxnative's dm/, ounce/host, ounce/runtime). The hosts workflow publishes them on the release ounce-hosts-<key>; the
# app carries the key (nxnative/.ounce-host-key, ounce/python/install_in_app.sh) and downloads from that release.
# Usage: ounce/host/host_key.sh [commit]   (default HEAD)
set -eu
cd "$(dirname "$0")/../.."
C=${1:-HEAD}
for t in dm ounce/host ounce/runtime; do git rev-parse "$C:$t"; done | shasum | cut -c1-16
