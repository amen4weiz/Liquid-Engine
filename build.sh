#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
if [[ -x .tools/cargo/bin/cargo ]]; then
    export CARGO_HOME="$PWD/.tools/cargo"
    export RUSTUP_HOME="$PWD/.tools/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
mkdir -p .build
if ! command -v cargo >/dev/null; then echo 'Install Rust stable with cargo first.' >&2; exit 1; fi
./Scripts/steam.sh
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
output="Liquid Engine.app"
bundle=".build/$output"
mkdir -p "$bundle/Contents/"{MacOS,Resources}
cp Info.plist "$bundle/Contents/"
cp -R Resources/* "$bundle/Contents/Resources/"
./Scripts/sparkle.sh "$bundle"
style="$(defaults read -g AppleIconAppearanceTheme 2>/dev/null || echo RegularLight)"
mode=Light
if [[ "$style" == *Dark ]] || [[ "$style" == *Automatic && "$(defaults read -g AppleInterfaceStyle 2>/dev/null || true)" == Dark ]]; then mode=Dark; fi
cp "Resources/LiquidEngine$mode.icns" "$bundle/Contents/Resources/LiquidEngine.icns"
cp .build/steam/DepotDownloader "$bundle/Contents/MacOS/DepotDownloader"
cp .build/steam/LICENSE "$bundle/Contents/Resources/DepotDownloader-LICENSE.txt"
echo 'Modified SteamRE DepotDownloader 3.4.0 (GPL v2). Original sources https://github.com/SteamRE/DepotDownloader/tree/DepotDownloader_3.4.0. Liquid Engine adaptations are included in SteamSources.' > "$bundle/Contents/Resources/DepotDownloader-Source.txt"
mkdir -p "$bundle/Contents/Resources/SteamSources/Steam" "$bundle/Contents/Resources/SteamSources/Scripts" "$bundle/Contents/Resources/SteamSources/.build"
cp Steam/* "$bundle/Contents/Resources/SteamSources/Steam/"
cp Scripts/steam.sh "$bundle/Contents/Resources/SteamSources/Scripts/"
cp .build/Depot-src.tgz "$bundle/Contents/Resources/SteamSources/.build/"
./Scripts/steam-notices.sh "$bundle"
swiftc -warnings-as-errors -swift-version 5 -target arm64-apple-macosx26.0 -O -whole-module-optimization \
    -F "$bundle/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    Sources/*.swift Engine/target/release/libliquid_engine_scene.a -o "$bundle/Contents/MacOS/Liquid Engine"
./Scripts/mcp.sh "$bundle/Contents/MacOS/LiquidEngineMCP"
codesign --verify "$bundle/Contents/MacOS/DepotDownloader"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --deep --strict "$bundle"
if [[ -e "$output" ]]; then
    if [[ "$(plutil -extract CFBundleIdentifier raw "$output/Contents/Info.plist")" != local.liquidengine.wallpapers ]]; then
        echo 'A different Liquid Engine.app exists.' >&2; exit 2
    fi
    mv "$output" ".build/previous-$$.app"
fi
mv "$bundle" "$output"
if [[ -d ".build/previous-$$.app" ]]; then rm -rf ".build/previous-$$.app"; fi
echo "$PWD/Liquid Engine.app"
