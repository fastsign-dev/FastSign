#!/bin/sh
# Third-party files FastSign ships (Settings > Acknowledgements).
#   scripts/third-party.sh                  check the vendored ElleKit against its pins and the licence copies against
#                                           their sources (bin/build runs this)
#   scripts/third-party.sh fetch-ellekit    download the pinned ElleKit .deb, check it and extract CydiaSubstrate
#                                           and LICENSE into FastSign/Sources/FastSign/ElleKit
# Updating ElleKit: read the new release, set VERSION and the three sums, run fetch-ellekit, then the engine tests,
# bin/build and a tweaked app on a device.
set -eu
VERSION=1.1.3
URL=https://ellekit.space/pool/ellekit_${VERSION}_iphoneos-arm64.deb
DEB_SHA256=b6fa34a45629f1eba602678d3322ad06d077b52e015223f99a989883652b277b
DYLIB_SHA256=7d8d26bb357a1d8b5e43ff6f9898ea0df04f7c32d82396162c8ac669caa4cf2a
LICENSE_SHA256=ac3842df55783a43c093806730c480cecdd3c011dfb7fd001ec1ed5258fb0c08

repo=$(cd "$(dirname "$0")/.." && pwd)
elle=$repo/FastSign/Sources/FastSign/ElleKit
notices=$repo/FastSign/Sources/FastSign/Notices
sum() { echo "$1  $2" | sha256sum -c --quiet - >/dev/null 2>&1 || { echo "third-party: $2 doesn't match its pinned SHA-256 ($1)" >&2; exit 1; }; }
same() { cmp -s "$1" "$2" || { echo "third-party: $2 differs from $1 (copy it again)" >&2; exit 1; }; }

case "${1:-check}" in
check)
  sum "$DYLIB_SHA256" "$elle/CydiaSubstrate"
  sum "$LICENSE_SHA256" "$elle/LICENSE"
  same "$repo/FastSign/Sources/ZSign/upstream/LICENSE" "$notices/zsign.txt"
  same "$repo/FastSign/Vendor/openssl/LICENSE.txt" "$notices/OpenSSL.txt"
  same "$repo/FastSign/Vendor/FilePickerFixer/LICENSE" "$notices/FilePickerFixer.txt"
  burrow=$repo/FastSign/Sources/Burrow
  { cat "$burrow/NOTICE"; printf '\n----\n\n'; cat "$burrow/LICENSE"; } | cmp -s - "$notices/Burrow.txt" ||
    { echo "third-party: $notices/Burrow.txt differs from Burrow's NOTICE and LICENSE (copy them again)" >&2; exit 1; }
  echo "third-party: ElleKit $VERSION and licence copies match"
  ;;
fetch-ellekit)
  # The download is untrusted until its sum matches: its own empty folder, read only by deb_extract.py (python -I).
  mkdir -p "$repo/build"
  work=$(mktemp -d "$repo/build/ellekit-fetch.XXXXXX")
  trap 'rm -rf "$work"' EXIT
  mkdir -p "$work/dl"
  curl -fsSL --proto '=https' --max-time 120 -o "$work/dl/ellekit.deb" "$URL"
  sum "$DEB_SHA256" "$work/dl/ellekit.deb"
  python3 -I "$repo/scripts/deb_extract.py" "$work/dl/ellekit.deb" ./var/jb/usr/lib/libellekit.dylib "$work/CydiaSubstrate"
  python3 -I "$repo/scripts/deb_extract.py" "$work/dl/ellekit.deb" ./var/jb/usr/share/doc/ellekit/LICENSE "$work/LICENSE"
  sum "$DYLIB_SHA256" "$work/CydiaSubstrate"
  sum "$LICENSE_SHA256" "$work/LICENSE"
  mkdir -p "$elle"
  install -m644 "$work/CydiaSubstrate" "$elle/CydiaSubstrate"
  install -m644 "$work/LICENSE" "$elle/LICENSE"
  echo "third-party: ElleKit $VERSION extracted into $elle"
  ;;
*) echo "usage: scripts/third-party.sh [check|fetch-ellekit]" >&2; exit 2 ;;
esac
