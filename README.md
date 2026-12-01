# PS4 Linux — Baikal

Linux running natively on PlayStation 4 hardware with the **Baikal** southbridge (developed and tested on a
PS4 Pro), loaded via `kexec` from a jailbreak payload — with no dependency on Sony software after the handoff.

> ⚠️ **Requires an already jailbroken PS4 on a compatible firmware.** This project neither teaches nor provides a
> jailbreak. For educational and research use in embedded systems.

The repository has two parts: [`kernel/`](kernel/) builds the Baikal kernel 7.0 (patches and drivers) and
[`distro/`](distro/) builds the Arch Linux image that boots on the console.

## Highlights

- **PS4 Pro GPU in Neo mode, 36 compute units.** OpenGL 4.5 and Vulkan 1.3 (RADV) with a patched Mesa; long stress
  runs with no GPU hangs and correct pixels.
- **Ready-to-use desktop.** Boots straight into a logged-in X + Openbox session with a tint2 panel and a cyberpunk
  wallpaper; controllers, the Steam virtual pad and sound work out of the box; Bluetooth on by default; Steam starts in
  the tray. RetroArch (no ROMs), PCSX2, DuckStation and RMG (N64) are preinstalled.
- **Runs entirely from the internal disk, no USB.** The root filesystem is an ext4 image inside the Orbis user
  partition, mapped by an initramfs hook with automatic fallback to a USB root; games and saves are untouched.
- **Internal SATA disk** working through a polling fallback, and the Orbis partitions mount read-only with the
  user's own EAP key.
- **Wired Ethernet (`eth0`)** with the in-house `mtsx` driver: real MAC, DHCP, verified transfers.
- **HDMI** at 1080p@60 through the Panasonic MN864729 bridge; the picture comes back by itself after unplugging and
  replugging the cable.
- **In-house Baikal drivers:** `baikal-memory` (SPM/DDR3), the southbridge DMA engine (`baikal-dmac`) and swap on the
  SPM (`baikal-spm-blk`).
- **Correct time at boot** (the payload passes the Orbis clock on the command line) and NTP afterwards.
- **Wi-Fi, Bluetooth (controllers and audio), USB 3.0, SD/MMC, KVM** and full power-off.
- **Lean kernel:** no LTO, ~10.7 MB `bzImage`, `tsc=reliable`.

## What is left to do

- **`kexec` handoff fails intermittently** (about 1 launch in 5), always right after the jump to the new kernel.
- **Desktop session:** confirm it on several cold boots; test the Bluetooth controller and audio inside the session;
  rebuild the image with the session and the emulators.
- **Games:** frame rate is limited by a single CPU thread (about 25–30 FPS in combat in heavy titles); stutter while
  DXVK compiles shaders; tight memory (2 GB VRAM).
- **GPU (Neo):** exact CMASK (P16 tiling) and HTILE addressing to bring back fast clear and Hi-Z; GPU VM faults in some
  game sessions; `d32s8` render-to-fetch wrong on tiny mips; GPU recovery not validated.
- **Display:** the internal DisplayPort link logs `clock recovery failed` (picture is fine); green tint on HDMI after X
  starts in some boots; corrupted frames if HDMI is replugged with a game open.
- **HDMI audio** not re-tested.
- **Storage:** slow writes on the internal HDD; USB Streams/UAS on the PS4 xHCI not investigated.
- **Baikal HPET clocksource / watchdog** patches are applied but disabled (black screen when enabled).
- **SPM swap** service not installed in the internal-disk image.

## Build

```bash
# 1) Kernel
cd kernel && sudo ./00-build-kernel-7.0.sh <TAG>

# 2) Distro (Arch host, or ./scripts/build-image-docker.sh <TAG> elsewhere)
cd ../distro
sudo ./01-build-image-7.0.sh <TAG>           # Arch rootfs + initramfs
sudo ./02-burn-image-7.0.sh /dev/sdX "" <TAG> # partitions and writes a USB drive (label psxitarch)
sudo ./deploy-boot-7.0.sh <TAG>              # or only replace the boot files
./deploy-boot-ftp-7.0.sh <TAG>               # or upload the boot files to the console's internal disk
```

Local, never-versioned settings live in `.localdev/` (see `.localdev/user_config.env.example`): an extra user and its
SSH key, the Wi-Fi network of the image (`.localdev/wifi.env` with `WIFI_SSID`/`WIFI_PSK`) and the internal-disk EAP
key (`.localdev/ps4-keys/eap_hdd_key.bin`, 32 bytes, dumped from your own console).

Details: [`kernel/README.md`](kernel/README.md) and [`distro/README.md`](distro/README.md).

## Legal notice

Research on hardware the author owns. The repository does not include Sony firmware, keys or proprietary binaries —
only the Linux kernel patches, in-house drivers, build scripts and configuration. GPU firmware files are the ones
already used by the PS4 Linux community.
