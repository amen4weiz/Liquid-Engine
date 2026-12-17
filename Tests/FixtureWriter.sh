#!/bin/bash
set -eu
# Offline-only replacement for the bundled helper. All input here is synthetic.
[[ "$#" == 2 && "$1" == download && "$2" =~ ^[0-9]+$ ]]
[[ "$PWD" -ef "$HOME" && "$HOME" == "$CFFIXED_USER_HOME" && "$XDG_DATA_HOME" == "$HOME" ]]
[[ "$DOTNET_BUNDLE_EXTRACT_BASE_DIR" == "$HOME" && -p /dev/stdin ]]
# Close stdin before a large write to exercise the broken-pipe path.
if [[ "$2" == 9004 ]]; then exit 20; fi
IFS= read -r payload
[[ "$payload" == '{"username":"fixture-user","token":"synthetic-only"}' ||
   "$payload" == '{"token":"synthetic-only","username":"fixture-user"}' ]]
unset payload
if IFS= read -r extra || [[ -n "$extra" ]]; then exit 97; fi
case "$2" in
    9001) exit 20 ;;
    9002) exit 21 ;;
    9003) exit 42 ;;
esac
mkdir -p files
echo "Logged on"
echo "Downloaded 52.51%"
echo "Downloaded 1%" >&2
echo '{"title":"Аврора","type":"video","file":"loop.mp4"}' > files/project.json
if [[ "$2" == 12345 || "$2" == 12346 ]]; then
    cp "$(dirname "$0")/../../../sample.mp4" files/loop.mp4
fi
