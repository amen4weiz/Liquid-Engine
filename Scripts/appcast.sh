#!/bin/bash
# Run after build.sh to prepare the ZIP and signed appcast. Nothing is uploaded.
# --verify uses only the public key in Info.plist and needs no network access.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ -x /Library/Developer/CommandLineTools/usr/bin/swiftc ]]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
fi

[[ $# == 0 || ( $# == 1 && "$1" == --verify ) ]] || { echo "Usage: $0 [--verify]" >&2; exit 2; }
app="Liquid Engine.app"
value() { plutil -extract "$1" raw Info.plist; }
version=$(value CFBundleShortVersionString)
build=$(value CFBundleVersion)
minimum=$(value LSMinimumSystemVersion)
identifier=$(value CFBundleIdentifier)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$build" =~ ^[1-9][0-9]*$ ]]
[[ "$minimum" =~ ^[0-9]+(\.[0-9]+){1,2}$ && "$identifier" == local.liquidengine.wallpapers ]]
repo=amen4weiz/Liquid-Engine
[[ "$(value SUFeedURL)" == "https://raw.githubusercontent.com/$repo/main/appcast.xml" ]]
name="Liquid-Engine-$version-arm64.zip"
url="https://github.com/$repo/releases/download/v$version/$name"

mkdir -p .build/updater
stage=$(mktemp -d "$PWD/.build/updater/release.XXXXXX")
trap 'rm -rf "$stage"' EXIT

check_bundle() {
    local bundle="$1"
    local plist="$bundle/Contents/Info.plist"
    codesign --verify --deep --strict "$bundle"
    for field in CFBundleIdentifier CFBundleVersion CFBundleShortVersionString LSMinimumSystemVersion \
                 SUFeedURL SUPublicEDKey SUVerifyUpdateBeforeExtraction SURequireSignedFeed \
                 SURequireFeedBundleIdentifier SUSignedFeedFailureExpirationInterval; do
        if [[ "$(plutil -extract "$field" raw "$plist")" != "$(value "$field")" ]]; then
            echo "Bundle and Info.plist disagree on $field. Rebuild the app." >&2
            exit 1
        fi
    done
    otool -L "$bundle/Contents/MacOS/Liquid Engine" | grep -F '@rpath/Sparkle.framework/' >/dev/null
    [[ -x "$bundle/Contents/Frameworks/Sparkle.framework/Sparkle" ]]
}

verify() {
    swift Scripts/VerifyUpdate.swift "$1" "$2" "$url"
    # Do not unpack any bytes until both signatures have been validated.
    ditto -x -k "$2" "$stage/check"
    check_bundle "$stage/check/$app"
    echo "Verified signed appcast and archive for Liquid Engine $version ($build)."
}

if [[ "${1:-}" == --verify ]]; then
    verify appcast.xml "Release/$name"
    exit 0
fi

check_bundle "$app"
key="$HOME/.liquid-engine-release/ed25519.key"
public=$(swift Scripts/UpdateKey.swift --public)
if [[ "$public" != "$(value SUPublicEDKey)" ]]; then
    echo "The local signing key does not match SUPublicEDKey." >&2
    exit 1
fi
./Scripts/sparkle.sh --tools "$stage"
sign() { "$stage/bin/sign_update" --ed-key-file - "$@" < "$key"; }
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$name"
signature=$(sign -p "$stage/$name")
length=$(stat -f %z "$stage/$name")
date=$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')
cat > "$stage/appcast.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Liquid Engine</title>
    <sparkle:bundleIdentifier>$identifier</sparkle:bundleIdentifier>
    <item>
      <title>Liquid Engine $version</title>
      <pubDate>$date</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <enclosure url="$url" length="$length" type="application/octet-stream" sparkle:edSignature="$signature"/>
    </item>
  </channel>
</rss>
XML
sign "$stage/appcast.xml"
sign --verify "$stage/appcast.xml"
sign --verify "$stage/$name" "$signature"
verify "$stage/appcast.xml" "$stage/$name"
mkdir -p Release
mv "$stage/$name" "Release/$name"
(cd Release && shasum -a 256 "$name" > "$name.sha256")
mv "$stage/appcast.xml" appcast.xml
echo "Publish Release/$name at $url before committing appcast.xml to main."
