#!/bin/sh
# Xcode build phase of the Ounce app: puts the embedded Python and what it runs into the app bundle.
#   Ounce.app/python/lib/python3.x    the standard library (from Python.xcframework)
#   Ounce.app/python/app_packages     the packages built by build_ios_python.sh, and Ounce's own modules (ounce/bridge/python)
#   Ounce.app/nxnative                nxnative's build scripts and game profiles: the engine's (ounce/tools/engine.sh: nxnative
#                                     with ounce/patches applied) tracked files under scripts/ and dm/, without the Mac executables there
# Then Python's own helper (Python.xcframework/build/utils.sh) turns every extension module into a framework, as iOS
# requires, and signs it. capstone loads libcapstone with ctypes by file name: the app links that name to its framework
# at run time (ounce/app/Build/OuncePython.m), as the bundle holds no symbolic link (some sideloading apps turn one
# into a plain file).
# Environment (Xcode's): CODESIGNING_FOLDER_PATH, PROJECT_DIR, EFFECTIVE_PLATFORM_NAME, ARCHS, EXPANDED_CODE_SIGN_IDENTITY.
# OUNCE_PYTHON: the folder build_ios_python.sh wrote (Python.xcframework, app_packages).
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
: "${OUNCE_PYTHON:?set OUNCE_PYTHON (Local.xcconfig) to the folder ounce/python/build_ios_python.sh wrote}"
[ -d "$OUNCE_PYTHON/Python.xcframework" ] || { echo "error: $OUNCE_PYTHON/Python.xcframework is missing: run ounce/python/build_ios_python.sh $OUNCE_PYTHON" >&2; exit 1; }
APP=$CODESIGNING_FOLDER_PATH
# Ounce's engine: nxnative with NX2Apple's patches, in a copy beside the Python build (ounce/tools/engine.sh)
ENGINE=$("$REPO/ounce/tools/engine.sh" "$OUNCE_PYTHON/..")

# Packages, then Ounce's modules beside them
rm -rf "$APP/python/app_packages"
mkdir -p "$APP/python/app_packages"
rsync -a "$OUNCE_PYTHON/app_packages/" "$APP/python/app_packages/"
rsync -a --exclude __pycache__ "$REPO/ounce/bridge/python/" "$APP/python/app_packages/"
rsync -a --exclude __pycache__ "$HERE/app/" "$APP/python/app_packages/"

# nxnative's scripts and profiles: tracked files only (no work folders, no generated sources)
rm -rf "$APP/nxnative"
mkdir -p "$APP/nxnative"
(cd "$ENGINE" && git ls-files -z -- scripts dm \
    ':!:dm/tools/nx_extract_bin' ':!:dm/gfx/tools/dmsh_xlate_bin' ':!:dm/gfx/tools/spirv_cross_bin' \
    | rsync -a --from0 --files-from=- ./ "$APP/nxnative/")
# Mach-O files nxnative keeps for the Mac would make the app's signature check fail on the iPhone
find "$APP/nxnative" -type f -perm +111 -exec sh -c 'for f; do case $(head -c 4 "$f" | od -An -tx1 | tr -d " ") in cffaedfe|cafebabe|cefaedfe) rm "$f";; esac; done' sh {} +
# The Mac tools themselves, compressed (not Mach-O, so not signed): the app runs them in-process (OunceTools,
# OunceSpirvCross), but nxnative fingerprints them by their bytes (tool_lock.py), so ounce_build.py unpacks them into
# its working copy of nxnative. The rest of their folders comes along as it is.
rm -rf "$APP/nxnative-tools"
for t in dm/tools/nx_extract_bin/nx_extract dm/gfx/tools/dmsh_xlate_bin/dmsh_xlate dm/gfx/tools/spirv_cross_bin/spirv-cross; do
    mkdir -p "$APP/nxnative-tools/$(dirname "$t")"
    gzip -9 -n -c "$REPO/$t" > "$APP/nxnative-tools/$t.gz"
done
(cd "$ENGINE" && git ls-files -z -- dm/tools/nx_extract_bin dm/gfx/tools/dmsh_xlate_bin dm/gfx/tools/spirv_cross_bin \
    ':!:dm/tools/nx_extract_bin/nx_extract' ':!:dm/gfx/tools/dmsh_xlate_bin/dmsh_xlate' ':!:dm/gfx/tools/spirv_cross_bin/spirv-cross' \
    | rsync -a --from0 --files-from=- ./ "$APP/nxnative/")
# The commit the scripts come from (the app's DMCommit), and a stamp that tells ounce_build.py its working copy is current
(cd "$REPO" && git rev-parse --short=12 HEAD) > "$APP/nxnative/.nxnative-commit"
# The key of the host that fits these sources (the home screen unpacks the app's host again when it changes)
"$REPO/ounce/host/host_key.sh" > "$APP/nxnative/.ounce-host-key"
(cd "$REPO" && { git rev-parse HEAD; cat "$ENGINE/.ounce-engine-key"; git status --porcelain --untracked-files=no -- scripts dm | git hash-object --stdin; date +%s; }) | shasum | cut -c1-16 > "$APP/nxnative/.ounce-stamp"

# The standard library and the extension modules as frameworks (Python's helper expects the framework in PROJECT_DIR)
[ -e "$PROJECT_DIR/Python.xcframework" ] || ln -s "$OUNCE_PYTHON/Python.xcframework" "$PROJECT_DIR/Python.xcframework"
# An unsigned build (the IPA, CODE_SIGNING_ALLOWED=NO) has no identity: the frameworks are signed ad hoc, and the
# sideloading tool signs them again
export EXPANDED_CODE_SIGN_IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
export EXPANDED_CODE_SIGN_IDENTITY_NAME="${EXPANDED_CODE_SIGN_IDENTITY_NAME:-ad hoc}"
. "$OUNCE_PYTHON/Python.xcframework/build/utils.sh"
install_python Python.xcframework python/app_packages

# capstone: the binding opens libcapstone.so by file name (sys.platform 'ios'); the helper moved it into a framework and
# left capstone/lib/libcapstone.fwork, its path in the bundle, which the app links to at run time (LIBCAPSTONE_PATH)
CS=$APP/python/app_packages/capstone/lib
[ -f "$CS/libcapstone.fwork" ] || { echo "error: no capstone/lib/libcapstone.fwork" >&2; exit 1; }
rm -f "$CS/libcapstone.so"
