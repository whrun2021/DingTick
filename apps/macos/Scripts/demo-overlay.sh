#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --target DingTickCore
bin="$(swift build --show-bin-path)"
swiftc -default-isolation MainActor -I "$bin/Modules" "$bin"/DingTickCore.build/*.swift.o \
    Sources/DingTick/AttendanceOverlayController.swift Scripts/OverlayDemo/main.swift -o "$bin/OverlayDemo"
"$bin/OverlayDemo" "$@"
