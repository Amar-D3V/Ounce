#!/bin/sh
# Builds OunceTools.framework: nxnative's nx_extract and dmsh_xlate as one iOS library (NativeAOT, ios-arm64), which the Ounce app embeds and the tool bridge
# calls (ounce_dotnet_run). Needs the .NET SDK 10 (dotnet on PATH, or in ~/.dotnet) and Xcode.
# Usage: ounce/dotnet/build_ios.sh <build folder>   → <build folder>/OunceTools.framework (intermediate files in <build folder>/dotnet)
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
[ $# -eq 1 ] || { echo "usage: $0 <build folder>" >&2; exit 64; }
mkdir -p "$1"; B=$(cd "$1" && pwd)
command -v dotnet > /dev/null || PATH=$HOME/.dotnet:$PATH
command -v dotnet > /dev/null || { echo "[RED] the .NET SDK 10 is needed (https://dot.net)" >&2; exit 1; }
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1

sha=$(python3 "$REPO/dm/gfx/tools/dmsh_chain.py" --xlate-source-sha)
W=$B/dotnet
dotnet publish "$HERE/OunceTools.csproj" -c Release -r ios-arm64 -nologo -v quiet \
    --artifacts-path "$W/artifacts" -o "$W/publish" "-p:XlateSourceSha=$sha" > "$W.log" 2>&1 \
    || { tail -30 "$W.log" >&2; echo "[RED] OunceTools did not build (log: $W.log)" >&2; exit 1; }

F=$B/OunceTools.framework
rm -rf "$F"; mkdir -p "$F"
cp "$W/publish/OunceTools.dylib" "$F/OunceTools"
install_name_tool -id @rpath/OunceTools.framework/OunceTools "$F/OunceTools"
sed -e 's/@NAME@/OunceTools/g' "$REPO/ounce/app/framework-Info.plist.in" > "$F/Info.plist"
echo "$sha" > "$W/xlate_source"   # build_ipa.sh checks it against the repository
echo "OunceTools.framework: $(wc -c < "$F/OunceTools" | tr -d ' ') bytes, dmsh_xlate source $sha"
