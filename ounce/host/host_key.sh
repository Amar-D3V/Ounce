#!/bin/sh
# Prints the key of the hosts that fit this checkout's committed sources: a hash of the trees a host is built from
# (nxnative's dm/, ounce/host, ounce/runtime, and the engine patches ounce/patches). ounce/app/prepare.sh builds the host again when it changes; the app
# carries the key (nxnative/.ounce-host-key, ounce/python/install_in_app.sh) and unpacks its host again when it changes.
# Usage: ounce/host/host_key.sh [commit]   (default HEAD)
set -eu
cd "$(dirname "$0")/../.."
C=${1:-HEAD}
for t in dm ounce/host ounce/runtime ounce/patches; do git rev-parse "$C:$t"; done | shasum | cut -c1-16
