#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
if [ -x .tools/dotnet/dotnet ]; then
    export DOTNET_ROOT="$PWD/.tools/dotnet" DOTNET_CLI_HOME="$PWD/.tools/dotnet-home" NUGET_PACKAGES="$PWD/.tools/nuget"
    export PATH="$DOTNET_ROOT:$PATH"
fi
export DOTNET_NOLOGO=1 DOTNET_CLI_TELEMETRY_OPTOUT=1
if [ ! -f .build/Depot-src.tgz ]; then
    curl -fsSL --retry 2 -o .build/Depot-src.tgz.part https://codeload.github.com/SteamRE/DepotDownloader/tar.gz/refs/tags/DepotDownloader_3.4.0
    mv .build/Depot-src.tgz.part .build/Depot-src.tgz
fi
echo '2f09a0aaf003ee01fce44ec9acc0371441172e27d544eb7ccbe7974c01f47f42  .build/Depot-src.tgz' | shasum -c -
key="$(shasum -a 256 Steam/* Scripts/steam.sh .build/Depot-src.tgz | shasum -a 256 | cut -d' ' -f1)"
if [[ -f .build/steam/key && "$(cat .build/steam/key)" == "$key" && -x .build/steam/DepotDownloader ]] && codesign --verify .build/steam/DepotDownloader; then exit 0; fi
if ! command -v dotnet >/dev/null; then echo 'Install .NET 10 SDK for ARM64.' >&2; exit 1; fi
stage="$(mktemp -d "$PWD/.build/steam-src.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
tar -xzf .build/Depot-src.tgz --strip-components=1 -C "$stage"
python3 Steam/prepare.py "$stage/DepotDownloader"
project="$stage/DepotDownloader/DepotDownloader.csproj"
dotnet restore "$project" -r osx-arm64 -p:SelfContained=true -p:PublishSingleFile=true --locked-mode
dotnet publish "$project" -c Release -r osx-arm64 --no-restore --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=None -o "$stage/output"
codesign --force --sign - --timestamp=none "$stage/output/DepotDownloader"
codesign --verify --strict "$stage/output/DepotDownloader"
mkdir -p .build/steam
cp "$stage/output/DepotDownloader" "$stage/LICENSE" .build/steam/
echo "$key" > .build/steam/key
