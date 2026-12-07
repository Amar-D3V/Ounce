#!/bin/sh
# Generates the Ounce app's Xcode project here and opens it: choose your iPhone as the run destination, then Run
# (Cmd-R). The signing team comes from Local.xcconfig (DEVELOPMENT_TEAM), so regenerating keeps it. The project is
# generated, not committed.
set -eu
cd "$(dirname "$0")"
[ -f Local.xcconfig ] || cp Local.xcconfig.example Local.xcconfig   # set DEVELOPMENT_TEAM there once
xcodegen generate -q
open Ounce.xcodeproj
