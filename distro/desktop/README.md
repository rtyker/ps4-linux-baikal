# PS4 Baikal desktop session

Default graphical session of the image: at boot the `ps4` user is logged in automatically into
X + Openbox on `tty7`, with the tint2 panel, the cyberpunk wallpaper, Bluetooth powered on, and Steam
started minimized in the tray.

| File | Role |
|---|---|
| `ps4-session.service` | `User=ps4`, `PAMName=login`, `TTYPath=/dev/tty7` → a real logind session on `seat0` (uaccess gives `ps4` the controllers, `uinput`, `hidraw` and sound without custom udev rules). Runs `startx -- /usr/lib/Xorg` (rootless). Wanted by `multi-user.target`. |
| `skel/` | User config: `.xinitrc` (→ `openbox-session`), Openbox (`autostart`, `rc.xml`, `menu.xml`, `environment`, Nord-Dark theme), tint2, dunst, GTK, qt5ct, rofi, volumeicon, xsettingsd, picom. Installed into `/etc/skel` and `/home/ps4`. |
| `bin/` | `rice-powermenu`, `rice-screenshot` → `/usr/local/bin`. |
| `wallpaper/` | `ps4-baikal-cyberpunk.png` (original artwork) and `make_wallpaper.py`, which regenerates it deterministically. |
| `emulators/` | `emulators.list` + `install-emulators.sh`: PCSX2 (PS2, pinned v2.8.2), DuckStation (PS1, rolling `latest`) and RMG (N64; Project64 is Windows-only, RMG is the Project64-style native emulator) as upstream AppImages in `/opt/emulators`, each checked against the sha256 GitHub publishes; `.desktop` launchers. Called by `install-desktop.sh` (needs network). RetroArch + N64/PS1 cores come from pacman. No ROMs or BIOS are shipped. |
| `packages.txt` | Packages the session needs; `01-build-image-7.0.sh` appends them to `PKGS`. |
| `install-desktop.sh <ROOTFS>` | Idempotent installer. The image build calls it; `ROOTFS=/` updates a live console. Files that differ are kept as `.bak-<timestamp>`. Disables `xorg-puro` and `lightdm`. |

## Implementation notes

1. **Do not start X through the setuid `Xorg.wrap`** (plain `startx`): glibc drops `LD_LIBRARY_PATH` for setuid
   programs, so X loads the stock `libgbm` with the patched Mesa backend from `GBM_BACKENDS_PATH`,
   `gbm_create_device` returns NULL and X falls back to ShadowFB (no glamor, no DRI3; Steam then warns
   "No DRI3 support"). The unit passes `/usr/lib/Xorg` explicitly.
2. **The login PAM stack grants an ambient `CAP_WAKE_ALARM`.** Steam's `bwrap` refuses to run with any
   capability ("Unexpected capabilities but not setuid") and Steam reports "requires user namespaces".
   The unit runs `setpriv --inh-caps=-all --ambient-caps=-all` before `startx`.
3. The console rootfs had `glibc` with 623 missing files (no locale sources), so `locale-gen` could not
   build `pt_BR.UTF-8`; reinstalling the same `glibc` version fixed it. The old `LOCPATH` hack in the
   user's home is no longer needed.

## Day-to-day

- Restart the session: `systemctl restart ps4-session` (closes every app of the session).
- Skip Steam at login: `touch ~/.no-steam-autostart`.
- Shortcuts (from `rc.xml`): `Super+Enter` terminal, `Super+D` apps, `Super+E` files, `Super+P` power menu,
  `Print` screenshot. Right click on the desktop opens the menu.
