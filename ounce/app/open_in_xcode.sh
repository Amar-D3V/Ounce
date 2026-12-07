#!/bin/sh
# Generates the Ounce app's Xcode project here and opens it: pick your team under Signing & Capabilities, choose
# your iPhone as the run destination, then Run (Cmd-R). The project is generated, not committed.
set -eu
cd "$(dirname "$0")"
xcodegen generate -q
open Ounce.xcodeproj
