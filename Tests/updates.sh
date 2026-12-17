#!/bin/bash
# Run after the first build to reuse the verified Sparkle download. Creates
# only an isolated test app, key pair and archive. No update check or install.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi
root="$PWD"
work=$(mktemp -d "$root/.build/updater/test.XXXXXX")
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/"{home,Scripts,.build/updater}
cp Scripts/{appcast.sh,sparkle.sh,UpdateKey.swift,VerifyUpdate.swift} "$work/Scripts/"
cp .build/updater/Sparkle-*.tar.xz "$work/.build/updater/"
cp Info.plist "$work/"
cd "$work"
export HOME="$work/home" CFFIXED_USER_HOME="$work/home"
app="Liquid Engine.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
./Scripts/sparkle.sh "$app"
public=$(swift Scripts/UpdateKey.swift --create)
[[ "$public" == "$(swift Scripts/UpdateKey.swift --create)" ]]
[[ "$(stat -f %Lp "$HOME/.liquid-engine-release/ed25519.key")" == 600 ]]
plutil -replace SUPublicEDKey -string "$public" Info.plist
cp Info.plist "$app/Contents/"
swiftc -warnings-as-errors -swift-version 5 -target arm64-apple-macosx26.0 \
    -F "$app/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
    "$root/Sources/Updates.swift" "$root/Tests/UpdateTests.swift" -o "$app/Contents/MacOS/Liquid Engine"
codesign --force --sign - --timestamp=none "$app"
"$app/Contents/MacOS/Liquid Engine"
./Scripts/appcast.sh
mv "$HOME/.liquid-engine-release" "$work/private"
./Scripts/appcast.sh --verify
if ./Scripts/appcast.sh >/dev/null 2>&1; then echo 'Signed without the private key' >&2; exit 1; fi
cp appcast.xml valid.xml
sed 's/Liquid Engine/Liquid Test/' valid.xml > appcast.xml
if ./Scripts/appcast.sh --verify >/dev/null 2>&1; then echo 'Accepted a changed feed' >&2; exit 1; fi
mv valid.xml appcast.xml
printf 'X' | dd of="$(echo Release/*.zip)" bs=1 count=1 conv=notrunc 2>/dev/null
if ./Scripts/appcast.sh --verify >/dev/null 2>&1; then echo 'Accepted a changed ZIP' >&2; exit 1; fi
echo "Updater defaults, key isolation, bundle, feed, ZIP and tamper checks passed."
