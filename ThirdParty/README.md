# Third-party components

The Steam helper runs as a separate process. Its upstream license and the notices in this directory apply to their respective components. Each source link below identifies the version used for this build.

## Steam helper

[DepotDownloader 3.4.0](https://github.com/SteamRE/DepotDownloader/tree/DepotDownloader_3.4.0) is copyright © 2025 SteamRE Team. Its GNU GPL version 2 text is in `Steam/LICENSE` in the source tree and `DepotDownloader-GPL-2.0.txt` in the app’s ThirdParty directory.

Liquid Engine modified the helper on December 16, 2026. The changes target .NET 10, add a QR sign-in and Workshop list interface, pass session data through pipes, disable the helper’s account file, and report download progress. The helper is provided without warranty. The app includes the upstream archive, the changes and the build scripts.

| Component | Source | License and notices |
| --- | --- | --- |
| SteamKit2 3.2.0 | [SteamRE/SteamKit](https://github.com/SteamRE/SteamKit/tree/c31ce16a766c35a0a3a94a6802f13e9bbd2a1281) | LGPL 2.1, `SteamKit2-LGPL-2.1.txt`, `SteamKit2-Copyright.txt`, `SteamKit2-Notices.txt` |
| SteamKit protocol definitions | [SteamDatabase/Protobufs](https://github.com/SteamDatabase/Protobufs/tree/eee0427c7faa1245d11e0b04811ba33ae04e9b4d) | Unlicense, `Steam-Protobufs-License.txt` |
| QRCoder 1.6.0 | [codebude/QRCoder](https://github.com/codebude/QRCoder/tree/bd980577640c47f8bb881cf24c8443415a579d36) | MIT, `QRCoder-License.txt` |
| protobuf-net and protobuf-net.Core 3.2.52 | [protobuf-net/protobuf-net](https://github.com/protobuf-net/protobuf-net/tree/f4db4afce39c3da09aac2c539df53452319c5983) | Apache 2.0, `protobuf-net-Copyright.txt`, `Apache-2.0.txt` |
| ZstdSharp.Port 0.8.5 | [oleg-st/ZstdSharp](https://github.com/oleg-st/ZstdSharp/tree/033a60cc132a437ff64467fd0a531b45638ce2f2) | MIT, `ZstdSharp-License.txt` |
| Zstandard 1.5.6, the basis for ZstdSharp | [facebook/zstd](https://github.com/facebook/zstd/tree/v1.5.6) | BSD, `Zstandard-License.txt` |
| System.IO.Hashing 9.0.4 | [dotnet/runtime](https://github.com/dotnet/runtime/tree/f57e6dc747158ab7ade4e62a75a6750d16b771e8/src/libraries/System.IO.Hashing) | MIT, `System.IO.Hashing-License.txt`, `System.IO.Hashing-Notices.txt` |
| .NET runtime 10.0.16 for macOS arm64 | [dotnet/dotnet](https://github.com/dotnet/dotnet/tree/70751fcf866e05a69b085a8d9e233b5da81aef80) | MIT, `DotNet-License.txt`, `DotNet-Notices.txt` |

## Rebuild or relink the helper

Copy `Liquid Engine.app/Contents/Resources/SteamSources` to a writable folder, including its hidden `.build` directory. From that copy, run the commands below with Python 3, the .NET 10 SDK for Apple silicon and Apple’s command line tools. NuGet access is needed on the first build.

```sh
bash Scripts/steam.sh
```

The script checks the original archive’s SHA-256, applies `Steam/prepare.py` and restores dependencies from `Steam/packages.lock.json`. The output is `.build/steam/DepotDownloader`.

The app also includes `SteamSources/Libraries.tar.gz` with the SteamKit2, QRCoder, ZstdSharp and protobuf-net library projects. SteamKit’s generated C# files, schema submodule and generators are included. The source packaging script verifies the upstream archive digests and keeps the library build inputs. The upstream projects’ published strong-name files are part of those inputs.

To relink with your own SteamKit2 changes, run the following in a fresh copy of the same folder. Edit the extracted SteamKit2 source before the final two commands. The local project reference replaces the NuGet package, so this build restores a new dependency graph in the working copy.

```sh
tar -xzf Libraries.tar.gz
mkdir -p helper
tar -xzf .build/Depot-src.tgz -C helper --strip-components=1
python3 Steam/prepare.py helper/DepotDownloader
project=helper/DepotDownloader/DepotDownloader.csproj
dotnet remove "$project" package SteamKit2
dotnet add "$project" reference SteamKit/SteamKit2/SteamKit2/SteamKit2.csproj
dotnet publish "$project" -c Release -r osx-arm64 --self-contained true \
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o output
codesign --force --sign - --timestamp=none output/DepotDownloader
```

## Other components

The application’s `Contents/Resources` directory also contains notices for [FSRCNN](https://github.com/Saafke/FSRCNN_Tensorflow/tree/6a4812c4ef1c4f5947d79beafa32a05a6eb4a94d), [EffectsLibrary](https://github.com/GetStream/effects-library/tree/eaf607ba6d02eabc54a6936858e51a3d0b608f7c), the [Seasons snow sprites](https://github.com/michaeldpj/mac-screensaver/tree/69792a8f7e5b730bf89b80d776f3b06fc8aa0915) and, in builds with automatic updates, [Sparkle](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0).
