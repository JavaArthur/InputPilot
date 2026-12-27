#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/SettingsChecks.app"
target="$(uname -m)-apple-macosx13.0"
mkdir -p "$app/Contents/MacOS"
cp -R dist/InputPilot.app/Contents/{Info.plist,Resources} "$app/Contents/"
plutil -replace CFBundleIdentifier -string cn.aichanning.InputPilot.SettingsChecks "$app/Contents/Info.plist"
swiftc -target "$target" -whole-module-optimization -parse-as-library -emit-module -emit-object \
    -module-name InputPilotCore Sources/InputPilotCore/*.swift \
    -emit-module-path "$work/InputPilotCore.swiftmodule" -o "$work/InputPilotCore.o"
swiftc -target "$target" -I "$work" "$work/InputPilotCore.o" Sources/InputPilot/{AppModel,InputSources,AppChooser,SettingsView}.swift \
    scripts/SettingsChecks.swift -o "$app/Contents/MacOS/InputPilot"
codesign --force --sign - "$app"
"$app/Contents/MacOS/InputPilot" "$work" stale
"$app/Contents/MacOS/InputPilot" "$work" current
cmp "$work/stale.png" "$work/current.png"
echo "PASS sidebar uses the bundled icon even when AppKit has a stale icon"
