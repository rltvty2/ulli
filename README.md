# ULLI:    USB-less Linux Installer

**Donations/tips:** [https://ko-fi.com/rltvty](https://ko-fi.com/rltvty)

**Bitcoin donations:** bc1qwgwq2y083mvmhaezwky7mknnnqq567hmrpt47r

**Website:** [https://rltvty.net/installlinux.html](https://rltvty.net/installlinux.html)

**Codeberg mirror:** https://codeberg.org/rltvty/ulli

Install a bootable Linux partition to your hard drive without a USB stick or manual BIOS configuration.

> **⚠️ WARNING, BETA SOFTWARE** — Modifies your disk's partition table and UEFI boot configuration. Errors during this process may leave your system unbootable and require manual recovery. In the rare situation where this could occur, most windows installations can be fully recovered by typing bcdboot C:\Windows and then hitting Enter in the command prompt in the Windows recovery environment. Back up your data before use. Use at your own risk.

---

Acknowledgement: AI (mostly Claude) was used in the development of this software. That being said I always test before releasing code.

For those who do not want to use a program with AI generated source code, I'm also working on ULLI-organic, a non-AI version, which can be found here: [https://github.com/rltvty2/ulli-organic](https://github.com/rltvty2/ulli-organic)

## Running under Linux

Download `ulli-linux.py`, right click on `ulli-linux.py`, click properties, and then, under the permissions tab check "Allow this file to run as a program". Then double click on the `.py` and click "Run in Terminal".

Alternatively just run this code in your terminal, in the same folder you downloaded to:

```
sudo python3 ulli-linux.py
```

## Running under Windows

Download `ulli-windows.zip`, extract all files, right click on `run-ulli-windows.bat`, and then run the program as administrator.

Alternatively you can turn off smart app control under windows security, and then simply double click on `run-ulli-windows.bat` to run the program.

---

## rEFInd

ULLI includes an option to install the boot manager rEFInd (https://www.rodsbooks.com/refind/). This requires disabling secure boot.


## Important Notes

- You may have to disable bitlocker/decrypt your hard drive to use this software. Windows 11 also encrypts new partitions by itself; ULLI decrypts the boot partition it creates, because boot loaders cannot read it otherwise. Your Windows drive stays as it is.

- You may have to disable Secure Boot in the BIOS depending on your computer. Linux Mint 27 and CurcumaOS start with Secure Boot on if the firmware trusts the certificate "Microsoft Corporation UEFI CA 2011". Some newer laptops don't, or have it switched off under a name like "Microsoft 3rd Party UEFI CA". ULLI checks this first and changes nothing if the system could not start. Save your BitLocker recovery key before you change such a setting.

- ULLI offers two choices: **Linux Mint 27 Cinnamon**, installed completely from ULLI, or **Use existing ISO file** for everything else. With the second one, select a file you already have, for example Fedora, Ubuntu, Kubuntu, Debian Live or CurcumaOS. Fedora images need different start options; ULLI recognizes them by their contents, whatever the file is called.

- ulli attempts to set Linux as the default boot entry automatically, but this doesn't work on all systems. You may have to select Linux as the default boot option in the BIOS. The BIOS is accessible during startup by pressing F2, DEL, F10, ESC, F1, F12, or F11. Refer to your PC or motherboard's documentation for more information.

---

## Linux Mint 27 and CurcumaOS: complete installation from ULLI

These two need no live system and no second installer. ULLI asks for your name, user name, password, language, time zone, keyboard and file system, shows the disk plan, and installs the finished system.

- **Under Linux** the installation runs while you keep using your computer. Untick "Update GRUB and restart" if you want to restart later yourself.
- **Under Windows** ULLI prepares the disk and restarts. The system then installs itself without questions and restarts when it is finished. Keep the computer plugged in meanwhile.

The suggested file system is btrfs, with a swap file; ext4 can be chosen as well. ULLI only passes on a hash of your password, never the password itself. UEFI is required.

**Linux Mint 27** uses the original, unmodified `linuxmint-27-cinnamon-64bit.iso`. ULLI downloads it, or uses the file if it is next to ULLI or in your Downloads folder. The image already contains the engine of Mint's own installer; ULLI brings a small program that runs it without questions. To start Mint 27 as a live system instead, select the file with "Use existing ISO file".

**CurcumaOS** is installed the same way: select `curcumaos-1.0-cinnamon-64bit.iso` with "Use existing ISO file".

### Erasing the entire disk, including the system you are using

For the choice Linux Mint 27, the disk plan also offers **Erase the entire disk and install from memory**. ULLI restarts the computer, loads the installer completely into memory, erases the disk and installs Linux Mint 27 as the only system on it.

- **Everything on that disk is deleted**: Windows or your current Linux, all programs, all files, all partitions. Other disks are not touched. Copy your files to another disk first.
- The option is never selected by default. ULLI shows which disk is erased and what is on it, and asks you to confirm. A countdown of 30 seconds before the restart lets you cancel; nothing has been erased up to then.
- The computer needs UEFI and at least **6 GB of memory**. If the installer does not fit into memory after the restart, it erases nothing and restarts the old system.
- The installer is started only once. If it does not start, for example after a power cut, the next start is your old system.
- Under Linux, it is not available if your current system is on an encrypted disk, LVM or RAID.
- This is not a secure erase. Before giving a disk away, use a tool made for that purpose.

For developers: the program for Linux Mint is `direct-install/mint-install.py`. Both ULLI scripts contain a copy of it, so that each can still be downloaded as a single file. Run `direct-install/embed.py` after changing it. It is made for Linux Mint 27 and stops before copying anything if the installer in the image is a different one.

---

## Post-Installation

### Kubuntu

To create a persistent Kubuntu installation after creating the live partition, run the installer, and then when the partitioning option comes up choose replace partition and choose the free space created by the linux installer.

### Linux Mint (live system)

To create a persistent Linux Mint installation after installing the live image, you must click on the install Linux Mint icon on the desktop from within the live partition Linux Mint OS. Once the partitioning screen comes up you must create a swap area (equal to your RAM size. If disk space is limited, 8 GB is the minimum recommended.), and a btrfs file system in the rest of the free space at `/`. I recommend btrfs as opposed to ext4, because if you ever want to install another distro using this software, only btrfs supports resizing the mounted partition.

---

## Accessing Windows

Under Linux Mint, Ubuntu, and Kubuntu, Windows can be accessed upon booting by selecting "Boot from next volume", however **⚠️ WATCH OUT** — under Debian and Fedora, you must change your boot order in the BIOS to access Windows.

---

## License

Released under **GNU General Public License v3.0**. You are free to do whatever you like with the source except distribute a closed source version.
