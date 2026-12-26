#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
swiftc -O -whole-module-optimization -parse-as-library -emit-module -emit-object \
    -module-name InputPilotCore Sources/InputPilotCore/*.swift \
    -emit-module-path "$work/InputPilotCore.swiftmodule" -o "$work/InputPilotCore.o"
swiftc -O -I "$work" "$work/InputPilotCore.o" Sources/InputPilot/{AppModel,InputSources}.swift \
    scripts/AdapterChecks.swift -o "$work/AdapterChecks"
"$work/AdapterChecks"
