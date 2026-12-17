#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="Liquid Engine.app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
mkdir -p Release .build
stage=$(mktemp -d "$PWD/.build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
base="Liquid-Engine-$version-arm64.dmg"
mkdir "$stage/files"
ditto "$app" "$stage/files/$app"
ln -s /Applications "$stage/files/Applications"
docs="$stage/files/Documentation"
mkdir -p "$docs"
cp README.md README.ru.md README.zh-Hans.md AI.md PRIVACY.md BUILDING.md "$docs/"
cp -R Docs Examples "$docs/"
# Keep the guides and examples offline. Link code references to the matching tag.
python3 - "$docs" "$version" <<'GUIDES'
import re, sys
from pathlib import Path
root = Path(sys.argv[1])
base = f"https://github.com/amen4weiz/Liquid-Engine/blob/v{sys.argv[2]}/"
for file in root.rglob("*.md"):
    def link(match):
        dest = match[1]
        if ":" in dest or (file.parent / dest.split("#")[0]).exists():
            return match[0]
        return "](" + base + dest + ")"
    file.write_text(re.sub(r"\]\(([^)]+)\)", link, file.read_text()))
GUIDES
hdiutil create -quiet -volname 'Liquid Engine' -srcfolder "$stage/files" -format UDZO "$stage/$base"
hdiutil verify -quiet "$stage/$base"
mv "$stage/$base" Release/
cd Release
shasum -a 256 "$base" | tee "$base.sha256"
