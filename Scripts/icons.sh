#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then export DEVELOPER_DIR=/Library/Developer/CommandLineTools; fi
mkdir -p Icons .build
swiftc -swift-version 5 -target arm64-apple-macosx26.0 Scripts/Icon.swift -o .build/icon
.build/icon
for mode in Light Dark; do
    iconutil -c icns ".build/LiquidEngine$mode.iconset" -o "Resources/LiquidEngine$mode.icns"
done
