#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
if [[ -x .tools/cargo/bin/cargo ]]; then
    export CARGO_HOME="$PWD/.tools/cargo" RUSTUP_HOME="$PWD/.tools/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
fi
mkdir -p .build
work=$(mktemp -d "$PWD/.build/qa.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cargo test --manifest-path Engine/Cargo.toml --locked --offline
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
function compile_test() {
    swiftc Sources/Localization.swift -warnings-as-errors -swift-version 5 -target arm64-apple-macosx26.0 "$@"
}
for kind in Library Power; do
    compile_test "Sources/$kind.swift" "Tests/${kind}Tests.swift" -o "$work/$kind"
    "$work/$kind"
done
compile_test Sources/{Library,Workshop}.swift Tests/WorkshopTests.swift -o "$work/workshop"
"$work/workshop" "$@"
compile_test Sources/{Library,Workshop,SteamFavorites,Downloads,SteamKeychain,SteamBridge}.swift Tests/FavoritesTests.swift -o "$work/favorites"
"$work/favorites" "$@"
compile_test Sources/{Library,Scene,SceneMotion,SceneText,SceneDial,SceneParticles,SceneFilters,SceneAccents,SceneLight,WebProperties,InfoButton,GraphicsSettings}.swift Tests/SceneTests.swift Engine/target/release/libliquid_engine_scene.a -o "$work/scene"
"$work/scene"
bin="$work/Fixture.app/Contents/MacOS"
mkdir -p "$bin" "$work/private"
compile_test Sources/SceneFilters.swift Tests/SceneFilterTests.swift -o "$work/filters"
"$work/filters"
compile_test Sources/{SceneText,SceneDial}.swift Tests/SceneDialTests.swift -o "$work/dials"
"$work/dials"
compile_test Sources/{GraphicsSettings,SceneParticles}.swift Tests/SceneParticleTests.swift -o "$work/particles"
CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$work/particles"
cp Tests/FixtureWriter.sh "$bin/DepotDownloader"
chmod +x "$bin/DepotDownloader"
cp Resources/aurora.mp4 "$work/sample.mp4"
compile_test Sources/{Library,Workshop,Downloads,DownloadQueue,SteamKeychain}.swift Tests/ImportDownload.swift -o "$bin/Fixture"
CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$bin/Fixture"
bin="$work/Bridge.app/Contents/MacOS"
mkdir -p "$bin"
cp Tests/SteamBridgeFixture.sh "$bin/DepotDownloader"
chmod +x "$bin/DepotDownloader"
compile_test Sources/{Library,Workshop,Downloads,SteamKeychain,SteamBridge}.swift Tests/SteamBridgeTests.swift -o "$bin/Bridge"
CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$bin/Bridge"
scene_sources=(Sources/{Library,Scene,SceneText,SceneDial,SceneParticles,SceneFilters,SceneAccents,SceneLight,SceneMotion,CoastRenderer,LiveRenderer,WebProperties,InfoButton,GraphicsSettings}.swift Engine/target/release/libliquid_engine_scene.a)
for kind in Live SceneMotion SceneText; do
    compile_test "${scene_sources[@]}" "Tests/${kind}Tests.swift" -o "$work/$kind"
    "$work/$kind"
done
compile_test Sources/{Library,WebProperties,InfoButton}.swift Tests/WebPropertiesTests.swift -o "$work/web"
"$work/web"
effect_sources=(Sources/{PhotoFraming,NeuralUpscale,Weather,Snowfall,Effects,Overlay,Studio,StudioArt,StudioColor,StudioText}.swift)
cp Resources/SnowCrystal*.png "$work/"
compile_test Sources/{PhotoFraming,NeuralUpscale}.swift Tests/NeuralTests.swift -o "$work/neural"
"$work/neural"
for kind in Photo Effects Overlay; do
    compile_test "${effect_sources[@]}" Sources/GraphicsSettings.swift "Tests/${kind}Tests.swift" -o "$work/$kind"
    "$work/$kind"
done
for kind in StudioArt StudioText; do
    compile_test Sources/StudioColor.swift "Sources/$kind.swift" "Tests/${kind}Tests.swift" -o "$work/$kind"
    "$work/$kind"
done
for kind in Studio StudioRecipe; do
    compile_test "${effect_sources[@]}" Sources/{GraphicsSettings,StudioDocument,StudioRecipe,StudioInbox}.swift "Tests/${kind}Tests.swift" -o "$work/$kind"
    CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$work/$kind"
done
if [[ " $* " == *" --mcp "* ]]; then
    ./Scripts/mcp.sh "$work/LiquidEngineMCP"
    python3 Tests/MCPTests.py "$work/LiquidEngineMCP"
fi
compile_test Sources/VideoFrameRate.swift Tests/VideoRateTests.swift -o "$work/video-rate"
"$work/video-rate"
compile_test Sources/{PinImage,PinMedia}.swift Tests/PinMediaTests.swift -o "$work/pin-media"
"$work/pin-media"
for kind in PinPool PinFeed PinFeedLoader PinHistory PinReaction; do
    compile_test Sources/{PinImage,PinMedia,PinPool,PinFeed,PinFeedLoader,PinHistory,PinReaction}.swift "Tests/${kind}Tests.swift" -o "$work/$kind"
    CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$work/$kind"
done
compile_test Sources/{PinImage,PinMedia,PinActions,PinFeed,PinFeedLoader,PinReaction,Pinterest}.swift Tests/PinterestTests.swift -o "$work/pinterest"
if [[ " $* " == *" --live "* ]]; then
    "$work/pinterest" --public
else
    "$work/pinterest"
fi
if [[ " $* " == *" --spaces "* ]]; then
    compile_test "${effect_sources[@]}" "${scene_sources[@]}" Sources/{Desktop,VideoFrameRate}.swift Tests/Spaces.swift -o "$work/spaces"
    "$work/spaces"
fi
if [[ " $* " == *" --desktop "* || " $* " == *" --photo-fit-only "* ]]; then
    compile_test "${effect_sources[@]}" "${scene_sources[@]}" Sources/{Desktop,VideoFrameRate}.swift Tests/DesktopTests.swift -o "$work/desktop"
    "$work/desktop" "$@"
fi
if [[ " $* " == *" --energy "* ]]; then
    compile_test -O "${effect_sources[@]}" "${scene_sources[@]}" Sources/{Desktop,VideoFrameRate}.swift Tests/Energy.swift -o "$work/energy"
    "$work/energy"
fi
if [[ " $* " == *" --qr "* ]]; then
    bin="$work/Connection.app/Contents/MacOS"
    mkdir -p "$bin"
    cp "Liquid Engine.app/Contents/MacOS/DepotDownloader" "$bin"
    compile_test Sources/{Library,Workshop,Downloads,SteamKeychain,SteamBridge}.swift Tests/Connection.swift -o "$bin/Connection"
    CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$bin/Connection"
fi
if [[ " $* " == *" --app "* ]]; then
    bin="$work/Integration.app/Contents/MacOS"
    mkdir -p "$bin"
    plist="$work/Integration.app/Contents/Info.plist"
    plutil -create xml1 "$plist"
    plutil -insert CFBundleExecutable -string Integration "$plist"
    plutil -insert CFBundleIdentifier -string "local.liquidengine.qa.$(uuidgen)" "$plist"
    plutil -insert CFBundlePackageType -string APPL "$plist"
    cp -R Resources "$work/Integration.app/Contents/Resources"
    app_sources=()
    for file in Sources/*.swift; do
        if [[ "$file" != Sources/LiquidEngine.swift && "$file" != Sources/Localization.swift ]]; then app_sources+=("$file"); fi
    done
    compile_test "${app_sources[@]}" Tests/{AppTests,LocalizationTests,PinRotationTests,PinMenuTests,QuickApplyTests,LibraryRemovalTests,AdvancedGraphicsTests,EffectBudgetTests,WorkshopDetailTests}.swift Engine/target/release/libliquid_engine_scene.a -o "$bin/Integration"
    for pass in 1 2; do
        CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$bin/Integration" -AppleLanguages "(ru)" "$@"
    done
    for language in en zh-Hans ru; do
        CFFIXED_USER_HOME="$work/private" HOME="$work/private" "$bin/Integration" -interfaceLanguage "$language" --locale-check "$language" "$@"
    done
fi
