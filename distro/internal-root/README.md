# internal-root

Tools for running the Linux root filesystem from an ext4 image stored as a regular file inside the Orbis user
partition (`sda27`), without repartitioning. Python 3, standard library only. None of them writes to a disk: they
read, hash, verify, or write a file you name.

| File | What it does |
|---|---|
| `gen_pattern_image.py` | Streams a patterned image (index + nonce in every 512-byte sector) to stdout, for an FTP upload from the Orbis |
| `fibmap_table.py` | Turns the `FIBMAP` block list of that file into a dm-linear table |
| `verify_pattern_image.py` | Checks that every sector carries the right index and nonce, through the table or directly |
| `region_hash.py` | SHA-256 of the start of a device, ignoring the image's own blocks (proves nothing else changed) |
| `list_initramfs_segments.py` | Lists an initramfs segment by segment, the way the kernel unpacks it |
| `append_boot_fragment.py` | Appends the key, table and metadata to a copy of an initramfs (mode 600; refuses a path inside a git tree) |

At boot, the `ps4-internal-root` hook (`../initcpio/`) checks the table checksum, the UFS2 magic and the ext4 UUID,
maps the image through `dm-crypt` → `dm-linear` as `/dev/mapper/ps4root`, and falls back to `root=LABEL=psxitarch`
(USB) if anything fails. `../deploy-boot-ftp-7.0.sh <TAG> --internal-root` uses these tools to build the initramfs.

**The drive key is secret.** Never put it in git, in `boot_referencia/`, in a log or in a message.
