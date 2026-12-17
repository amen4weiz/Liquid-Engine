#!/bin/bash
set -euo pipefail
if [[ $# != 1 || ! -d "$1/Contents/Resources" ]]; then
    echo "Usage: $0 path/to/Liquid Engine.app" >&2
    exit 2
fi
resources=$(cd "$1/Contents/Resources" && pwd)
cd "$(dirname "$0")/.."
mkdir -p "$resources/SteamSources" "$resources/ThirdParty"
cp ThirdParty/*.txt ThirdParty/README.md "$resources/ThirdParty/"
cp Steam/LICENSE "$resources/ThirdParty/DepotDownloader-GPL-2.0.txt"

# Include the matching library sources, including SteamKit's protocol definitions.
# The download cache is disposable. Never trust a cached file without hashing it.
python3 - "$resources/SteamSources" <<'PY'
import gzip
import hashlib
import json
from pathlib import Path, PurePosixPath
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

versions = {"SteamKit2": "3.2.0", "QRCoder": "1.6.0", "ZstdSharp.Port": "0.8.5",
            "protobuf-net": "3.2.52", "protobuf-net.Core": "3.2.52", "System.IO.Hashing": "9.0.4",
            "Microsoft.NET.ILLink.Tasks": "10.0.16"}
locked = json.loads(Path("Steam/packages.lock.json").read_text())["dependencies"]["net10.0"]
for package, version in versions.items():
    if locked[package]["resolved"] != version:
        sys.exit(f"Review ThirdParty and the source archive for {package} before packaging.")

# Commits come from the NuGet repository metadata, plus SteamKit's gitlink.
# Keep the library projects and build inputs, excluding unrelated utilities,
# tests, prebuilt executables and vendor trees for the upstream sample sites.
sources = [
    ("SteamRE/SteamKit", "c31ce16a766c35a0a3a94a6802f13e9bbd2a1281",
     "f26c3b08625e585f878a7bc9688461e444145e7df30ca409ee83e027d6a8c121",
     "SteamKit", ("SteamKit2/SteamKit2/", "Resources/ProtobufGen/", "Resources/SteamLanguage/",
                  "Resources/SteamLanguageParser/", "Resources/Misc/package_readme.md",
                  "Resources/Misc/steamkit_logo_128.png")),
    ("SteamDatabase/Protobufs", "eee0427c7faa1245d11e0b04811ba33ae04e9b4d",
     "495562f6dfbb4b712bd8466e6b1293f1e7ed5ae26463734ed38883ccb0ee2253",
     "SteamKit/Resources/Protobufs", ("",)),
    ("codebude/QRCoder", "bd980577640c47f8bb881cf24c8443415a579d36",
     "39b79f391b9d84fa512c53ab83434f63aced71898d476a1e01e09e72882a5418",
     "QRCoder", ("QRCoder/",)),
    ("oleg-st/ZstdSharp", "033a60cc132a437ff64467fd0a531b45638ce2f2",
     "e89da7c04dfe871369b2ee847150827f03c5582e201d094c5bd4ffaedb1ee8db",
     "ZstdSharp", ("src/ZstdSharp/",)),
    ("protobuf-net/protobuf-net", "f4db4afce39c3da09aac2c539df53452319c5983",
     "098157d283556fe0474ffbade773af3d6bb1bf42addd8057d09e83e425c1f64b",
     "protobuf-net", ("src/protobuf-net/", "src/protobuf-net.Core/", "src/Directory.",
                      "src/ProtoBuf.snk", "src/Shared.ruleset", "src/version.json", "src/readme.md")),
]
cache = Path(".build/steam-sources")
cache.mkdir(parents=True, exist_ok=True)

def verified(repo, commit, digest):
    archive = cache / (commit + ".tar.gz")
    if archive.is_file() and hashlib.sha256(archive.read_bytes()).hexdigest() == digest:
        return archive
    with TemporaryDirectory(dir=cache) as tmp:
        part = Path(tmp) / "download"
        subprocess.run(["curl", "-q", "-fsSL", "--proto", "=https", "--proto-redir", "=https",
                        "--connect-timeout", "15", "--max-time", "180", "--retry", "2",
                        f"https://codeload.github.com/{repo}/tar.gz/{commit}", "-o", str(part)], check=True)
        if hashlib.sha256(part.read_bytes()).hexdigest() != digest:
            sys.exit(f"Source digest mismatch for {repo} at {commit}")
        part.replace(archive)
    return archive

destination = Path(sys.argv[1]) / "Libraries.tar.gz"
with TemporaryDirectory(dir=destination.parent) as tmp:
    output = Path(tmp) / destination.name
    with gzip.GzipFile(str(output), "wb", mtime=0) as compressed, tarfile.open(fileobj=compressed, mode="w") as bundle:
        for repo, commit, digest, root, paths in sources:
            with tarfile.open(verified(repo, commit, digest), "r|gz") as source:
                for member in source:
                    if not member.isfile():
                        continue
                    _, _, path = member.name.partition("/")
                    if "/" in path and not path.startswith(paths):
                        continue
                    if not path or path.startswith("/") or ".." in PurePosixPath(path).parts:
                        sys.exit(f"Unexpected path in {repo}")
                    item = tarfile.TarInfo(root + "/" + path)
                    item.size = member.size
                    item.mode = member.mode & 0o755
                    bundle.addfile(item, source.extractfile(member))
    output.replace(destination)
PY
