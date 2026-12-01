# Kernel 7.0 — Baikal

Builds the Linux kernel **7.0.8-Strawberry-Baikal-+** for PS4 consoles with the Baikal southbridge (tested on a
PS4 Pro). The distro that runs on top of it lives in [`../distro/`](../distro/).

## Build

```bash
cd kernel
sudo ./00-build-kernel-7.0.sh <TAG>
```

A read-only preflight checks the tools (`clang`, `ld.lld`, `ccache`, `zstd`, `pahole`, `flex`...), free space
(≥ 10 GiB), the patches, `config` and the firmware files, and stops early with a clear message.

The script:
1. resets the local kernel tree in `kernel_build_7.0/` (not versioned) on branch `baikal/7.0.8-Stable`; if the tree
   is missing it stops and explains how to restore it from a snapshot;
2. applies the patches in `patches/` with `git apply --check` and stops on any failure (no silent fallback);
3. copies `drivers_mts/{mts.c,mts.h,mtsx.c,mtsx_desc.h}` into `drivers/net/ethernet/sony/` — `mtsx` is the working
   Ethernet driver (`CONFIG_MTSX=m`), `mts` is the older cold-init driver kept blacklisted;
4. checks that every file in `CONFIG_EXTRA_FIRMWARE` exists;
5. builds the kernel and the modules (`LLVM=1`, no LTO);
6. writes `../distro/boot_referencia/bzImage-7.0-<TAG>` and `config-7.0-<TAG>`;
7. saves a snapshot of the patched source tree in `snapshots/kernel-src-<DATE>-<TAG>.tar.zst`.

`../distro/boot_referencia/` is the only place where per-tag boot artifacts live: this build writes there and the
distro reads from there (`PS4_BOOT_REF` overrides the path). It is build output and is not versioned.

## Restoring the tree from a snapshot

```bash
tar -I 'zstd -d' -xf snapshots/kernel-src-<DATE>-<TAG>.tar.zst
cd kernel_build_7.0
make -j2 LLVM=1 CC="ccache clang" ARCH=x86_64 prepare
```

Never run `git checkout -- .` in a restored tree: the patch changes are not committed in its `.git`, and a broad
checkout silently reverts them. Quick check: `grep -c ahci_baikal_start_poll_timer drivers/ata/libahci.c` must
print `2`.

## Contents

| Path | What it is |
|---|---|
| `00-build-kernel-7.0.sh` | The only kernel build script (never run `make` in the tree by hand) |
| `config` | Base kernel configuration |
| `patches/` | All kernel changes, as patches applied by the build |
| `drivers_mts/` | Baikal Gigabit Ethernet drivers: `mtsx.c`/`mtsx_desc.h` (working) and `mts.c`/`mts.h` (legacy) |

## Rules

- Every kernel change is a patch: edit the tree, build the touched file alone, `git diff HEAD -- <files> >
  patches/<name>.patch`, check `git apply --check` on a clean tree, then run the build.
- No inline heredoc/`sed` in the build script to inject code into the kernel tree.
