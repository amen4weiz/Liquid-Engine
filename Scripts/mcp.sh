#!/bin/bash
set -euo pipefail
out="${1:?Usage: Scripts/mcp.sh output-path}"
[[ "$out" == /* ]] || out="$PWD/$out"
cd "$(dirname "$0")/.."
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
swiftc -warnings-as-errors -O -whole-module-optimization -swift-version 5 -target arm64-apple-macosx26.0 \
    Sources/{Localization,PhotoFraming,NeuralUpscale,Weather,Snowfall,GraphicsSettings,Effects,Overlay,Studio,StudioArt,StudioColor,StudioText,StudioDocument,StudioRecipe,StudioInbox}.swift \
    MCP/{Preview,Server}.swift -o "$out"
codesign --force --sign - --timestamp=none "$out"
codesign --verify --strict "$out"
