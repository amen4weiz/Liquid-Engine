#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Digest of the official macOS binary, including the Sparkle signing tools.
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
cache="$PWD/.build/updater"
name="Sparkle-$version.tar.xz"
archive="$cache/$name"
mkdir -p "$cache"
stage=$(mktemp -d "$cache/sparkle.XXXXXX")
trap 'rm -rf "$stage"' EXIT

if [[ ! -f "$archive" ]]; then
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --retry 2 --connect-timeout 15 --max-time 180 \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$name" -o "$stage/$name"
    archive="$stage/$name"
fi
if [[ "$(shasum -a 256 "$archive" | cut -d ' ' -f1)" != "$digest" ]]; then
    echo "Sparkle archive failed SHA-256 verification. Check $cache/$name." >&2
    exit 1
fi
# Always extract from the verified archive, even for cached builds. Never
# execute a stale signing tool or merge old framework contents with new ones.
if [[ "${1:-}" == --tools ]]; then
    [[ $# == 2 && -d "$2" && ! -e "$2/bin" ]]
    tar -xJf "$archive" -C "$2" ./bin/sign_update
else
    [[ $# == 1 && -d "$1/Contents/Resources" ]]
    tar -xJf "$archive" -C "$stage" ./Sparkle.framework ./LICENSE
    codesign --verify --deep --strict "$stage/Sparkle.framework"
    frameworks="$1/Contents/Frameworks"
    mkdir -p "$frameworks"
    if [[ -e "$frameworks/Sparkle.framework" ]]; then
        mv "$frameworks/Sparkle.framework" "$stage/previous.framework"
    fi
    mv "$stage/Sparkle.framework" "$frameworks/"
    cp "$stage/LICENSE" "$1/Contents/Resources/Sparkle-LICENSE.txt"
fi
if [[ "$archive" == "$stage/$name" ]]; then mv "$archive" "$cache/"; fi
