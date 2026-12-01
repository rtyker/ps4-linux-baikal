#!/bin/bash
# Installs the PS4 Baikal desktop session into a rootfs (or the running system with ROOTFS=/).
# Single source used by distro/01-build-image-7.0.sh and for updating a live console.
#
#   install-desktop.sh <ROOTFS>
#
# What it does (idempotent):
#   - ps4-session.service: auto-login of ps4 into X + Openbox on tty7 (logind session on seat0)
#   - disables xorg-puro.service and lightdm.service if present
#   - user config (Openbox, tint2, dunst, GTK, rofi...) into /etc/skel and /home/ps4
#     (files that differ are kept as <file>.bak-<timestamp>)
#   - wallpaper in /usr/share/backgrounds/ps4-baikal, helpers in /usr/local/bin
#   - Bluetooth adapter powered on by default (AutoEnable=true)
#   - standalone emulators in /opt/emulators (emulators/install-emulators.sh, needs network)
# Packages are NOT installed here: see packages.txt (the build adds them to PKGS).
set -euo pipefail

ROOTFS="${1:?usage: $0 <ROOTFS>   (use / for the running system)}"
ROOTFS="${ROOTFS%/}"
SRC="$(cd "$(dirname "$0")" && pwd)"
STAMP="$(date +%Y%m%d-%H%M%S)"
R() { echo "${ROOTFS}$1"; }

[ -d "$(R /etc)" ] || { echo "ERROR: $ROOTFS does not look like a rootfs" >&2; exit 1; }
PS4_UID="$(awk -F: '$1=="ps4"{print $3}' "$(R /etc/passwd)")"
PS4_GID="$(awk -F: '$1=="ps4"{print $4}' "$(R /etc/passwd)")"
[ -n "$PS4_UID" ] || { echo "ERROR: user ps4 does not exist in $ROOTFS" >&2; exit 1; }

# Copies $1 to $2; if $2 exists and differs, keeps a backup.
put() {
	local src="$1" dst="$2" mode="$3"
	mkdir -p "$(dirname "$dst")"
	if [ -e "$dst" ] && ! cmp -s "$src" "$dst"; then
		cp -a "$dst" "$dst.bak-$STAMP"
		echo "  backup: $dst.bak-$STAMP"
	fi
	install -m "$mode" "$src" "$dst"
}

echo "== session service"
put "$SRC/ps4-session.service" "$(R /etc/systemd/system/ps4-session.service)" 644
SYSTEMCTL=(systemctl)
[ "$ROOTFS" = "" ] || SYSTEMCTL=(systemctl --root="$ROOTFS")
for u in xorg-puro.service lightdm.service; do
	if [ -e "$(R /etc/systemd/system/$u)" ] || [ -e "$(R /usr/lib/systemd/system/$u)" ]; then
		"${SYSTEMCTL[@]}" disable "$u" 2>/dev/null || true
		echo "  disabled $u"
	fi
done
# display-manager.service alias may point to lightdm from an older image.
rm -f "$(R /etc/systemd/system/display-manager.service)"
"${SYSTEMCTL[@]}" enable ps4-session.service
if [ -e "$(R /usr/lib/systemd/system/bluetooth.service)" ]; then
	"${SYSTEMCTL[@]}" enable bluetooth.service
else
	echo "  WARNING: bluetooth.service missing (bluez not installed?)"
fi

echo "== Bluetooth on by default"
MAINCONF="$(R /etc/bluetooth/main.conf)"
if [ -f "$MAINCONF" ]; then
	if ! grep -q '^AutoEnable=true' "$MAINCONF"; then
		sed -i 's/^#AutoEnable=true$/AutoEnable=true/' "$MAINCONF"
	fi
	grep -q '^AutoEnable=true' "$MAINCONF" || { echo "ERROR: could not set AutoEnable=true in $MAINCONF" >&2; exit 1; }
else
	echo "  WARNING: $MAINCONF missing (bluez not installed?)"
fi

echo "== wallpaper and helpers"
put "$SRC/wallpaper/ps4-baikal-cyberpunk.png" "$(R /usr/share/backgrounds/ps4-baikal/ps4-baikal-cyberpunk.png)" 644
for f in "$SRC"/bin/*; do
	put "$f" "$(R /usr/local/bin/$(basename "$f"))" 755
done

echo "== user config (/etc/skel and /home/ps4)"
HOMEDIR="$(R /home/ps4)"
mkdir -p "$HOMEDIR"
(cd "$SRC/skel" && find . -type f) | while read -r rel; do
	rel="${rel#./}"
	mode=644
	case "$rel" in .xinitrc | .config/openbox/autostart) mode=755 ;; esac
	put "$SRC/skel/$rel" "$(R /etc/skel/$rel)" "$mode"
	put "$SRC/skel/$rel" "$HOMEDIR/$rel" "$mode"
	# Fix ownership of the file and of every directory created under the home.
	d="$rel"
	chown "$PS4_UID:$PS4_GID" "$HOMEDIR/$rel"
	while [ "$d" != "." ] && [ "$d" != "$(dirname "$d")" ]; do
		d="$(dirname "$d")"
		[ "$d" = "." ] || chown "$PS4_UID:$PS4_GID" "$HOMEDIR/$d"
	done
done

echo "== emulators (PCSX2, DuckStation, RMG; RetroArch comes from pacman)"
"$SRC/emulators/install-emulators.sh" "${ROOTFS:-/}"

echo "== locale pt_BR (rofi/GTK abort without it)"
if [ -z "$ROOTFS" ] && ! locale -a 2>/dev/null | grep -qi '^pt_BR\.utf8$'; then
	locale-gen
fi

echo "OK: desktop installed in ${ROOTFS:-/}"
