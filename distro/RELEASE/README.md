# RELEASE

Local folder for promoted builds (not versioned). Each `<TAG>/` holds the four boot artifacts that the kernel build
writes in `distro/boot_referencia/` — `bzImage-7.0-<TAG>`, `config-7.0-<TAG>`, `bootargs-7.0-<TAG>.txt`,
`initramfs-7.0-<TAG>.cpio.gz` — plus a link to the rootfs tarball and `sha256sums.txt`.

```bash
sudo ./kernel/00-build-kernel-7.0.sh <TAG>     # build
sudo ./distro/deploy-boot-7.0.sh <TAG>         # test on the console
./distro/scripts/promote-release.sh <TAG>      # promote once it works
```

Only promote a tag that was tested on a real console. Published binaries go to the GitHub releases page, not into
the git tree.
