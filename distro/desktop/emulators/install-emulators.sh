#!/bin/bash
# Installs the standalone emulators of emulators.list into <ROOTFS>/opt/emulators, with a
# .desktop launcher each. Downloads from the GitHub release and verifies the sha256 digest that
# GitHub publishes for the asset; aborts on any mismatch. Idempotent: an installed AppImage whose
# hash already matches is kept. RetroArch and its cores come from pacman (see ../packages.txt).
#
#   install-emulators.sh <ROOTFS>     (use / for the running system)
set -euo pipefail

ROOTFS="${1:?usage: $0 <ROOTFS>   (use / for the running system)}"
ROOTFS="${ROOTFS%/}"
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$ROOTFS/opt/emulators"
APPS="$ROOTFS/usr/share/applications"
mkdir -p "$DEST" "$APPS"
: > "$DEST/VERSIONS.txt.new"

grep -Ev '^[[:space:]]*(#|$)' "$SRC/emulators.list" | while IFS='|' read -r id repo tag asset icon name comment; do
	echo "== $name ($repo $tag)"
	meta="$(curl -fsSL --retry 3 "https://api.github.com/repos/$repo/releases/tags/$tag")"
	read -r url digest < <(printf '%s' "$meta" | python3 -I -c '
import json, sys
rel = json.load(sys.stdin)
a = [x for x in rel["assets"] if x["name"] == sys.argv[1]]
if len(a) != 1 or not (a[0].get("digest") or "").startswith("sha256:"):
    sys.exit("asset or sha256 digest not found: " + sys.argv[1])
print(a[0]["browser_download_url"], a[0]["digest"][7:])
' "$asset")
	out="$DEST/$id.AppImage"
	if [ -f "$out" ] && [ "$(sha256sum "$out" | cut -d' ' -f1)" = "$digest" ]; then
		echo "  up to date"
	else
		curl -fL --retry 3 -o "$out.part" "$url"
		got="$(sha256sum "$out.part" | cut -d' ' -f1)"
		[ "$got" = "$digest" ] || { rm -f "$out.part"; echo "ERROR: sha256 mismatch for $asset ($got != $digest)" >&2; exit 1; }
		chmod 755 "$out.part"
		mv -f "$out.part" "$out"
		echo "  installed $out"
	fi
	echo "$id $tag $asset sha256:$digest" >> "$DEST/VERSIONS.txt.new"
	cat > "$APPS/ps4-$id.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=$name
Comment=$comment
Exec=/opt/emulators/$id.AppImage
Icon=$icon
Terminal=false
Categories=Game;Emulator;
EOF
done
mv -f "$DEST/VERSIONS.txt.new" "$DEST/VERSIONS.txt"
echo "OK: emulators in $DEST"
cat "$DEST/VERSIONS.txt"
