# ULLI USB-less Linux Installer

A GUI tool to install a second Linux distro alongside your existing one —
**no USB drive required**.

## Running

Right click on ulli-linux.py, then click properties, and then, under the permissions tab check "Allow this file to run as a program". Then double click on the .py and click "Run in Terminal"

Alternatively just run this code in your terminal, in the same folder you downloaded to:

sudo python3 ulli-linux.py



---

Supports:
| Choice | Result |
|---|---|
| Linux Mint 27 "Adrien" | Installed completely from ULLI |
| Use existing ISO file: CurcumaOS 1.0 | Installed completely from ULLI |
| Use existing ISO file: Fedora, Ubuntu, Kubuntu, Debian Live and others | Starts as a live system with its own installer |

---

### Linux Mint 27 and CurcumaOS  →  Installed completely
1. ULLI asks for the account, language, time zone, keyboard and file system.
2. It makes room as described below and creates a **1 GB EFI partition** and the
   **system partition**.
3. It runs the installer of the image in a separate namespace, then adds a
   firmware entry with its name. Your current system and its boot loader stay.
4. After the next restart you log in to the finished system.

The details of the last installation are in
`~/.cache/linux-installer/ulli-install.log`.

### Linux Mint 27  →  Erase the entire disk from memory
The disk plan of the disk you are using offers this as an extra choice. ULLI
adds a one-time firmware entry and restarts. The installer is loaded into
memory (6 GB needed), erases **the whole disk with your current system and all
files**, and installs Linux Mint 27. ULLI names the disk and asks first, and you
can cancel until the restart. Needs UEFI and `efibootmgr`; not possible if the
current system is encrypted or on LVM or RAID.

### btrfs  →  Shrink + new partition
If your root filesystem is **btrfs**, the installer:
1. Shrinks the btrfs filesystem online (no unmount needed).
2. Creates two new partitions in the freed space:
   - A **7 GB FAT32** boot partition containing the live ISO files.
   - An **unformatted** partition for the target distro's installer to use.
3. Sets a GRUB entry for the new partition.
4. On reboot you boot the live environment from the FAT32 partition and
   run the distro's installer, which will automatically find the
   unformatted partition.

---

## Requirements

```bash
# Debian / Ubuntu / Mint
sudo apt install python3 python3-gi gir1.2-gtk-3.0 gir1.2-vte-2.91 \
                 parted btrfs-progs dosfstools e2fsprogs \
                 squashfs-tools rsync grub-common p7zip-full

# Fedora
sudo dnf install python3 python3-gobject gtk3 \
                 parted btrfs-progs dosfstools e2fsprogs \
                 squashfs-tools rsync grub2-tools p7zip
```

---

## Command-line flags

| Flag | Description |
|---|---|
| `--check-deps` | Check for required tools without launching the GUI |

---

## Notes

- The ISO is cached in `~/.cache/linux-installer/` so a re-run won't
  re-download it unless the checksum fails.
- SHA-256 checksums are verified for all official ISOs.
- The **Delete ISO after installation** checkbox removes the cache file
  once copying is complete.
- Fedora's hybrid ISO is extracted with `7z`; all boot config `LABEL=`
  references are patched to match the `LINUX_LIVE` FAT32 volume label.
