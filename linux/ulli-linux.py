#!/usr/bin/env python3
"""
Linux-to-Linux Installer
A GUI tool to install a second Linux distribution alongside an existing one.

Supported targets: Linux Mint 27, or an ISO file you already have (Fedora, Ubuntu, Debian, CachyOS,
                   CurcumaOS and other live systems)

Filesystem strategy:
  - btrfs:  Shrink the existing partition and install into new unallocated space

Linux Mint 27 and CurcumaOS are installed completely from here: ULLI asks for the user account and
writes the finished system to the disk, without a live environment. Linux Mint 27 can also replace
everything on the disk this system runs from: the computer restarts into an installer in memory.

Boot strategy:
  - Optional rEFInd boot manager on a dedicated FAT32 partition with ext4 driver
  - Optional ext4 boot partition (12 GB) or FAT32 boot partition (7 GB)

Requirements:
  pip3 install requests
  sudo apt install python3-gi gir1.2-gtk-3.0 gir1.2-vte-2.91 parted btrfs-progs \
                   grub-common grub2-common unzip
"""

import os, sys

# ─── direct installation (runs as root) ─────────────────────────────────────
# CurcumaOS and Linux Mint 27 are installed without a live session. The installer
# is run from the mounted image, in namespaces of its own: its mounts and processes
# are gone when it ends, and package scripts cannot see or stop anything on this
# system. The CurcumaOS image contains an installer that needs no screen. For the
# original Linux Mint image ULLI brings one: it drives the engine of Mint's own
# installer. It is kept in direct-install/mint-install.py and copied here by embed.py.

MINT_INSTALLER = r"""#!/usr/bin/python3 -u
<QUOTES>Install Linux Mint 27 without asking anything, from a file written by ULLI.

The original Mint image is used as it is. It already contains the engine of
Mint's graphical installer; this program makes a changed copy of that engine in
memory and drives it, in one of two places:

  live boot  ULLI on Windows puts this file on the boot partition and starts it
             with "systemd.run=" on the kernel command line. The answers are in
             /cdrom/ulli/install.json. The computer restarts at the end.
  chroot     ULLI on Linux runs it inside the mounted image, with
             --config FILE --chroot.

Only the partitions named in the file are touched. The root partition is
formatted. The EFI partition is kept as it is, apart from the boot loader.

With "erase_disk" in the file, the whole disk is erased instead, even if this
installation was started from it. The live system must then run from memory
(start option "toram"). Nothing is erased before all of this is certain: the
image is in memory, the disk is the one chosen in ULLI, nothing uses it, and the
answers are gone from the disk, so that another start cannot erase it again.
Progress is printed as "PROGRESS <percent> <text>".

This file is embedded in ulli-linux.py and ulli-windows.ps1. After a change run
embed.py in this folder.
<QUOTES>
import argparse, glob, json, os, re, shutil, subprocess, sys, tempfile, time, traceback
from types import SimpleNamespace

ENGINE = "/usr/lib/live-installer"
NAME = "Linux Mint"
STARTER = "LinuxMint27"        # the folder on the Windows EFI partition
CONFIG = "/cdrom/ulli/install.json"
ESP_TYPE = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
MIN_ROOT_BYTES = 15 * 1000 ** 3
MIN_FREE_MEMORY = 1000 ** 3    # to install with, once the image is in memory


class InstallError(Exception):
    pass


# --- the answers -------------------------------------------------------------

def load_config(path):
    <QUOTES>Read and check the answers. They end up in shell commands: allow nothing unexpected.<QUOTES>
    with open(path, encoding="utf-8-sig") as f:
        c = json.load(f)
    rules = {
        "username": r"[a-z_][a-z0-9_-]{0,31}",
        "password_hash": r"\$(6|y)\$[A-Za-z0-9./$=]{20,200}",
        "hostname": r"[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?",
        "language": r"[a-z]{2,3}_[A-Z]{2}(@[a-z]+)?",
        "timezone": r"[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+){0,2}",
        "keyboard_layout": r"[a-z]{2,8}(,[a-z]{2,8})*",
        "keyboard_variant": r"[A-Za-z0-9_,-]{0,60}",
        "root_partuuid": r"[0-9a-f-]{8,36}",
        "efi_partuuid": r"[0-9a-f-]{8,36}",
        "filesystem": r"ext4|btrfs",
    }
    c.setdefault("keyboard_variant", ""); c.setdefault("filesystem", "btrfs")
    erase = c.get("erase_disk")
    if erase is not None:
        if not isinstance(erase, dict) or type(erase.get("size")) is not int:
            raise InstallError("The setting 'erase_disk' is not valid.")
        for key in ("id", "partition", "medium"):
            erase[key] = str(erase.get(key, "")).strip("{}").lower()
            if not re.fullmatch(r"[0-9a-f-]{8,36}", erase[key]):
                raise InstallError("The setting 'erase_disk' is not valid.")
        del rules["root_partuuid"], rules["efi_partuuid"]
        c["root_partuuid"], c["efi_partuuid"] = "", ""
    for key in ("root_partuuid", "efi_partuuid"):
        c[key] = str(c.get(key, "")).strip("{}").lower()
    for key, rule in rules.items():
        if not isinstance(c.get(key), str) or not re.fullmatch(rule, c[key]):
            raise InstallError(f"The setting '{key}' is missing or not valid.")
    name = c.get("real_name") or c["username"]
    if not isinstance(name, str) or re.search(r"[:,=\x00-\x1f\x7f]", name) or len(name) > 100:
        raise InstallError("The setting 'real_name' is not valid.")
    c["real_name"] = name
    if not os.path.isfile("/usr/share/zoneinfo/" + c["timezone"]):
        raise InstallError(f"Unknown time zone: {c['timezone']}")
    reserved = {line.split(":")[0] for f in ("/etc/passwd", "/etc/group") for line in open(f)}
    if c["username"] in reserved - {c.get("live_user", "mint")}:
        raise InstallError(f"The user name '{c['username']}' is reserved by the system.")
    # Windows' own EFI partition, where ULLI put the loader that started this installation
    c["starter_partuuid"] = str(c.get("starter_partuuid") or "").strip("{}").lower()
    if not re.fullmatch(r"([0-9a-f-]{8,36})?", c["starter_partuuid"]):
        raise InstallError("The setting 'starter_partuuid' is not valid.")
    if erase is None and c["root_partuuid"] == c["efi_partuuid"]:
        raise InstallError("The root and EFI partitions are the same.")
    return c


def device(partuuid):
    link = f"/dev/disk/by-partuuid/{partuuid}"
    for _ in range(30):
        if os.path.exists(link):
            return os.path.realpath(link)
        time.sleep(1)
    raise InstallError(f"The partition {partuuid} was not found.")


def lsblk(dev, column):
    return subprocess.run(["lsblk", "-dnbro", column, dev], capture_output=True, text=True).stdout.strip()


def disk_and_number(dev):
    disk = "/dev/" + lsblk(dev, "PKNAME")
    return disk, open(f"/sys/class/block/{os.path.basename(dev)}/partition").read().strip()


# --- erasing the whole disk --------------------------------------------------

def check_erasable(erase):
    <QUOTES>Return the disk to erase. Raise an error unless it is certainly the right one and nothing uses it.<QUOTES>
    if subprocess.run(["findmnt", "-nro", "FSTYPE", "-M", "/cdrom"], capture_output=True, text=True).stdout.strip() != "tmpfs":
        raise InstallError("The computer does not have enough free memory to hold the installer.")
    with open("/proc/meminfo") as f:
        available = int(re.search(r"^MemAvailable:\s+(\d+)", f.read(), re.M)[1]) * 1024
    print(f" --> {available // 1000 ** 2} MB of memory are left")
    if available < MIN_FREE_MEMORY:
        raise InstallError("The computer does not have enough memory left to install.")
    disk, _ = disk_and_number(device(erase["partition"]))
    rows = subprocess.run(["lsblk", "-dnbro", "PATH,SIZE,PTUUID"], capture_output=True, text=True).stdout.splitlines()
    same = [row.split(" ") for row in rows if row.lower().endswith(" " + erase["id"])]
    if len(same) != 1 or same[0][0] != disk:
        raise InstallError("The disk to erase could not be identified with certainty.")
    if abs(int(same[0][1]) - erase["size"]) > erase["size"] / 100:
        raise InstallError("The disk to erase does not have the expected size.")
    if int(same[0][1]) < MIN_ROOT_BYTES + 1000 ** 3:
        raise InstallError("The disk is too small.")
    # The live system may have started to use swap space or volumes it found there
    for line in subprocess.run(["lsblk", "-nrpo", "PATH", disk], capture_output=True, text=True).stdout.split():
        subprocess.run(["swapoff", line], stderr=subprocess.DEVNULL)
    subprocess.run("vgchange -an; mdadm --stop --scan", shell=True, stderr=subprocess.DEVNULL)
    for _ in range(10):
        try:
            # Only succeeds if no partition of the disk is mounted or used in another way
            os.close(os.open(disk, os.O_RDWR | os.O_EXCL))
            return disk
        except OSError as error:
            print(f"{disk}: {error}")
            time.sleep(1)
    raise InstallError(f"{disk} is still in use.")


def disarm(erase):
    <QUOTES>Delete the answers from the disk, so that starting the installer again cannot erase anything.<QUOTES>
    folder = "/run/ulli-medium"
    os.makedirs(folder, exist_ok=True)
    if subprocess.run(["mount", device(erase["medium"]), folder]).returncode:
        raise InstallError("The partition that started the installation could not be opened.")
    try:
        found = False
        # ulli.img and boot/grub: from ULLI on Linux
        for path in ("ulli/install.json", f"EFI/{STARTER}/ulli.img", "boot/grub/grub.cfg"):
            if os.path.exists(f"{folder}/{path}") and (found or not path.startswith("boot")):
                os.unlink(f"{folder}/{path}")
                found = True
        if not found:
            raise InstallError("The answers were not found where ULLI put them.")
        os.sync()
    except OSError as error:
        raise InstallError(f"The answers could not be deleted: {error}")
    finally:
        subprocess.run(["umount", folder])


def erase_disk(disk):
    <QUOTES>Create an EFI and a root partition on the empty disk. Return both and the identifiers of the old partitions.<QUOTES>
    def partitions(column):
        out = subprocess.run(["lsblk", "-nrpo", f"TYPE,{column}", disk], capture_output=True, text=True).stdout
        return [line.split(" ")[1] for line in out.splitlines() if re.match(r"part \S", line)]
    old = [partuuid.lower() for partuuid in partitions("PARTUUID")]
    for path in partitions("PATH") + [disk]:
        subprocess.run(["wipefs", "-qaf", path])
    table = f"label: gpt\nsize=512MiB, type={ESP_TYPE}\ntype=L\n"
    if subprocess.run(["sfdisk", "--wipe", "always", "--wipe-partitions", "always", disk], input=table, text=True).returncode:
        raise InstallError(f"The new partitions could not be created on {disk}.")
    subprocess.run(["udevadm", "settle", "-t", "30"])
    new = partitions("PATH")
    if len(new) != 2 or subprocess.run(["mkfs.fat", "-F", "32", "-n", "MINTEFI", new[0]]).returncode:
        raise InstallError("The EFI partition could not be created.")
    subprocess.run(["udevadm", "trigger", "--settle", *new])
    return new[1], new[0], old


# --- the engine --------------------------------------------------------------

def prepare_engine():
    <QUOTES>Copy Mint's installer to memory, with btrfs as the default, a swap file on btrfs and faster unpacking.<QUOTES>
    folder = tempfile.mkdtemp(prefix="ulli-engine-", dir="/run")
    shutil.copytree(ENGINE, folder, dirs_exist_ok=True)

    def change(name, *pairs):
        with open(f"{folder}/{name}", encoding="utf-8") as f:
            text = f.read()
        for old, new in pairs:
            if text.count(old) != 1:
                raise InstallError("This is not the image of Linux Mint 27 that ULLI knows.")
            text = text.replace(old, new)
        with open(f"{folder}/{name}", "w", encoding="utf-8") as f:
            f.write(text)

    change("installer.py",
    ('    def create_swapfile(self):\n', '''    def create_btrfs_swapfile(self, size):
        # ULLI: a swap file needs a subvolume without snapshots and a file without copy-on-write
        device = subprocess.getoutput("findmnt -nvo SOURCE /target").strip()
        top = "/target/swap"
        os.system("mkdir -p %s" % top)
        if os.system("mount -t btrfs -o subvolid=5 %s %s" % (device, top)) != 0:
            return False
        if not os.path.isdir(top + "/@swap"):
            os.system("btrfs subvolume create %s/@swap" % top)
        os.system("umount %s" % top)
        if os.system("mount -t btrfs -o subvol=@swap %s %s" % (device, top)) != 0:
            return False
        # Another system on this partition may use the file already: share it
        if os.path.isfile(self.swapfile_path):
            return True
        return os.system("btrfs filesystem mkswapfile --size %dm %s" % (size, self.swapfile_path)) == 0

    def create_swapfile(self):
'''),
    ('        path = "/target/swapfile"\n        self.swapfile_created = (os.system("fallocate -l %dM %s" % (size, path)) == 0\n',
     '''        self.swapfile_btrfs = subprocess.getoutput("findmnt -no FSTYPE /target").strip() == "btrfs"
        self.swapfile_path = path = "/target/swap/swapfile" if self.swapfile_btrfs else "/target/swapfile"
        if self.swapfile_btrfs:
            self.swapfile_created = self.create_btrfs_swapfile(size)
        else:
            self.swapfile_created = (os.system("fallocate -l %dM %s" % (size, path)) == 0
'''),
    ('''        output = subprocess.getoutput("LANG=C filefrag -v %s" % path)
        try:
''', '''        output = subprocess.getoutput("LANG=C filefrag -v %s" % path)
        if self.swapfile_btrfs:
            # filefrag shows btrfs' own addresses, not the place on the disk
            output = subprocess.getoutput("btrfs inspect-internal map-swapfile -r %s" % path).strip()
        try:
            if self.swapfile_btrfs:
                output = "blocks of 4096 bytes\\n   0:  0.. 0:  %d.. 0:" % int(output)
'''),
    ('''                fstab.write("# /swapfile\\n")
                fstab.write("/swapfile none   swap sw 0 0\\n")
''', '''                path = self.swapfile_path[len("/target"):]
                fstab.write("# %s\\n" % path)
                if self.swapfile_btrfs:
                    uuid = subprocess.getoutput("findmnt -no UUID /target").strip()
                    fstab.write("UUID=%s /swap  btrfs subvol=@swap,defaults,noatime 0 0\\n" % uuid)
                fstab.write("%s none   swap sw 0 0\\n" % path)
'''),
    ('        # write MBR (grub)\n', '''        # ULLI: GRUB cannot write to btrfs, so it cannot note a failed start. It would
        # show its menu for 30 seconds every time instead
        if subprocess.getoutput("findmnt -no FSTYPE -T /target/boot").strip() == "btrfs":
            os.makedirs("/target/etc/default/grub.d", exist_ok=True)
            with open("/target/etc/default/grub.d/63_ulli-btrfs.cfg", "w") as f:
                f.write("GRUB_RECORDFAIL_TIMEOUT=5\\n")

        # write MBR (grub)
'''),
    ("        rsync = subprocess.Popen(", '''        # ULLI: unpack in parallel, rsync completes the result
        unpacked = 0
        unsquashfs = subprocess.Popen(["unsquashfs", "-f", "-percentage", "-excludes", "-d", DEST, media] + EXCLUDE_DIRS,
                                      encoding='utf-8', errors='ignore', stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        for line in unsquashfs.stdout:
            if line.strip().isdigit():
                unpacked = min(int(line), 100)
                self.update_progress(unpacked, False, False, _("Copying files..."))
        print("unsquashfs exited with returncode: " + str(unsquashfs.wait()))
        rsync = subprocess.Popen('''),
    ("percentage = int(float(num_copied) / float(num_files) * 100)",
     "percentage = max(unpacked, int(float(num_copied) / float(num_files) * 100))"))
    sys.path.insert(0, folder)


# --- progress ----------------------------------------------------------------

class Progress:
    def __init__(self, splash):
        self.splash, self.last, self.first, self.span = splash, (0, None), 0, 60
        if splash:
            self.prepare_splash()
            self.plymouth("change-mode", "--system-upgrade")

    def prepare_splash(self):
        <QUOTES>Mint's start-up screen covers the progress bar with its logo and hides messages. Change that in memory.<QUOTES>
        theme = "/usr/share/plymouth/themes/mint-logo/mint-logo.plymouth"
        try:
            with open(theme) as f:
                head, tail = f.read().split("[system-upgrade]")
            head = head.replace("WatermarkVerticalAlignment=.5", "WatermarkVerticalAlignment=.2")
            tail = tail.replace("SuppressMessages=true", "SuppressMessages=false", 1)
            tail = tail.replace("Title=Upgrading System...", f"Title=Installing {NAME}", 1)
            with open(theme, "w") as f:
                f.write(head + "[system-upgrade]" + tail)
            self.plymouth("quit")
            for _ in range(5):
                # The new one gives up if the old one has not ended completely
                for _ in range(50):
                    if subprocess.run(["pidof", "plymouthd"], stdout=subprocess.DEVNULL).returncode:
                        break
                    time.sleep(0.1)
                time.sleep(0.3)
                subprocess.run(["systemctl", "restart", "plymouth-start.service"], timeout=30)
                time.sleep(0.5)
                if subprocess.run(["plymouth", "--ping"]).returncode == 0:
                    break
        except (OSError, ValueError, subprocess.SubprocessError) as error:
            print(f"WARNING: the progress screen could not be adapted: {error}")

    def plymouth(self, *args):
        subprocess.run(["plymouth", *args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def __call__(self, current, _pulse, _done, message):
        # The engine starts again at a low number after copying: never go back
        percent = max(self.last[0], int(self.first + self.span * current / 100))
        if (percent, message) != self.last:
            self.last = (percent, message)
            print(f"PROGRESS {percent} {message}")
            if self.splash:
                self.plymouth("system-update", f"--progress={percent}")
                self.plymouth("display-message", f"--text={message}")


# --- the installation --------------------------------------------------------

CLEANUP = r<QUOTES>[Unit]
Description=Remove the installation files from the EFI partition
RequiresMountsFor=/boot/efi

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'cd /boot/efi && rm -rf casper pool dists isolinux boot .disk efi.img md5sum.txt md5sum.README ulli autorun.inf'
ExecStartPost=/bin/rm -f /etc/systemd/system/ulli-cleanup.service /etc/systemd/system/multi-user.target.wants/ulli-cleanup.service

[Install]
WantedBy=multi-user.target
<QUOTES>


def make_engine(config, root, efi, chrooted, progress):
    from installer import InstallerEngine, Setup

    class Engine(InstallerEngine):
        def do_run_in_chroot(self, command):
            # The password arrives already hashed
            if command.startswith("chpasswd <"):
                command = command.replace("chpasswd", "chpasswd -e", 1)
            # grub-install would delete the firmware entries of other systems that are
            # also called "ubuntu". add_firmware_entry() adds ours instead.
            if command.startswith("grub-install "):
                command += " --no-nvram"
            return super().do_run_in_chroot(command)

        def start_installation(self):
            super().start_installation()
            if not os.path.isfile("/target/etc/fstab"):
                raise InstallError("The system files could not be copied.")
            if chrooted:
                # Package scripts must not start services while installing from another system
                with open("/target/usr/sbin/policy-rc.d", "w") as f:
                    f.write("#!/bin/sh\nexit 101\n")
                os.chmod("/target/usr/sbin/policy-rc.d", 0o755)

        def copy_logs(self):
            # The last step of the engine before it unmounts the new system
            super().copy_logs()
            if chrooted:
                os.unlink("/target/usr/sbin/policy-rc.d")
            esp = "/target/boot/efi"
            os.makedirs(f"{esp}/EFI/BOOT", exist_ok=True)
            for source, name in (("shimx64.efi", "bootx64.efi"), ("grubx64.efi", "grubx64.efi"), ("mmx64.efi", "mmx64.efi")):
                shutil.copyfile(f"{esp}/EFI/ubuntu/{source}", f"{esp}/EFI/BOOT/{name}")
            if not chrooted and not config.get("erase_disk"):
                unit = "/target/etc/systemd/system/ulli-cleanup.service"
                with open(unit, "w") as f:
                    f.write(CLEANUP)
                wants = "/target/etc/systemd/system/multi-user.target.wants"
                os.makedirs(wants, exist_ok=True)
                os.symlink("/etc/systemd/system/ulli-cleanup.service", f"{wants}/ulli-cleanup.service")
            self.verify()

        def verify(self):
            <QUOTES>The engine ignores most failures: check the result before calling it a success.<QUOTES>
            def text(path):
                with open("/target" + path, errors="replace") as f:
                    return f.read()
            shadow = {l.split(":")[0]: l.split(":")[1] for l in text("/etc/shadow").splitlines()}
            uuid = lsblk(root, "UUID")
            kernels = glob.glob("/target/boot/vmlinuz-*")
            checks = {
                "the user account": shadow.get(config["username"]) == config["password_hash"],
                "the administrator group": re.search(rf"^sudo:.*[:,]{re.escape(config['username'])}(,|$)", text("/etc/group"), re.M),
                "the file system table": uuid and uuid in text("/etc/fstab"),
                "the kernel": kernels and all(os.path.getsize(k) > 5e6 for k in kernels),
                "the start-up image": all(os.path.isfile(k.replace("vmlinuz", "initrd.img")) and
                                          os.path.getsize(k.replace("vmlinuz", "initrd.img")) > 2e7 for k in kernels),
                "the boot menu": uuid and uuid in text("/boot/grub/grub.cfg"),
                "the boot loader": uuid and uuid in text("/boot/efi/EFI/ubuntu/grub.cfg"),
                "the host name": text("/etc/hostname").strip() == config["hostname"],
            }
            failed = [name for name, ok in checks.items() if not ok]
            if failed:
                raise InstallError("These parts were not set up correctly: " + ", ".join(failed) + ".")
            print(" --> Checked: " + ", ".join(checks))

    setup = Setup()
    setup.is_mint = True
    setup.oem_config = False
    setup.automated = False
    setup.gptonefi = True
    setup.language = config["language"]
    setup.timezone = config["timezone"]
    setup.keyboard_model = "pc105"
    setup.keyboard_layout = config["keyboard_layout"]
    setup.keyboard_variant = config["keyboard_variant"]
    setup.real_name = config["real_name"]
    setup.username = config["username"]
    setup.password1 = config["password_hash"]
    setup.hostname = config["hostname"]
    setup.autologin = config.get("autologin") is True
    setup.swapfile = True
    setup.disk, _ = disk_and_number(root)
    setup.grub_device = setup.disk
    setup.partitions = [
        SimpleNamespace(path=root, mount_as="/", format_as=config["filesystem"], type=config["filesystem"], keep_subvolumes=False),
        SimpleNamespace(path=efi, mount_as="/boot/efi", format_as=None, type="vfat", keep_subvolumes=False),
    ]
    engine = Engine(setup)
    engine.set_progress_hook(progress)
    errors = []
    engine.set_error_hook(lambda message="", **_: errors.append(message))
    engine.errors = errors
    return engine


def add_firmware_entry(efi, erased=()):
    <QUOTES>Make Linux Mint the first firmware boot entry. Drop entries to the same partition and to erased ones.<QUOTES>
    disk, number = disk_and_number(efi)
    partuuid = lsblk(efi, "PARTUUID").lower()
    # A partition made by ULLI on Windows is typed as data: some firmware only looks at EFI partitions
    subprocess.run(["sfdisk", "--no-reread", "--no-tell-kernel", "--part-type", disk, number,
                    "ef" if lsblk(disk, "PTTYPE") == "dos" else ESP_TYPE])
    if not os.path.isdir("/sys/firmware/efi/efivars"):
        print("WARNING: no access to the firmware, the entry was not added.")
        return
    entries = subprocess.run(["efibootmgr"], capture_output=True, text=True).stdout
    entries += subprocess.run(["efibootmgr", "-v"], capture_output=True, text=True).stdout
    for entry in sorted(set(re.findall(rf"^Boot([0-9A-F]{{4}}).*(?:{'|'.join([partuuid, *erased])})", entries, re.M | re.I))):
        subprocess.run(["efibootmgr", "-q", "-b", entry, "-B"])
    result = subprocess.run(["efibootmgr", "-q", "-c", "-d", disk, "-p", number, "-L", NAME, "-l", r"\EFI\ubuntu\shimx64.efi"])
    if result.returncode:
        print("WARNING: the firmware entry could not be added. The computer can still start from the disk's default loader.")


def remove_starter(config):
    <QUOTES>Remove the loader and the firmware entry that ULLI on Windows added to start the installation.<QUOTES>
    link = f"/dev/disk/by-partuuid/{config['starter_partuuid']}"
    if not config["starter_partuuid"] or not os.path.exists(link) or lsblk(os.path.realpath(link), "FSTYPE") != "vfat":
        return
    entries = subprocess.run(["efibootmgr", "-v"], capture_output=True, text=True).stdout
    for entry in re.findall(rf"^Boot([0-9A-F]{{4}})\*? .*\\EFI\\{STARTER}\\", entries, re.M | re.I):
        subprocess.run(["efibootmgr", "-q", "-b", entry, "-B"])
    folder = "/run/ulli-starter"
    os.makedirs(folder, exist_ok=True)
    if subprocess.run(["mount", link, folder]).returncode == 0:
        shutil.rmtree(f"{folder}/EFI/{STARTER}", ignore_errors=True)
        subprocess.run(["umount", folder])


def wait_for_network(config):
    # Only translations are downloaded. Without a connection they are skipped.
    subprocess.run(["systemctl", "start", "NetworkManager"])
    if config["language"] != "en_US":
        subprocess.run(["nm-online", "-q", "-s", "-t", "20"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", default=CONFIG)
    parser.add_argument("--chroot", action="store_true", help="running inside the mounted image, not in a live session")
    args = parser.parse_args()
    if not args.chroot:
        log = open("/var/log/live-installer.log", "a", buffering=1)
        os.dup2(log.fileno(), 1); os.dup2(log.fileno(), 2)
    progress = Progress(splash=not args.chroot)
    erase, erased, touched = None, [], True
    try:
        progress(0, False, False, "Preparing the installation...")
        try:
            erase = json.load(open(args.config, encoding="utf-8-sig")).get("erase_disk")
        except (OSError, ValueError, AttributeError):
            pass
        touched = not erase
        if erase:
            # Mint would ask to remove the medium before it restarts
            open("/run/casper-no-prompt", "w").close()
        if not args.chroot and not erase:
            # The boot partition holds the live system and becomes the EFI partition of the new one
            if subprocess.run(["mount", "-o", "remount,rw", "/cdrom"]).returncode:
                raise InstallError("The boot partition could not be opened for writing.")
        config = load_config(args.config)
        if erase:
            if args.chroot:
                raise InstallError("A disk can only be erased from a live system in memory.")
            disk = check_erasable(config["erase_disk"])
            disarm(config["erase_disk"])
            touched = True
            progress(0, False, False, "Erasing the disk...")
            root, efi, erased = erase_disk(disk)
        else:
            root, efi = device(config["root_partuuid"]), device(config["efi_partuuid"])
        if lsblk(root, "MOUNTPOINTS") or subprocess.run(["findmnt", "-rn", "-S", root], capture_output=True).stdout:
            raise InstallError(f"{root} is in use.")
        if int(lsblk(root, "SIZE") or 0) < MIN_ROOT_BYTES:
            raise InstallError(f"{root} is too small.")
        if lsblk(efi, "FSTYPE") != "vfat":
            raise InstallError(f"{efi} is not an EFI partition.")
        print(f" --> Installing on {root} ({config['filesystem']}), EFI partition {efi}")
        if not args.chroot:
            wait_for_network(config)
        prepare_engine()
        engine = make_engine(config, root, efi, args.chroot, progress)
        engine.start_installation()
        progress.first, progress.span = 60, 38
        engine.finish_installation()
        if engine.errors:
            raise InstallError(" ".join(engine.errors))
        add_firmware_entry(efi, erased)
        remove_starter(config)
        os.sync()
        progress.first, progress.span = 100, 0
        progress(100, False, True, f"{NAME} is installed.")
        if not args.chroot:
            if not erase:
                os.unlink(args.config)
            os.sync()
            subprocess.run(["systemctl", "--no-block", "reboot"])
            time.sleep(120)
        return 0
    except Exception as error:
        traceback.print_exc()
        print(f"FAILED {error}")
        if not args.chroot:
            # Keep the log, forget the password and carry on to the desktop, where the graphical installer is
            subprocess.run("umount -R /target; umount /source", shell=True)
            for action in (lambda: shutil.copyfile("/var/log/live-installer.log", "/cdrom/ulli/install.log"),
                           lambda: os.unlink(args.config)):
                try:
                    action()
                except OSError:
                    pass
            os.sync()
            after = "The live desktop starts" if touched else "Nothing was erased. The computer restarts"
            # The start-up screen may still be starting: repeat the message until the time is up
            for left in range(30, 0, -1):
                progress.plymouth("system-update", f"--progress={max(progress.last[0], 1)}")
                progress.plymouth("display-message", f"--text=The installation failed: {error} {after} in {left} seconds.")
                time.sleep(1)
            subprocess.run(["systemctl", "--no-block", *(["isolate", "graphical.target"] if touched else ["reboot"])])
        return 1


if __name__ == "__main__":
    sys.exit(main())
""".replace("<QUOTES>", '"""')

DIRECT_SCRIPT = r"""
set -e
iso=$1 work=$2
mount -t tmpfs -o mode=755 tmpfs "$work"
cd "$work"
mkdir iso image upper work root
mount -o loop,ro "$iso" iso
mount -o loop,ro iso/casper/filesystem.squashfs image
mount -t overlay -o lowerdir=image,upperdir=upper,workdir=work overlay root
mount -t proc proc root/proc
mount --bind /dev root/dev
mount -t devpts devpts root/dev/pts
mount -t tmpfs tmpfs root/dev/shm
mount --rbind /sys root/sys
mount -t tmpfs -o mode=755 tmpfs root/run
mkdir -p root/run/udev root/cdrom
[ ! -d /run/udev ] || mount --bind -o ro /run/udev root/run/udev
mount --bind iso root/cdrom
cp -L /etc/resolv.conf root/run/resolv.conf 2>/dev/null || : > root/run/resolv.conf
rm -f root/etc/resolv.conf; cp root/run/resolv.conf root/etc/resolv.conf
# The installer asks for the running kernel and means the one of the image
kernel=$(ls root/usr/lib/modules | tail -n 1)
printf '#!/bin/sh\n[ "$*" = "-r" ] && echo %s || exec /usr/bin/uname "$@"\n' "$kernel" > root/usr/local/sbin/uname
chmod 755 root/usr/local/sbin/uname
umask 077
IFS= read -r answers
printf '%s\n' "$answers" > root/run/ulli-install.json
umask 022
cat > root/run/ulli-install.py
program=/run/ulli-install.py
[ -s root/run/ulli-install.py ] || program=/usr/lib/curcumaos/auto-install.py
[ -f "root$program" ] && [ -d root/usr/lib/live-installer ] || { echo "FAILED This image cannot be installed from ULLI."; exit 1; }
exec chroot root /usr/bin/env -i PATH=/usr/local/sbin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C.UTF-8 \
    /usr/bin/python3 -u "$program" --chroot --config /run/ulli-install.json < /dev/null
"""


def install_direct(system, iso, config, on_line):
    """Install "curcumaos" or "mint27" from the image to the partitions named in config.
    Calls on_line with every line of output and returns the exit code."""
    import json, shutil, subprocess, tempfile
    work = tempfile.mkdtemp(prefix="ulli-install-", dir="/run")
    try:
        proc = subprocess.Popen(
            ["unshare", "--mount", "--pid", "--fork", "--kill-child",
             "--propagation", "private", "sh", "-c", DIRECT_SCRIPT, "sh", iso, work],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, errors="replace")
        # The answers go through a pipe: they never touch this system's disk
        try:
            proc.stdin.write(json.dumps(config) + "\n" + (MINT_INSTALLER if system == "mint27" else ""))
            proc.stdin.close()
        except BrokenPipeError:
            pass    # the image could not be opened: the output says why
        for line in proc.stdout:
            on_line(line.rstrip("\n"))
        return proc.wait()
    finally:
        os.rmdir(work)


# ─── erasing the disk of the running system (runs as root) ───────────────────
# The installer must run from memory for this. A small boot loader folder on the EFI
# partition starts the image file where it lies, once: the start entry is only used for
# the next start, so if anything goes wrong the computer returns to the present system.
# ulli.img is added to the image's own initial RAM disk. It holds the installer and the
# answers, opens the image file and lets go of the disk once the image is in memory.

START_DIR = "EFI/LinuxMint27"
START_LABEL = "Linux Mint 27 (erase disk)"
ESP_GUID = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"

EARLY_FILES = {
    "conf/conf.d/ulli": """echo '/scripts/ulli-open "$@"' >> /scripts/casper-premount/ORDER
echo '[ -e /conf/param.conf ] && . /conf/param.conf' >> /scripts/casper-premount/ORDER
echo '/scripts/ulli-close "$@"' >> /scripts/casper-bottom/ORDER
""",
    "scripts/ulli-open": """#!/bin/sh
[ "$1" = prereqs ] && exit 0
. /ulli/source
mkdir -p /ulli-disk
tries=0
while [ $tries -lt 60 ]; do
    if [ -e "/dev/disk/by-uuid/$ULLI_UUID" ] &&
       mount -t "$ULLI_FSTYPE" -o "$ULLI_OPTIONS" "/dev/disk/by-uuid/$ULLI_UUID" /ulli-disk; then
        if [ -f /ulli-disk/"$ULLI_ISO" ]; then
            ln -s /ulli-disk/"$ULLI_ISO" /ulli-image.iso
            echo "LIVEMEDIA=/ulli-image.iso" >> /conf/param.conf
            exit 0
        fi
        umount /ulli-disk
    fi
    tries=$((tries + 1))
    sleep 1
done
echo "ULLI: the image file was not found. Nothing was erased. The computer restarts." > /dev/console
sleep 15
reboot -f
""",
    "scripts/ulli-close": """#!/bin/sh
[ "$1" = prereqs ] && exit 0
umount /ulli-disk
mkdir -m 700 /run/ulli
cp /ulli/mint-install.py /ulli/install.json /run/ulli/
exit 0
""",
}


def cpio_archive(files):
    """Pack {path: text} in the format of an initial RAM disk."""
    out, folders = b"", set()
    def add(name, mode, data):
        nonlocal out
        name = name.encode() + b"\0"
        fields = (len(out) + 1, mode, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name), 0)
        out += b"070701" + b"".join(b"%08X" % n for n in fields) + name
        out += b"\0" * (-len(out) % 4) + data
        out += b"\0" * (-len(out) % 4)
    for path, text in files.items():
        parts = path.split("/")
        for i in range(1, len(parts)):
            folder = "/".join(parts[:i])
            if folder not in folders:
                folders.add(folder)
                add(folder, 0o40755, b"")
        add(path, 0o100755 if path.startswith("scripts/") else 0o100600, text.encode())
    add("TRAILER!!!", 0, b"")
    return out + b"\0" * (-len(out) % 512)


def image_source(path):
    """Where a file lies, if the boot loader and the early start-up can open it there.
    Returns a dictionary, or a text that says why not. Works without root."""
    import json, os, subprocess
    path = os.path.realpath(path)
    out = subprocess.run(["findmnt", "-nJ", "-o", "SOURCE,FSTYPE,UUID,FSROOT,TARGET", "--target", path],
                         capture_output=True, text=True).stdout
    try:
        fs = json.loads(out)["filesystems"][0]
    except (ValueError, LookupError):
        return "its file system could not be identified"
    if fs["fstype"] not in ("ext4", "btrfs", "xfs") or not fs["uuid"]:
        return f"it is on a file system of the type {fs['fstype']}"
    device = os.path.realpath(fs["source"].split("[")[0])
    if subprocess.run(["lsblk", "-dno", "TYPE", device], capture_output=True, text=True).stdout.strip() != "part":
        return "its partition is encrypted or part of a volume group"
    if fs["fstype"] == "btrfs":
        try:
            if len(os.listdir(f"/sys/fs/btrfs/{fs['uuid']}/devices")) != 1:
                return "its file system spans several disks"
        except OSError:
            pass
    inside = os.path.normpath(f"{fs['fsroot']}/{os.path.relpath(path, fs['target'])}")
    if "'" in inside or "\n" in inside:
        return "its path contains an apostrophe"
    return {"uuid": fs["uuid"], "fstype": fs["fstype"], "path": inside}


def prepare_memory_start(iso, config, target_disk):
    """Make the next start of the computer erase target_disk and install Linux Mint 27 there."""
    import json, os, re, shutil, subprocess, tempfile

    def call(*cmd):
        done = subprocess.run(cmd, capture_output=True, text=True)
        if done.returncode:
            raise RuntimeError(f"{cmd[0]} failed: {(done.stderr or done.stdout).strip()}")
        return done.stdout.strip()

    def describe(device, *columns):
        return [call("lsblk", "-dnbro", column, device) for column in columns]

    source = image_source(iso)
    if isinstance(source, str):
        # Bring it to the root file system, where the boot loader can read it
        root = image_source("/")
        if isinstance(root, str):
            raise RuntimeError(f"The image cannot be started from here: {source}, and the system's own partition does not work either: {root}.")
        if shutil.disk_usage("/").free < os.path.getsize(iso) + 1000 ** 3:
            raise RuntimeError("There is not enough free space on this system for a copy of the image.")
        copy = "/ulli-linuxmint-27.iso"
        shutil.copyfile(iso, copy)
        source = image_source(copy)
        if isinstance(source, str):
            raise RuntimeError(f"The image cannot be started from here: {source}.")

    # The disk, with one of its partitions as a second proof
    disk_id, size = describe(target_disk, "PTUUID", "SIZE")
    parts = [line.split(" ") for line in call("lsblk", "-nrpo", "PATH,PARTTYPE,PARTUUID,FSTYPE").splitlines()]
    parts = [part for part in parts if len(part) == 4 and part[2]]
    def disk_of(path):
        return "/dev/" + describe(path, "PKNAME")[0].split("\n")[0]
    on_disk = [part for part in parts if disk_of(part[0]) == target_disk]
    if not disk_id or not on_disk:
        raise RuntimeError(f"{target_disk} has no partition table that can be recognized after the restart.")
    esps = [part for part in parts if part[1].lower() in (ESP_GUID, "0xef") and part[3] == "vfat"]
    if not esps:
        raise RuntimeError("No EFI partition was found.")
    mounted = [part for part in esps if subprocess.run(["findmnt", "-n", "-S", part[0]], capture_output=True).stdout]
    esp = (mounted or [part for part in esps if part in on_disk] or esps)[0]

    config = dict(config, starter_partuuid=esp[2],
                  erase_disk={"id": disk_id, "partition": on_disk[0][2], "size": int(size), "medium": esp[2]})
    options = "ro,subvolid=5" if source["fstype"] == "btrfs" else "ro"
    quoted = source["path"].replace("'", "'\\''")
    files = dict(EARLY_FILES)
    files["ulli/source"] = (f"ULLI_UUID='{source['uuid']}'\nULLI_FSTYPE={source['fstype']}\n"
                            f"ULLI_OPTIONS={options}\nULLI_ISO='{quoted}'\n")
    files["ulli/install.json"] = json.dumps(config)
    files["ulli/mint-install.py"] = MINT_INSTALLER

    work = tempfile.mkdtemp(prefix="ulli-start-", dir="/run")
    try:
        os.mkdir(f"{work}/iso"); os.mkdir(f"{work}/esp")
        call("mount", "-o", "loop,ro", iso, f"{work}/iso")
        call("mount", esp[0], f"{work}/esp")
        with open(f"{work}/iso/boot/grub/grub.cfg") as f:
            menu = f.read()
        kernel = re.search(r"^\s*linux\s+(\S+)\s+(.*?)\s*--\s*$", menu, re.M)
        initrd = re.search(r"^\s*initrd\s+(\S+)", menu, re.M)
        if not kernel or not initrd:
            raise RuntimeError("The boot menu of this image is not the expected one.")
        options = " ".join(o for o in kernel[2].split() if not o.startswith("iso-scan/"))
        grub = f"""# ULLI: starts the installer in memory once
set esp=$root
search --no-floppy --fs-uuid --set=disk {source['uuid']}
echo 'Loading Linux Mint 27 into memory. This takes a few minutes...'
loopback image ($disk)'{source['path']}'
linux (image){kernel[1]} {options} toram "systemd.run=/usr/bin/python3 -u /run/ulli/mint-install.py --config /run/ulli/install.json" systemd.run_success_action=none systemd.run_failure_action=none --
initrd (image){initrd[1]} ($esp)/{START_DIR}/ulli.img
boot
echo 'The installer could not be started. Nothing was erased. The computer restarts.'
sleep 20
reboot
"""
        loaders = {"shimx64.efi": "bootx64.efi", "grubx64.efi": "grubx64.efi", "mmx64.efi": "mmx64.efi"}
        target = f"{work}/esp/{START_DIR}"
        remove_start_files(f"{work}/esp")
        if os.path.exists(f"{work}/esp/boot/grub"):
            # The boot loader takes its menu from there, wherever it lies itself
            raise RuntimeError("The folder boot/grub on the EFI partition is used by another system.")
        if shutil.disk_usage(f"{work}/esp").free < 10 * 1024 ** 2:
            raise RuntimeError("The EFI partition is full. 10 MB of free space are needed.")
        os.makedirs(target); os.makedirs(f"{work}/esp/boot/grub")
        for name, original in loaders.items():
            shutil.copyfile(f"{work}/iso/EFI/boot/{original}", f"{target}/{name}")
        with open(f"{target}/ulli.img", "wb") as f:
            f.write(cpio_archive(files))
        with open(f"{work}/esp/boot/grub/grub.cfg", "w") as f:
            f.write(grub)
        os.sync()
    finally:
        for name in ("esp", "iso"):
            subprocess.run(["umount", f"{work}/{name}"], capture_output=True)
            os.rmdir(f"{work}/{name}")
        os.rmdir(work)
    try:
        remove_start_entries()
        number = open(f"/sys/class/block/{os.path.basename(esp[0])}/partition").read().strip()
        # Not in the permanent order: only the next start uses it
        call("efibootmgr", "-q", "--create-only", "-d", disk_of(esp[0]), "-p", number, "-L", START_LABEL,
             "-l", "\\" + START_DIR.replace("/", "\\") + "\\shimx64.efi")
        entry = re.search(rf"^Boot([0-9A-F]{{4}})\*? {re.escape(START_LABEL)}", call("efibootmgr"), re.M)
        if not entry:
            raise RuntimeError("The firmware did not accept the start entry.")
        call("efibootmgr", "-q", "-n", entry[1])
    except Exception:
        cancel_memory_start()
        raise


def remove_start_files(esp):
    """Delete what prepare_memory_start put on the EFI partition mounted at esp, and nothing else."""
    import os, shutil
    if os.path.exists(f"{esp}/{START_DIR}/ulli.img"):
        shutil.rmtree(f"{esp}/{START_DIR}")
    try:
        with open(f"{esp}/boot/grub/grub.cfg") as f:
            ours = f.read().startswith("# ULLI")
        if ours:
            os.unlink(f"{esp}/boot/grub/grub.cfg")
            os.rmdir(f"{esp}/boot/grub"); os.rmdir(f"{esp}/boot")
    except OSError:
        pass


def remove_start_entries():
    import re, subprocess
    entries = subprocess.run(["efibootmgr"], capture_output=True, text=True).stdout
    for entry in re.findall(rf"^Boot([0-9A-F]{{4}})\*? {re.escape(START_LABEL)}", entries, re.M):
        following = re.search(rf"^BootNext: {entry}", entries, re.M)
        if following:
            subprocess.run(["efibootmgr", "-q", "-N"])
        subprocess.run(["efibootmgr", "-q", "-b", entry, "-B"])


def cancel_memory_start():
    """Undo prepare_memory_start: the next start is a normal one again."""
    import os, subprocess, tempfile
    remove_start_entries()
    rows = subprocess.run(["lsblk", "-nrpo", "PATH,PARTTYPE,FSTYPE"], capture_output=True, text=True).stdout
    work = tempfile.mkdtemp(prefix="ulli-start-", dir="/run")
    try:
        for row in rows.splitlines():
            path, kind, fstype = (row.split(" ") + ["", ""])[:3]
            if kind.lower() in (ESP_GUID, "0xef") and fstype == "vfat" and \
                    subprocess.run(["mount", path, work], capture_output=True).returncode == 0:
                remove_start_files(work)
                subprocess.run(["umount", work])
        os.sync()
    finally:
        os.rmdir(work)
    if os.path.exists("/ulli-linuxmint-27.iso"):
        os.unlink("/ulli-linuxmint-27.iso")


# ─── root helper mode ────────────────────────────────────────────────────────
# When invoked with --root-helper, run as a JSON-RPC subprocess that executes
# privileged commands on behalf of the unprivileged GUI process.
if "--root-helper" in sys.argv:
    import json as _json, subprocess as _sp, os as _os

    ALLOWED_COMMANDS = {
        "parted", "sfdisk", "partprobe", "btrfs", "mkfs.fat", "mkfs.ext4",
        "rsync", "mount", "umount", "findmnt", "df", "blkid",
        "lsblk", "efibootmgr", "grub-mkconfig", "update-grub", "grub2-mkconfig",
        "dd", "wipefs", "sgdisk", "udevadm", "sync", "ntfsresize",
        "resize2fs", "e2fsck", "dumpe2fs", "systemctl", "7z",
        "dmsetup", "swapon", "swapoff", "fuser", "env", "chown",
        "ls", "find", "cp", "rm", "unzip", "reboot",
    }

    ALLOWED_PREFIXES = (
        "/mnt/", "/run/udev/", "/boot/", "/sys/", "/dev/", "/proc/"
    )

    def _validate_request(req):
        """Validate every JSON-RPC request before execution."""
        _t = req.get("type")

        if _t not in ("run", "mkdir", "read", "write", "unlink", "exists", "install_direct",
                      "prepare_memory_start", "cancel_memory_start"):
            return False, f"Unknown request type: {_t}"

        if _t == "run":
            cmd = req.get("cmd", [])
            if not cmd or cmd[0] not in ALLOWED_COMMANDS:
                return False, f"Command '{cmd[0] if cmd else 'empty'}' not allowed"

            # Block basic dangerous shell patterns
            cmd_str = " ".join(cmd)
            if any(p in cmd_str for p in (">>", "<<", "|", "chmod 777", "/etc/shadow", "/etc/sudoers")):
                return False, "Dangerous pattern detected in command"

        elif _t in ("mkdir", "read", "write", "unlink", "exists"):
            path = req.get("path", "")
            real_path = _os.path.realpath(path)  # Resolve ../ to prevent traversal

            if not real_path.startswith(ALLOWED_PREFIXES):
                return False, f"Path '{path}' not in allowed prefixes"

        return True, "OK"

    for _line in sys.stdin:
        try:
            _req = _json.loads(_line)
        except _json.JSONDecodeError:
            continue

        _valid, _msg = _validate_request(_req)
        if not _valid:
            _resp = {"rc": 1, "err": f"Security validation failed: {_msg}"}
            sys.stdout.write(_json.dumps(_resp) + "\n")
            sys.stdout.flush()
            continue

        _t = _req.get("type")
        try:
            if _t == "run":
                _r = _sp.run(_req["cmd"], capture_output=True, text=True,
                             input=_req.get("input"))
                _resp = {"rc": _r.returncode,
                         "out": _r.stdout or "", "err": _r.stderr or ""}
            elif _t == "mkdir":
                _os.makedirs(_req["path"], exist_ok=True)
                _resp = {"rc": 0}
            elif _t == "read":
                with open(_req["path"], "r", errors="replace") as _f:
                    _resp = {"rc": 0, "content": _f.read()}
            elif _t == "write":
                with open(_req["path"], "w") as _f:
                    _f.write(_req["content"])
                _resp = {"rc": 0}
            elif _t == "unlink":
                _os.unlink(_req["path"])
                _resp = {"rc": 0}
            elif _t == "exists":
                _resp = {"rc": 0, "exists": _os.path.exists(_req["path"])}
            elif _t == "install_direct":
                def _forward(_text):
                    sys.stdout.write(_json.dumps({"line": _text}) + "\n")
                    sys.stdout.flush()
                _resp = {"rc": install_direct(_req["system"], _req["iso"], _req["config"], _forward)}
            elif _t == "prepare_memory_start":
                prepare_memory_start(_req["iso"], _req["config"], _req["disk"])
                _resp = {"rc": 0}
            elif _t == "cancel_memory_start":
                cancel_memory_start()
                _resp = {"rc": 0}
        except Exception as _e:
            _resp = {"rc": 1, "err": str(_e)}

        sys.stdout.write(_json.dumps(_resp) + "\n")
        sys.stdout.flush()
    sys.exit(0)

import gi
gi.require_version("Gtk", "3.0")
gi.require_version("Vte", "2.91")
from gi.repository import Gtk, Gdk, GLib, Pango, Vte

import subprocess, threading, hashlib, shutil, json, time, signal, re
import pwd, secrets
import urllib.request, urllib.error
from pathlib import Path
from datetime import datetime

_is_root = os.geteuid() == 0

# ─── constants ───────────────────────────────────────────────────────────────

MIN_BOOT_GB_EXT4  = 12
MIN_BOOT_GB_FAT32 = 7
MIN_LINUX_GB      = 20
DIRECT_EFI_GB     = 1            # EFI partition of a system installed by ULLI
MiB               = 1_048_576          # 1 MiB in bytes  (2^20)
GiB               = 1_073_741_824      # 1 GiB in bytes  (2^30)

REFIND_URL      = "https://sourceforge.net/projects/refind/files/0.14.2/refind-bin-0.14.2.zip/download"
REFIND_FILENAME = "refind-bin-0.14.2.zip"
REFIND_MIB      = 100          # 100 MiB FAT32 partition for rEFInd

DISTROS = {
    "mint27": {
        "label":    "Linux Mint 27 \"Adrien\" – Cinnamon – full installation from ULLI  (~3.3 GB)",
        "filename": "linuxmint-27-cinnamon-64bit.iso",
        "sha256":   "ec7a7bf20016d2fcc571f3ab677a153086d190c2a956fd15d85e822f48aabbec",
        "size_gb":  3.3,
        "mirrors": [
            "https://mirrors.kernel.org/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso",
            "https://mirror.csclub.uwaterloo.ca/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso",
            "https://mirrors.seas.harvard.edu/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso",
        ],
        "live_path": "casper/vmlinuz",
        "direct_install": True,
        "name":     "Linux Mint 27",
        "hostname": "mint",
        "efi_label": "MINTEFI",
    },
}

# Images that ULLI recognizes in "Use existing ISO file", by the start of their volume name
KNOWN_IMAGES = {
    "CurcumaOS": {
        "system":   "curcumaos",
        "direct_install": True,
        "name":     "CurcumaOS",
        "hostname": "curcuma",
        "efi_label": "CURCUMAEFI",
    },
    "Fedora": {"hybrid": True},
    "COS_":   {"hybrid": True},      # CachyOS
}

# The installer and the image are in memory while the disk is erased
MIN_MEMORY_GB = 6

# The signed boot loader (shim 15.8) in the images of Linux Mint 27 and CurcumaOS: who signed
# it, and its Authenticode SHA-256, which is what the firmware's lists of files contain
STARTER_CA = "Microsoft Corporation UEFI CA 2011"
STARTER_HASH = "98a7fb4df6de7e9c57602d7599dc56d5c84685bf61862cdc4fbf8c58ae4367b5"

def secure_boot_problem(name):
    """Why the firmware would refuse the boot loader of a directly installed system, or None."""
    def variable(var):
        try:
            return Path("/sys/firmware/efi/efivars", var).read_bytes()[4:]
        except OSError:
            return b""
    if variable("SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c") != b"\x01":
        return None
    allowed = variable("db-d719b2cb-3d3a-4596-a3bc-dad00e67656f")
    revoked = variable("dbx-d719b2cb-3d3a-4596-a3bc-dad00e67656f")
    digest = bytes.fromhex(STARTER_HASH)
    if digest in revoked:
        return (f"Secure Boot on this computer blocks the boot loader of {name}: it is on the "
                "firmware's list of revoked files. Nothing was changed.\n\n"
                "It can only start with Secure Boot turned off in the firmware settings (BIOS).")
    if not allowed or STARTER_CA.encode() in allowed or digest in allowed:
        return None
    return (f"Secure Boot on this computer does not accept the boot loader of {name}: the firmware "
            f"does not trust the certificate \"{STARTER_CA}\". Nothing was changed.\n\n"
            "Open the firmware settings (BIOS; F2 at startup on many computers) and look in the Security or "
            "Boot section for a setting like \"Microsoft 3rd Party UEFI CA\". Turn it on, then start "
            "ULLI again. If there is no such setting, turn Secure Boot off.")

# ─── unit conversion helpers ─────────────────────────────────────────────────
#
# User-facing sizes are in decimal GB (base-10) for familiarity.
# All internal arithmetic uses MiB (base-2) since parted, sfdisk,
# and the kernel partition table all work in MiB-aligned units.
# btrfs resize targets are derived from MiB values (mib * MiB) so that
# the filesystem and partition table always agree on the exact byte count.

def gb_to_mib(gb):
    """Convert user-facing decimal GB to MiB (rounded DOWN to avoid over-allocation)."""
    return int(gb * 1_000_000_000 / MiB)

def mib_to_bytes(mib):
    """Convert MiB to exact byte count. Used for btrfs/ext resize targets."""
    return mib * MiB

def mib_to_display_gb(mib):
    """Convert MiB to a human-friendly decimal GB string value."""
    return round(mib * MiB / 1_000_000_000, 2)

def bytes_to_display_gb(b):
    """Convert bytes to human-friendly decimal GB for display."""
    return round(b / 1_000_000_000, 2)

def bytes_to_mib(b):
    """Convert bytes to MiB (rounded DOWN)."""
    return int(b / MiB)

# ─── privileged helper ────────────────────────────────────────────────────────

class PrivilegedHelper:
    """Persistent root subprocess for running privileged operations.

    Spawned once via ``pkexec`` when the first privileged call is made.
    The GUI stays unprivileged; only disk operations cross the privilege
    boundary through this JSON-over-pipes channel.
    """
    _instance = None

    @classmethod
    def get(cls):
        if cls._instance is None:
            cls._instance = cls()
        return cls._instance

    @classmethod
    def running(cls):
        return cls._instance is not None

    def __init__(self):
        script = os.path.abspath(sys.argv[0])
        try:
            self.proc = subprocess.Popen(
                ["pkexec", sys.executable, script, "--root-helper"],
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        except FileNotFoundError:
            raise RuntimeError(
                "pkexec not found. Install polkit:\n"
                "  Debian/Ubuntu:  sudo apt install policykit-1\n"
                "  Fedora/RHEL:    sudo dnf install polkit\n"
                "  Arch/CachyOS:   sudo pacman -S polkit")
        if self.proc.poll() is not None:
            raise RuntimeError(
                "Authentication cancelled or failed. "
                "Root privileges are required for disk operations.")

    def _send(self, req):
        self.proc.stdin.write(json.dumps(req) + "\n")
        self.proc.stdin.flush()
        line = self.proc.stdout.readline()
        if not line:
            raise RuntimeError(
                "Privileged helper died unexpectedly. "
                "Authentication may have been cancelled.")
        return json.loads(line)

    def run(self, cmd, input_data=None):
        req = {"type": "run", "cmd": cmd}
        if input_data is not None:
            req["input"] = input_data
        resp = self._send(req)
        return resp["rc"], (resp.get("out") or "").strip(), (resp.get("err") or "").strip()

    def makedirs(self, path):
        self._send({"type": "mkdir", "path": str(path)})

    def read_file(self, path):
        resp = self._send({"type": "read", "path": str(path)})
        return resp.get("content", "")

    def write_file(self, path, content):
        self._send({"type": "write", "path": str(path), "content": content})

    def unlink(self, path):
        self._send({"type": "unlink", "path": str(path)})

    def exists(self, path):
        resp = self._send({"type": "exists", "path": str(path)})
        return resp.get("exists", False)

    def memory_start(self, kind, **values):
        resp = self._send({"type": kind, **values})
        if resp.get("rc") != 0:
            raise RuntimeError(resp.get("err", "The restart could not be prepared."))

    def install_direct(self, system, iso, config, on_line):
        resp = self._send({"type": "install_direct", "system": system, "iso": iso, "config": config})
        while "line" in resp:
            on_line(resp["line"])
            resp = json.loads(self.proc.stdout.readline() or '{"rc": 1}')
        return resp["rc"]

    def close(self):
        if self.proc and self.proc.poll() is None:
            self.proc.stdin.close()
            self.proc.wait()

# ─── helpers ─────────────────────────────────────────────────────────────────

def run(cmd, **kw):
    if not _is_root:
        helper = PrivilegedHelper.get()
        return helper.run(cmd, input_data=kw.get("input"))
    kw.setdefault("capture_output", True)
    kw.setdefault("text", True)
    r = subprocess.run(cmd, **kw)
    out = r.stdout.strip() if r.stdout else ""
    err = r.stderr.strip() if r.stderr else ""
    return r.returncode, out, err

def get_root_fs_info():
    code, out, _ = run(["findmnt", "-n", "-o", "SOURCE,FSTYPE,TARGET", "/"])
    if code != 0:
        return None
    parts = out.split()
    if len(parts) < 3:
        return None
    device = parts[0]
    if "[" in device:
        device = device.split("[")[0]
    return {"device": device, "fstype": parts[1], "mountpoint": parts[2]}

def get_partition_info(device):
    clean_dev = device.split("[")[0] if "[" in device else device
    code, out, _ = run(["df", "--block-size=1", "--output=size,avail", clean_dev])
    if code != 0:
        code, out, _ = run(["df", "--block-size=1", "--output=size,avail", "/"])
        if code != 0:
            return None, None
    lines = []
    for l in out.strip().splitlines():
        parts = l.split()
        if parts and parts[0].isdigit():
            lines.append(l)
    if not lines:
        return None, None
    vals = lines[-1].split()
    return int(vals[0]), int(vals[1])

def priv_makedirs(path):
    if _is_root:
        os.makedirs(path, exist_ok=True)
    else:
        PrivilegedHelper.get().makedirs(path)

def priv_read_file(path):
    if _is_root:
        with open(path, "r", errors="replace") as f:
            return f.read()
    return PrivilegedHelper.get().read_file(path)

def priv_write_file(path, content):
    if _is_root:
        with open(path, "w") as f:
            f.write(content)
    else:
        PrivilegedHelper.get().write_file(path, content)

def priv_unlink(path):
    if _is_root:
        os.unlink(path)
    else:
        PrivilegedHelper.get().unlink(path)

def priv_install_direct(system, iso, config, on_line):
    if _is_root:
        return install_direct(system, iso, config, on_line)
    return PrivilegedHelper.get().install_direct(system, iso, config, on_line)

def priv_prepare_memory_start(iso, config, disk):
    if _is_root:
        prepare_memory_start(iso, config, disk)
    else:
        PrivilegedHelper.get().memory_start("prepare_memory_start", iso=iso, config=config, disk=disk)

def priv_cancel_memory_start():
    if _is_root:
        cancel_memory_start()
    else:
        PrivilegedHelper.get().memory_start("cancel_memory_start")

# ─── direct installation helpers ───────────────────────────────────────────────────────

LANGUAGES = [
    ("en_US", "English (United States)"), ("en_GB", "English (United Kingdom)"),
    ("en_AU", "English (Australia)"), ("en_CA", "English (Canada)"), ("en_IN", "English (India)"),
    ("en_IE", "English (Ireland)"), ("en_NZ", "English (New Zealand)"), ("en_ZA", "English (South Africa)"),
    ("ar_EG", "العربية"), ("bg_BG", "Български"), ("bn_BD", "বাংলা"), ("ca_ES", "Català"),
    ("cs_CZ", "Čeština"), ("da_DK", "Dansk"), ("de_DE", "Deutsch (Deutschland)"),
    ("de_AT", "Deutsch (Österreich)"), ("de_CH", "Deutsch (Schweiz)"), ("el_GR", "Ελληνικά"),
    ("es_ES", "Español (España)"), ("es_MX", "Español (México)"), ("es_AR", "Español (Argentina)"),
    ("et_EE", "Eesti"), ("eu_ES", "Euskara"), ("fa_IR", "فارسی"), ("fi_FI", "Suomi"),
    ("fr_FR", "Français (France)"), ("fr_BE", "Français (Belgique)"), ("fr_CA", "Français (Canada)"),
    ("fr_CH", "Français (Suisse)"), ("ga_IE", "Gaeilge"), ("gl_ES", "Galego"), ("he_IL", "עברית"),
    ("hi_IN", "हिन्दी"), ("hr_HR", "Hrvatski"), ("hu_HU", "Magyar"), ("id_ID", "Bahasa Indonesia"),
    ("is_IS", "Íslenska"), ("it_IT", "Italiano"), ("it_CH", "Italiano (Svizzera)"), ("ja_JP", "日本語"),
    ("ko_KR", "한국어"), ("lt_LT", "Lietuvių"), ("lv_LV", "Latviešu"), ("nb_NO", "Norsk bokmål"),
    ("nl_NL", "Nederlands (Nederland)"), ("nl_BE", "Nederlands (België)"), ("pl_PL", "Polski"),
    ("pt_BR", "Português (Brasil)"), ("pt_PT", "Português (Portugal)"), ("ro_RO", "Română"),
    ("ru_RU", "Русский"), ("sk_SK", "Slovenčina"), ("sl_SI", "Slovenščina"), ("sr_RS", "Српски"),
    ("sv_SE", "Svenska"), ("ta_IN", "தமிழ்"), ("th_TH", "ไทย"), ("tr_TR", "Türkçe"),
    ("uk_UA", "Українська"), ("vi_VN", "Tiếng Việt"), ("zh_CN", "中文（简体）"), ("zh_TW", "中文（繁體）"),
]

# "layout" or "layout:variant"
KEYBOARDS = [
    ("us", "English (US)"), ("us:intl", "English (US, international)"), ("us:dvorak", "English (Dvorak)"),
    ("us:colemak", "English (Colemak)"), ("gb", "English (UK)"), ("ie", "Irish"), ("ara", "Arabic"),
    ("be", "Belgian"), ("br", "Portuguese (Brazil)"), ("bg", "Bulgarian"), ("ca", "French (Canada)"),
    ("ch", "German (Switzerland)"), ("ch:fr", "French (Switzerland)"), ("cz", "Czech"), ("de", "German"),
    ("de:nodeadkeys", "German (no dead keys)"), ("at", "German (Austria)"), ("dk", "Danish"), ("ee", "Estonian"),
    ("es", "Spanish"), ("latam", "Spanish (Latin America)"), ("fi", "Finnish"), ("fr", "French"),
    ("fr:bepo", "French (BÉPO)"), ("gr", "Greek"), ("hr", "Croatian"), ("hu", "Hungarian"), ("il", "Hebrew"),
    ("in", "Indian"), ("ir", "Persian"), ("is", "Icelandic"), ("it", "Italian"), ("jp", "Japanese"),
    ("kr", "Korean"), ("lt", "Lithuanian"), ("lv", "Latvian"), ("nl", "Dutch"), ("no", "Norwegian"),
    ("pl", "Polish"), ("pt", "Portuguese"), ("ro", "Romanian"), ("rs", "Serbian"), ("ru", "Russian"),
    ("se", "Swedish"), ("si", "Slovenian"), ("sk", "Slovak"), ("tr", "Turkish"), ("ua", "Ukrainian"), ("vn", "Vietnamese"),
]

RESERVED_USERS = set("""root daemon bin sys adm tty disk lp mail news uucp man proxy kmem dialout fax voice
    cdrom floppy tape sudo audio dip www-data backup operator list irc src shadow utmp video sasl plugdev staff
    games users nogroup nobody input kvm render sgx netdev messagebus syslog lpadmin scanner fuse sambashare
    ssl-cert avahi pulse rtkit saned colord geoclue lightdm nm-openvpn systemd-network crontab bluetooth""".split())

def sha512_crypt(password, salt=None, rounds=5000):
    """Hash a password for /etc/shadow ("$6$…"). Python 3.13 removed its crypt module."""
    alphabet = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    salt = salt or "".join(secrets.choice(alphabet) for _ in range(16))
    p, s = password.encode(), salt.encode()
    sha = lambda data: hashlib.sha512(data).digest()
    fill = lambda block, n: (block * (n // 64 + 1))[:n]
    b = sha(p + s + p)
    a, n = p + s + fill(b, len(p)), len(p)
    while n:
        a += b if n & 1 else p
        n >>= 1
    a = sha(a)
    ps, ss = fill(sha(p * len(p)), len(p)), fill(sha(s * (16 + a[0])), len(s))
    for i in range(rounds):
        c = ps if i & 1 else a
        if i % 3: c += ss
        if i % 7: c += ps
        a = sha(c + (a if i & 1 else ps))
    out, order = "", [(i * 22 % 63, (i * 22 + 21) % 63, (i * 22 + 42) % 63) for i in range(21)]
    for x, y, z in order:
        v = a[x] << 16 | a[y] << 8 | a[z]
        out += "".join(alphabet[v >> k & 63] for k in (0, 6, 12, 18))
    out += alphabet[a[63] & 63] + alphabet[a[63] >> 6]
    return f"$6${salt}${out}"

def known_image(path):
    """The entry of KNOWN_IMAGES for an image, whatever the file is called. {} if there is none."""
    try:
        with open(path, "rb") as f:
            f.seek(32768 + 40)
            volume = f.read(32).decode("ascii", "replace")
    except OSError:
        return {}
    return next((image for start, image in KNOWN_IMAGES.items() if volume.startswith(start)), {})

def memory_gb():
    """The size of the memory as it is sold: the system itself sees a little less."""
    with open("/proc/meminfo") as f:
        return int(f.readline().split()[1]) * 1024 / GiB

def find_local_iso(filename):
    """Look for an image that is already here: the cache, ULLI's folder and its parents, Downloads."""
    here = Path(os.path.abspath(sys.argv[0])).parent
    folders = [Path.home() / ".cache" / "linux-installer", here, here.parent, here.parent.parent, Path.cwd()]
    downloads = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD)
    if downloads:
        folders.append(Path(downloads))
    for folder in folders:
        if (folder / filename).is_file():
            return str(folder / filename)
    return None

def system_defaults():
    """Language, time zone and keyboard of the running system."""
    language = (os.environ.get("LC_ALL") or os.environ.get("LANG") or "en_US").split(".")[0]
    zone = os.path.realpath("/etc/localtime").partition("/zoneinfo/")[2] or "UTC"
    keyboard = {}
    for path in ("/etc/default/keyboard", "/etc/vconsole.conf"):
        try:
            for line in open(path):
                key, _, value = line.strip().partition("=")
                keyboard.setdefault(key, value.strip("\"'"))
        except OSError:
            pass
    layout = keyboard.get("XKBLAYOUT", "us").split(",")[0] or "us"
    variant = keyboard.get("XKBVARIANT", "").split(",")[0]
    return language, zone, layout + (f":{variant}" if variant else "")

def sha256_file(path, progress_cb=None):
    h = hashlib.sha256()
    size = os.path.getsize(path)
    done = 0
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
            done += len(chunk)
            if progress_cb:
                progress_cb(done / size)
    return h.hexdigest()

def iso_cache_dir():
    d = Path.home() / ".cache" / "linux-installer"
    d.mkdir(parents=True, exist_ok=True)
    return d

def _fix_cache_permissions():
    """Fix root-owned cache dir/files left by a previous privileged run."""
    d = Path.home() / ".cache" / "linux-installer"
    if not d.exists():
        return
    uid, gid = os.getuid(), os.getgid()
    try:
        st = d.stat()
        if st.st_uid != uid or st.st_gid != gid:
            run(["chown", "-R", f"{uid}:{gid}", str(d)])
    except OSError:
        pass

# ─── disk enumeration helpers ────────────────────────────────────────────────

def get_all_disks():
    code, out, _ = run(["lsblk", "-b", "-n", "-d", "-o", "NAME,SIZE,MODEL,TYPE", "--json"])
    if code != 0:
        code, out, _ = run(["lsblk", "-b", "-n", "-d", "-o", "NAME,SIZE,MODEL,TYPE"])
        if code != 0:
            return []
        disks = []
        for line in out.splitlines():
            parts = line.split(None, 3)
            if len(parts) >= 4 and parts[3].strip() == "disk":
                disks.append({
                    "name": parts[0], "path": f"/dev/{parts[0]}",
                    "size_bytes": int(parts[1]),
                    "model": parts[2] if len(parts) > 2 else "",
                })
        return disks
    data = json.loads(out)
    disks = []
    for dev in data.get("blockdevices", []):
        if dev.get("type") != "disk":
            continue
        disks.append({
            "name": dev["name"], "path": f"/dev/{dev['name']}",
            "size_bytes": int(dev.get("size", 0)),
            "model": (dev.get("model") or "").strip(),
        })
    return disks

def get_disk_partitions(disk_path):
    code, out, _ = run(["parted", "-s", "-m", disk_path, "unit", "MiB", "print", "free"])
    if code != 0:
        return [], "gpt", 0
    partitions = []
    disk_label = "gpt"
    disk_size_mib = 0
    for line in out.splitlines():
        line = line.rstrip(";").strip()
        if not line or line == "BYT":
            continue
        cols = line.split(":")
        if len(cols) >= 6 and cols[0] == disk_path:
            disk_label = cols[5]
            try:
                disk_size_mib = int(float(cols[1].replace("MiB", "")))
            except ValueError:
                pass
            continue
        if len(cols) < 4:
            continue
        is_free = any(c.strip().lower() == "free" for c in cols)
        try:
            start_mib = int(float(cols[1].replace("MiB", "")))
            end_mib = int(float(cols[2].replace("MiB", "")))
            size_mib = int(float(cols[3].replace("MiB", "")))
        except (ValueError, IndexError):
            continue
        part_num = 0
        if not is_free and cols[0].isdigit():
            part_num = int(cols[0])
        partitions.append({
            "num": part_num, "start_mib": start_mib, "end_mib": end_mib,
            "size_mib": size_mib,
            "fstype": cols[4].strip() if len(cols) > 4 else "",
            "name": cols[5].strip() if len(cols) > 5 else "",
            "flags": cols[6].strip() if len(cols) > 6 else "",
            "is_free": is_free,
        })
    return partitions, disk_label, disk_size_mib

def get_partition_fstype(dev_path):
    code, out, _ = run(["blkid", "-o", "value", "-s", "TYPE", dev_path])
    if code == 0 and out.strip():
        return out.strip()
    return ""

def get_partition_usage(dev_path):
    code, out, _ = run(["findmnt", "-n", "-o", "TARGET", dev_path])
    if code == 0 and out.strip():
        mountpoint = out.strip()
        code2, df_out, _ = run(["df", "--block-size=1", "--output=size,avail", mountpoint])
        if code2 == 0:
            for line in df_out.strip().splitlines():
                parts = line.split()
                if parts and parts[0].isdigit():
                    return int(parts[0]), int(parts[1])
    return None, None

def get_disk_unallocated_mib(disk_path):
    parts, _, disk_size_mib = get_disk_partitions(disk_path)
    total = 0
    for p in parts:
        if p["is_free"] and p["size_mib"] > 1:
            total += p["size_mib"]
    if total == 0 and disk_size_mib > 0:
        used = sum(p["size_mib"] for p in parts if not p["is_free"])
        gap = disk_size_mib - used
        if gap > 10:
            total = gap
    return total

def get_disk_layout_text(disk_path):
    parts, label, total_mib = get_disk_partitions(disk_path)
    lines = []
    if not parts:
        lines.append(f"  [Empty disk]  {mib_to_display_gb(total_mib)} GB")
        return lines
    for p in parts:
        size_gb = mib_to_display_gb(p["size_mib"])
        if p["is_free"]:
            if size_gb > 0.01:
                lines.append(f"  [Unallocated]             {size_gb} GB")
            continue
        dev_path = _part_dev_path(disk_path, p["num"])
        fstype = get_partition_fstype(dev_path)
        name = p["name"] or ""
        flags = p["flags"] or ""
        if "boot" in flags or "esp" in flags:
            label_str = "EFI System (ESP)     "
        elif name:
            label_str = f"{name:<22}"
        elif fstype:
            label_str = f"Partition ({fstype:<8}) "
        else:
            label_str = "Partition            "
        code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", dev_path])
        mount_info = ""
        if code == 0 and mnt_out.strip():
            mountpoint = ", ".join(mnt_out.split("\n"))
            total, free = get_partition_usage(dev_path)
            if total and free:
                mount_info = f"  [mounted: {mountpoint}, Free: {bytes_to_display_gb(free)} GB]"
            else:
                mount_info = f"  [mounted: {mountpoint}]"
        lines.append(f"  {label_str} {size_gb} GB{mount_info}")
    return lines

def _part_dev_path(disk_path, part_num):
    if "nvme" in disk_path or "mmcblk" in disk_path:
        return f"{disk_path}p{part_num}"
    return f"{disk_path}{part_num}"

def _parse_bytes_value(line):
    parts = line.split()
    for i, p in enumerate(parts):
        if p == "bytes" and i > 0:
            try:
                return int(parts[i - 1])
            except ValueError:
                pass
    return 0

def _ntfs_info(dev_path):
    if not shutil.which("ntfsresize"):
        return None, None
    code, out, _ = run(["ntfsresize", "--info", "--force", dev_path])
    if code != 0:
        return None, None
    current_size = 0
    min_size = 0
    for line in out.splitlines():
        if "Current volume size" in line and "bytes" in line:
            current_size = _parse_bytes_value(line)
        elif "You might resize at" in line and "bytes" in line:
            min_size = _parse_bytes_value(line)
    if current_size > 0:
        free = current_size - min_size if min_size > 0 else current_size // 2
        return current_size, free
    return None, None

# ─── application ─────────────────────────────────────────────────────────────

class InstallerApp(Gtk.Application):
    def __init__(self):
        super().__init__(application_id="org.linux.installer")
        self.connect("activate", self.on_activate)

    def on_activate(self, app):
        win = InstallerWindow(application=app)
        win.present()


class InstallerWindow(Gtk.ApplicationWindow):
    def __init__(self, **kw):
        super().__init__(title="ULLI USB-less Linux Installer", **kw)
        display = Gdk.Display.get_default()
        monitor = display.get_primary_monitor() or display.get_monitor(0)
        geom = monitor.get_geometry()
        scale = monitor.get_scale_factor()
        scr_w, scr_h = geom.width * scale, geom.height * scale
        self._scr_h = scr_h
        if scr_h <= 900:
            win_w, win_h = 700, min(scr_h - 80, 620)
        else:
            win_w, win_h = 760, 820
        self.set_default_size(win_w, win_h)
        self.set_resizable(True)

        self.selected_distro = next(iter(DISTROS))
        self.custom_iso_path = ""
        self._direct = None          # True while installing a system completely
        self._account = None
        self.fs_info = None
        self.running = False
        self.cancel_restart = False

        settings = Gtk.Settings.get_default()
        settings.props.gtk_application_prefer_dark_theme = True

        self._apply_css()
        self._build_ui()
        self._update_boot_options()
        self.show_all()
        threading.Thread(target=self._refresh_disk_info, daemon=True).start()

    # ── option helpers ────────────────────────────────────────────────────────
    def _boot_gb(self):
        """Return boot partition size in GB based on ext4/FAT32 toggle."""
        if self._direct:
            return DIRECT_EFI_GB
        if self.ext4_boot_check.get_active():
            return MIN_BOOT_GB_EXT4
        return MIN_BOOT_GB_FAT32

    def _use_refind(self):
        """Whether rEFInd should be installed."""
        return self.refind_check.get_active() and not self._direct

    def _use_ext4_boot(self):
        """Whether the live files go to an ext4 partition."""
        return self.ext4_boot_check.get_active() and not self._direct

    def _direct_selected(self):
        """The description of the selected image if ULLI installs it completely, or None."""
        if self.custom_radio.get_active():
            image = known_image(self.custom_iso_path)
        else:
            image = dict(DISTROS[self.selected_distro], system=self.selected_distro)
        return image if image.get("direct_install") else None

    def _update_boot_options(self):
        """The live partition options mean nothing when no live system is used."""
        direct = self._direct_selected()
        self.ext4_boot_check.set_sensitive(not direct)
        self.refind_check.set_sensitive(not direct)

    # ── CSS ───────────────────────────────────────────────────────────────────
    def _apply_css(self):
        css = b"""
        window { background-color: #1a1d21; }
        * { color: #c8cdd8; }
        label { color: #c8cdd8; }
        checkbutton label, radiobutton label { color: #c8cdd8; }
        entry { background-color: #2e333d; color: #c8cdd8; border-color: #3d4350; }
        spinbutton { background-color: #2e333d; color: #c8cdd8; border-color: #3d4350; }
        spinbutton.size-spin, spinbutton.size-spin entry, spinbutton.size-spin text { background-color: #ffffff; color: #000000; }
        separator { background-color: #2e333d; }
        .header-title {
            font-family: 'IBM Plex Mono', 'Fira Mono', monospace;
            font-size: 22px; font-weight: 700;
            color: #87b94a; letter-spacing: -0.5px;
        }
        .sub-header { font-size: 11px; color: #5a6070; font-family: monospace; }
        .group-box {
            background-color: #22262d;
            border-radius: 8px;
            border: 1px solid #2e333d;
        }
        .group-label {
            font-family: 'IBM Plex Mono', monospace;
            font-size: 11px; font-weight: 700;
            color: #87b94a; letter-spacing: 1px;
        }
        .distro-radio {
            font-family: 'IBM Plex Mono', monospace;
            font-size: 12px;
        }
        .distro-radio label { color: #ffffff; }
        .distro-radio:checked label { color: #87b94a; }
        .disk-info { font-family: monospace; font-size: 11px; color: #8892a4; }
        .fs-btrfs { color: #5bc8f5; font-weight: bold; }
        .fs-other { color: #aaaaaa; }
        .log-box {
            font-family: 'Fira Code', 'Cascadia Code', monospace;
            font-size: 11px; background-color: #ffffff; color: #000000;
        }
        .log-box text { color: #000000; background-color: #ffffff; }
        .btn-start {
            background-color: #5a8a2a; color: #ffffff;
            font-family: 'IBM Plex Mono', monospace;
            font-weight: 700; font-size: 13px;
            border-radius: 6px; border: none; padding: 8px 20px;
        }
        .btn-start:hover  { background-color: #6fa038; }
        .btn-start:active { background-color: #4a7222; }
        .btn-exit {
            background-color: #2e333d; color: #8892a4;
            font-family: 'IBM Plex Mono', monospace;
            font-size: 12px; border-radius: 6px;
            border: 1px solid #3d4350; padding: 8px 20px;
        }
        .btn-exit:hover { background-color: #3d4350; color: #c8cdd8; }
        .progress-bar { min-height: 6px; }
        .progress-bar trough { background-color: #1a1d21; border-radius: 3px; }
        .progress-bar progress { background-color: #87b94a; border-radius: 3px; }
        .strategy-label {
            font-family: monospace; font-size: 11px;
            padding: 4px 8px; border-radius: 4px;
        }
        .strategy-btrfs { background-color: #1a3040; color: #5bc8f5; }
        .strategy-none  { background-color: #2a2a2a; color: #888888; }
        .btn-browse { color: #4a7222; }
        .btn-browse label { color: #e8e8e8; }
        filechooser, filechooser * { color: #000000; background-color: #ffffff; }
        filechooser entry { color: #000000; background-color: #ffffff; }
        filechooser treeview { color: #000000; background-color: #ffffff; }
        filechooser treeview:selected,
        filechooser treeview row:selected,
        filechooser treeview:selected *,
        filechooser row:selected,
        filechooser row:selected * { background-color: #4a90d9; color: #ffffff; }
        filechooser treeview header button { color: #000000; }
        filechooser placesview { color: #000000; background-color: #f0f0f0; }
        filechooser placessidebar { color: #000000; background-color: #f0f0f0; }
        filechooser placessidebar label { color: #000000; }
        filechooser placessidebar row:selected,
        filechooser placessidebar row:selected * { background-color: #4a90d9; color: #ffffff; }
        filechooser button { color: #000000; }
        filechooser button label { color: #000000; }
        filechooser label { color: #000000; }
        filechooser .path-bar button label { color: #000000; }
        .dialog-action-area button { color: #000000; }
        .dialog-action-area button label { color: #000000; }
        .disk-plan { background-color: #f5f5f5; }
        .disk-plan * { color: #1a1a1a; }
        .disk-plan label { color: #1a1a1a; }
        .disk-plan frame label { color: #333333; }
        .disk-plan radiobutton label { color: #1a1a1a; }
        .disk-plan textview, .disk-plan textview text {
            color: #000000; background-color: #ffffff;
        }
        .disk-plan combobox * { color: #1a1a1a; }
        .disk-plan button { color: #1a1a1a; }
        .disk-plan button label { color: #1a1a1a; }
        .account * { color: #1a1a1a; }
        .account { background-color: #f5f5f5; }
        .account entry { background-color: #ffffff; }
        .account .problem { color: #b3261e; }
        /* The text above is dark, so buttons must be light under dark desktop themes too */
        .account button, .disk-plan button, .dialog-action-area button:not(.suggested-action) {
            background-image: none; background-color: #e2e2e2; border: 1px solid #b8b8b8;
        }
        .account button:hover, .disk-plan button:hover,
        .dialog-action-area button:not(.suggested-action):hover { background-color: #d6d6d6; }
        .account menu, .disk-plan menu { background-color: #ffffff; }
        .account menuitem:hover, .disk-plan menuitem:hover { background-color: #d6d6d6; }
        .account button *, .account cellview { color: #1a1a1a; }
        .account button:disabled * { color: #8a8a8a; }
        .power-warn-area { background-color: #f5f5f5; padding: 12px; }
        .power-warn-area * { color: #000000; }
        .power-warn-area label { color: #000000; }
        """
        provider = Gtk.CssProvider()
        provider.load_from_data(css)
        Gtk.StyleContext.add_provider_for_screen(
            Gdk.Screen.get_default(), provider,
            Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION)

    # ── UI construction ───────────────────────────────────────────────────────
    def _build_ui(self):
        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        self.add(outer)

        main_scroll = Gtk.ScrolledWindow()
        main_scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        outer.pack_start(main_scroll, True, True, 0)

        root = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=0)
        root.set_margin_start(16); root.set_margin_end(16)
        root.set_margin_top(16); root.set_margin_bottom(16)
        main_scroll.add(root)

        # Header
        hdr = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=2)
        title = Gtk.Label(label="⚙ ULLI USB-less Linux Installer")
        title.get_style_context().add_class("header-title")
        sub = Gtk.Label(label="Dual-boot installer  ·  no USB required")
        sub.get_style_context().add_class("sub-header")
        hdr.pack_start(title, False, False, 0)
        hdr.pack_start(sub, False, False, 0)
        root.pack_start(hdr, False, False, 8)

        self.status_label = Gtk.Label(label="Ready")
        self.status_label.get_style_context().add_class("sub-header")
        root.pack_start(self.status_label, False, False, 4)
        self.progress = Gtk.ProgressBar()
        self.progress.get_style_context().add_class("progress-bar")
        root.pack_start(self.progress, False, False, 4)

        root.pack_start(self._build_distro_group(), False, False, 8)
        root.pack_start(self._build_disk_group(), False, False, 0)
        root.pack_start(self._build_log_group(), True, True, 10)

        bottom = self._build_bottom_bar()
        bottom.set_margin_start(16); bottom.set_margin_end(16)
        bottom.set_margin_bottom(16)
        outer.pack_start(bottom, False, False, 0)

    def _group_frame(self, title):
        outer = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)
        outer.get_style_context().add_class("group-box")
        outer.set_margin_bottom(2)
        lbl = Gtk.Label(label=title, xalign=0)
        lbl.get_style_context().add_class("group-label")
        lbl.set_margin_start(12); lbl.set_margin_top(8)
        outer.pack_start(lbl, False, False, 0)
        sep = Gtk.Separator()
        sep.set_margin_start(8); sep.set_margin_end(8)
        outer.pack_start(sep, False, False, 0)
        inner = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        inner.set_margin_start(12); inner.set_margin_end(12)
        inner.set_margin_bottom(12); inner.set_margin_top(4)
        outer.pack_start(inner, True, True, 0)
        return outer, inner

    def _build_distro_group(self):
        outer, inner = self._group_frame("DISTRIBUTION")
        self.mint_radio = Gtk.RadioButton.new_with_label(None, DISTROS[self.selected_distro]["label"])
        inner.pack_start(self.mint_radio, False, False, 2)

        custom_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        self.custom_radio = Gtk.RadioButton.new_with_label_from_widget(
            self.mint_radio, "Use existing ISO file:")
        for radio in (self.mint_radio, self.custom_radio):
            radio.get_style_context().add_class("distro-radio")
        self.custom_radio.connect("toggled", self._on_custom_toggled)
        custom_row.pack_start(self.custom_radio, False, False, 0)
        self.custom_entry = Gtk.Entry()
        self.custom_entry.set_sensitive(False)
        self.custom_entry.set_hexpand(True)
        custom_row.pack_start(self.custom_entry, True, True, 0)
        self.browse_btn = Gtk.Button(label="Browse…")
        self.browse_btn.set_sensitive(False)
        self.browse_btn.get_style_context().add_class("btn-browse")
        self.browse_btn.connect("clicked", self._on_browse)
        custom_row.pack_start(self.browse_btn, False, False, 0)
        inner.pack_start(custom_row, False, False, 2)
        return outer

    def _build_disk_group(self):
        outer, inner = self._group_frame("DISK INFORMATION")
        self.disk_info_label = Gtk.Label(xalign=0)
        self.disk_info_label.get_style_context().add_class("disk-info")
        self.disk_info_label.set_line_wrap(True)
        inner.pack_start(self.disk_info_label, False, False, 0)
        self.strategy_label = Gtk.Label(label="Detecting filesystem…", xalign=0)
        self.strategy_label.get_style_context().add_class("strategy-label")
        self.strategy_label.get_style_context().add_class("strategy-none")
        inner.pack_start(self.strategy_label, False, False, 4)
        return outer

    def _build_log_group(self):
        outer, inner = self._group_frame("INSTALLATION LOG")
        scroll = Gtk.ScrolledWindow()
        scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        scroll.set_min_content_height(200)
        self.log_view = Gtk.TextView()
        self.log_view.set_editable(False)
        self.log_view.set_cursor_visible(False)
        self.log_view.get_style_context().add_class("log-box")
        self.log_view.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
        self.log_buf = self.log_view.get_buffer()
        scroll.add(self.log_view)
        inner.pack_start(scroll, True, True, 0)
        return outer

    def _build_bottom_bar(self):
        bar = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=6)

        # Top row: existing checkboxes + buttons
        top_row = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        left = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        self.delete_check = Gtk.CheckButton(label="Delete ISO after installation")
        left.pack_start(self.delete_check, False, False, 0)
        self.restart_check = Gtk.CheckButton(label="Update GRUB and restart")
        self.restart_check.set_active(True)
        left.pack_start(self.restart_check, False, False, 0)
        top_row.pack_start(left, True, True, 0)

        self.start_btn = Gtk.Button(label="▶  Start Installation")
        self.start_btn.get_style_context().add_class("btn-start")
        self.start_btn.connect("clicked", self._on_start)
        top_row.pack_start(self.start_btn, False, False, 0)

        exit_btn = Gtk.Button(label="Exit")
        exit_btn.get_style_context().add_class("btn-exit")
        exit_btn.connect("clicked", lambda _: self.get_application().quit())
        top_row.pack_start(exit_btn, False, False, 0)
        bar.pack_start(top_row, False, False, 0)

        sep = Gtk.Separator()
        bar.pack_start(sep, False, False, 2)

        # Boot format and rEFInd options
        self.ext4_boot_check = Gtk.CheckButton(
            label="Use ext4 boot partition (12 GB) instead of FAT32 (7 GB)  –  "
                  "required for large distros (Bazzite, etc.) · requires rEFInd")
        self.ext4_boot_check.set_active(False)
        self.ext4_boot_check.connect("toggled", self._on_ext4_boot_toggled)
        bar.pack_start(self.ext4_boot_check, False, False, 0)

        self.refind_check = Gtk.CheckButton(
            label="Install rEFInd boot manager  –  "
                  "required for large distros (Bazzite, etc.) · requires disabling Secure Boot")
        self.refind_check.set_active(False)
        self.refind_check.connect("toggled", self._on_refind_toggled)
        bar.pack_start(self.refind_check, False, False, 0)

        return bar

    def _on_ext4_boot_toggled(self, btn):
        if btn.get_active():
            self.refind_check.set_active(True)

    def _on_refind_toggled(self, btn):
        if not btn.get_active():
            self.ext4_boot_check.set_active(False)

    # ── signal handlers ───────────────────────────────────────────────────────
    def _on_custom_toggled(self, btn):
        on = btn.get_active()
        self.custom_entry.set_sensitive(on)
        self.browse_btn.set_sensitive(on)
        self._update_boot_options()

    def _on_browse(self, _btn):
        dlg = Gtk.FileChooserDialog(
            title="Select ISO file", parent=self,
            action=Gtk.FileChooserAction.OPEN)
        dlg.add_buttons(Gtk.STOCK_CANCEL, Gtk.ResponseType.CANCEL,
                        Gtk.STOCK_OPEN, Gtk.ResponseType.OK)
        user_home = os.environ.get("HOME") or Path.home()
        dlg.set_current_folder(str(user_home))
        f = Gtk.FileFilter(); f.set_name("ISO files"); f.add_pattern("*.iso")
        dlg.add_filter(f)
        if dlg.run() == Gtk.ResponseType.OK:
            self.custom_iso_path = dlg.get_filename()
            self.custom_entry.set_text(self.custom_iso_path)
            self.custom_entry.set_tooltip_text(self.custom_iso_path)
            self._update_boot_options()
        dlg.destroy()

    def _on_start(self, _btn):
        if self.running:
            return
        threading.Thread(target=self._run_install, daemon=True).start()

    # ── disk info ─────────────────────────────────────────────────────────────
    def _refresh_disk_info(self):
        try:
            return self._refresh_disk_info_inner()
        except RuntimeError as e:
            self._ui_set_disk_info(
                f"Root privileges required:\n{e}",
                "Cannot proceed without authentication.", "strategy-none")

    def _refresh_disk_info_inner(self):
        self.fs_info = get_root_fs_info()
        if not self.fs_info:
            self._ui_set_disk_info("Could not detect root filesystem", None, None)
            return
        dev = self.fs_info["device"]
        fstype = self.fs_info["fstype"]
        total, free = get_partition_info(dev)
        total_gb = bytes_to_display_gb(total) if total else "?"
        free_gb = bytes_to_display_gb(free) if free else "?"
        text = (
            f"Device:     {dev}\n"
            f"Filesystem: {fstype}\n"
            f"Total:      {total_gb} GB\n"
            f"Free:       {free_gb} GB\n"
            f"Mountpoint: {self.fs_info['mountpoint']}")
        all_disks = get_all_disks()
        root_disk_path = ""
        if dev:
            disk_d, _ = self._resolve_disk_and_part(dev)
            if disk_d:
                root_disk_path = disk_d
        other_disks = [d for d in all_disks if d["path"] != root_disk_path]
        if fstype == "btrfs":
            strat = "STRATEGY: shrink btrfs → install to new partition"
            sc = "strategy-btrfs"
        elif other_disks:
            strat = f"Root is {fstype} (not shrinkable) – use a second drive to install"
            sc = "strategy-none"
        else:
            strat = f"WARNING: unsupported filesystem ({fstype}) – only btrfs is supported"
            sc = "strategy-none"
        self._ui_set_disk_info(text, strat, sc)

    def _ui_set_disk_info(self, text, strat, style_class):
        def _update():
            self.disk_info_label.set_text(text)
            ctx = self.strategy_label.get_style_context()
            for c in ["strategy-btrfs", "strategy-none"]:
                ctx.remove_class(c)
            if strat:
                self.strategy_label.set_text(strat)
                if style_class:
                    ctx.add_class(style_class)
        GLib.idle_add(_update)

    # ── logging ───────────────────────────────────────────────────────────────
    def log(self, msg, error=False):
        ts = datetime.now().strftime("%H:%M:%S")
        line = f"[{ts}] {msg}\n"
        def _append():
            end = self.log_buf.get_end_iter()
            self.log_buf.insert(end, line)
            self.log_view.scroll_to_iter(self.log_buf.get_end_iter(), 0, False, 0, 0)
        GLib.idle_add(_append)
        if error:
            print(f"\033[31m{line}\033[0m", end="", file=sys.stderr)
        else:
            print(line, end="")

    def set_status(self, msg):
        GLib.idle_add(self.status_label.set_text, msg)

    def set_progress(self, frac):
        GLib.idle_add(self.progress.set_fraction, min(1.0, max(0.0, frac)))

    def pulse(self):
        GLib.idle_add(self.progress.pulse)

    # ── account dialog ────────────────────────────────────────────────────────
    def _show_account_dialog(self):
        """Ask for everything the unattended installer needs. Returns a dict or None."""
        dialog = Gtk.Dialog(title=f"Set Up {self._distro_label}", transient_for=self, modal=True,
                            destroy_with_parent=True)
        area = dialog.get_content_area()
        area.get_style_context().add_class("account")
        grid = Gtk.Grid(column_spacing=12, row_spacing=8)
        for side in ("start", "end", "top", "bottom"):
            getattr(grid, f"set_margin_{side}")(16)
        area.pack_start(grid, True, True, 0)
        rows = [0]

        def row(label, widget):
            grid.attach(Gtk.Label(label=label, xalign=1), 0, rows[0], 1, 1)
            widget.set_hexpand(True)
            grid.attach(widget, 1, rows[0], 1, 1)
            rows[0] += 1
            return widget

        def combo(items, current):
            box = Gtk.ComboBoxText()
            for key, label in items:
                box.append(key, label)
            if not box.set_active_id(current):
                if current:
                    box.prepend(current, current)
                box.set_active(0)
            return box

        language, zone, keyboard = system_defaults()
        if language not in dict(LANGUAGES):
            language = next((k for k, _ in LANGUAGES if k[:3] == language[:3]), "en_US")
        zones = []
        for table in ("/usr/share/zoneinfo/tzdata.zi", "/usr/share/zoneinfo/zone1970.tab", "/usr/share/zoneinfo/zone.tab"):
            if table.endswith(".tab") and os.path.exists(table):
                zones += [l.split("\t")[2].strip() for l in open(table) if not l.startswith("#")]
        zones = sorted(set(zones) | {zone, "UTC"})

        login = os.environ.get("SUDO_USER") or pwd.getpwuid(
            int(os.environ.get("PKEXEC_UID", os.getuid()))).pw_name
        try:
            person = pwd.getpwnam(login).pw_gecos.split(",")[0] or login
        except KeyError:
            person = login
        real_name = row("Your name", Gtk.Entry(text="" if login == "root" else person, max_length=80))
        username = row("User name", Gtk.Entry(text="" if login == "root" else login, max_length=32))
        hostname = row("Computer's name", Gtk.Entry(text=self._direct["hostname"], max_length=63))
        password = row("Password", Gtk.Entry(visibility=False, input_purpose=Gtk.InputPurpose.PASSWORD))
        confirm = row("Repeat the password", Gtk.Entry(visibility=False, input_purpose=Gtk.InputPurpose.PASSWORD))
        autologin = row("", Gtk.CheckButton(label="Log in automatically"))
        lang_box = row("Language", combo(LANGUAGES, language))
        zone_box = row("Time zone", combo([(z, z.replace("_", " ")) for z in zones], zone))
        key_box = row("Keyboard", combo(KEYBOARDS, keyboard))
        fs_box = row("File system", combo([
            ("btrfs", "btrfs – recommended, supports snapshots"),
            ("ext4", "ext4")], "btrfs"))
        problem = Gtk.Label(xalign=0, wrap=True, max_width_chars=50)
        problem.get_style_context().add_class("problem")
        grid.attach(problem, 0, rows[0], 2, 1)
        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        ok = dialog.add_button("Continue", Gtk.ResponseType.OK)
        dialog.set_default_response(Gtk.ResponseType.OK)

        derived = [username.get_text()]
        def on_name(_entry):
            if username.get_text() == derived[0]:
                words = real_name.get_text().strip().lower().split()
                derived[0] = re.sub(r"[^a-z0-9_-]", "", words[0] if words else "").lstrip("-0123456789")[:32]
                username.set_text(derived[0])

        def check(*_args):
            text = ""
            if re.search(r"[:,=]", real_name.get_text()):
                text = "Your name cannot contain  :  ,  or  ="
            elif not re.fullmatch(r"[a-z_][a-z0-9_-]{0,31}", username.get_text()):
                text = "The user name needs lower-case letters, digits, - or _, and starts with a letter."
            elif username.get_text() in RESERVED_USERS:
                text = "This user name is reserved by the system."
            elif not re.fullmatch(r"[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?", hostname.get_text()):
                text = "The computer's name can have letters, digits and hyphens."
            elif not password.get_text():
                text = "Choose a password."
            elif password.get_text() != confirm.get_text():
                text = "The passwords do not match."
            problem.set_text(text)
            ok.set_sensitive(not text)

        real_name.connect("changed", on_name)
        for entry in (real_name, username, hostname, password, confirm):
            entry.connect("changed", check)
            entry.set_activates_default(True)
        check()
        dialog.show_all()
        response = dialog.run()
        account = None
        if response == Gtk.ResponseType.OK:
            layout, _, variant = key_box.get_active_id().partition(":")
            account = {
                "version": 1,
                "real_name": real_name.get_text().strip() or username.get_text(),
                "username": username.get_text(),
                "password_hash": sha512_crypt(password.get_text()),
                "hostname": hostname.get_text(),
                "autologin": autologin.get_active(),
                "language": lang_box.get_active_id(),
                "timezone": zone_box.get_active_id(),
                "keyboard_layout": layout,
                "keyboard_variant": variant,
                "filesystem": fs_box.get_active_id(),
            }
        dialog.destroy()
        return account

    def _install_direct(self, efi_dev, linux_dev, iso_path):
        """Install the system to the new partitions. Raises an error if anything fails."""
        self.log(f"Installing {self._distro_label} on {linux_dev}, EFI partition {efi_dev}…")
        run(["wipefs", "--all", linux_dev])
        config = dict(self._account)
        for key, dev in (("root_partuuid", linux_dev), ("efi_partuuid", efi_dev)):
            code, out, err = run(["blkid", "-p", "-s", "PART_ENTRY_UUID", "-o", "value", dev])
            if code != 0 or not out:
                raise RuntimeError(f"Cannot read the identifier of {dev}: {err}")
            config[key] = out
        failure = []
        full_log = iso_cache_dir() / "ulli-install.log"
        with open(full_log, "w") as log:
            def on_line(line):
                log.write(line + "\n")
                if line.startswith("PROGRESS "):
                    _, percent, text = line.split(" ", 2)
                    self.set_progress(int(percent) / 100)
                    self.set_status(f"Installing {self._distro_label}… {percent}%  {text}")
                    if text not in shown:
                        shown.add(text)
                        self.log(text)
                elif line.startswith("FAILED "):
                    failure.append(line[7:])
                elif line.startswith("WARNING: "):
                    self.log(line)
            shown = set()
            code = priv_install_direct(self._direct["system"], os.path.abspath(iso_path), config, on_line)
        if code != 0:
            raise RuntimeError((failure or ["The installer stopped."])[-1]
                               + f" Details: {full_log}")
        self.log(f"{self._distro_label} is installed. It is the first entry in the firmware's boot menu.")

    # ── disk plan dialog ────────────────────────────────────────────────────
    def _show_disk_plan(self, distro_label):
        boot_mib = gb_to_mib(self._boot_gb())
        refind_mib = REFIND_MIB if self._use_refind() else 0

        all_disks = get_all_disks()
        root_info = self.fs_info
        root_dev = root_info["device"] if root_info else ""
        root_disk_path = ""
        if root_dev:
            disk_dev, _ = self._resolve_disk_and_part(root_dev)
            if disk_dev:
                root_disk_path = disk_dev

        disk_entries = []
        for d in all_disks:
            size_gb = bytes_to_display_gb(d["size_bytes"])
            free_mib = get_disk_unallocated_mib(d["path"])
            free_gb = mib_to_display_gb(free_mib)
            is_root = (d["path"] == root_disk_path)
            prefix = f"{d['name']} (current OS)" if is_root else d["name"]
            model = d["model"] or "Disk"
            label = f"{prefix} – {model} – {size_gb} GB – Free: {free_gb} GB"
            disk_entries.append({
                "name": d["name"], "path": d["path"], "label": label,
                "is_root": is_root, "size_gb": size_gb,
                "size_mib": bytes_to_mib(d["size_bytes"]),
                "free_gb": free_gb, "free_mib": free_mib,
            })

        dialog = Gtk.Dialog(
            title="Disk Plan – Review Before Proceeding",
            transient_for=self, modal=True, destroy_with_parent=True)
        dialog.set_default_size(700, min(680, self._scr_h - 140) if self._scr_h <= 900 else 680)
        dialog.set_resizable(True)

        raw_content = dialog.get_content_area()
        content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        content.get_style_context().add_class("disk-plan")
        content.set_margin_start(16); content.set_margin_end(16)
        content.set_margin_top(12); content.set_margin_bottom(8)
        raw_content.pack_start(content, True, True, 0)

        title = Gtk.Label(label=f"Review Disk Changes for {distro_label}", xalign=0)
        title.set_markup(
            f'<span size="large" weight="bold" foreground="#1a1a1a">'
            f'Review Disk Changes for {distro_label}</span>')
        content.pack_start(title, False, False, 0)

        warn_label = Gtk.Label(xalign=0, wrap=True)
        warn_label.set_markup(
            '<span foreground="#996600">⚠  These changes modify your disk\'s partition '
            'table. Some options (like wipe &amp; reformat) will DESTROY ALL DATA on the '
            'target disk. Make sure you have a backup of important files before proceeding.'
            '</span>')
        content.pack_start(warn_label, False, False, 4)

        disk_frame = Gtk.Frame(label="Target Disk")
        disk_combo = Gtk.ComboBoxText()
        root_index = 0
        for i, de in enumerate(disk_entries):
            disk_combo.append_text(de["label"])
            if de["is_root"]:
                root_index = i
        disk_combo.set_active(root_index)
        disk_frame.add(disk_combo)
        disk_frame.set_margin_top(4)
        content.pack_start(disk_frame, False, False, 0)

        size_frame = Gtk.Frame(label="Linux Partition Size")
        size_box = Gtk.Box(orientation=Gtk.Orientation.HORIZONTAL, spacing=8)
        size_box.set_margin_start(8); size_box.set_margin_end(8)
        size_box.set_margin_top(4); size_box.set_margin_bottom(4)
        size_lbl = Gtk.Label(label="Linux size (GB):", xalign=0)
        size_box.pack_start(size_lbl, False, False, 0)
        size_adj = Gtk.Adjustment(value=30, lower=MIN_LINUX_GB, upper=500,
                                  step_increment=5, page_increment=20)
        size_spin = Gtk.SpinButton(adjustment=size_adj, climb_rate=1, digits=0)
        size_spin.get_style_context().add_class("size-spin")
        size_box.pack_start(size_spin, False, False, 0)
        size_help = Gtk.Label(label="  Minimum 20 GB · Recommended 60+ GB", xalign=0)
        size_box.pack_start(size_help, True, True, 0)
        size_frame.add(size_box)
        content.pack_start(size_frame, False, False, 0)

        strat_frame = Gtk.Frame(label="Installation Strategy")
        strat_box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        strat_box.set_margin_start(8); strat_box.set_margin_end(8)
        strat_box.set_margin_top(4); strat_box.set_margin_bottom(4)
        radio_primary = Gtk.RadioButton.new_with_label(None, "")
        radio_secondary = Gtk.RadioButton.new_with_label_from_widget(radio_primary, "")
        radio_wipe = Gtk.RadioButton.new_with_label_from_widget(radio_primary, "")
        strat_box.pack_start(radio_primary, False, False, 0)
        strat_box.pack_start(radio_secondary, False, False, 0)
        strat_box.pack_start(radio_wipe, False, False, 0)
        # Only for the disk of the running system: other disks are erased without a restart
        radio_memory = Gtk.RadioButton.new_with_label_from_widget(radio_primary, "")
        strat_box.pack_start(radio_memory, False, False, 0)
        memory_problem = self._memory_install_problem()
        strat_frame.add(strat_box)
        content.pack_start(strat_frame, False, False, 0)

        # All in one scrollable area, so that the buttons stay visible on small displays
        overview = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
        overview.get_style_context().add_class("disk-plan")
        def text_section(heading):
            frame = Gtk.Frame(label=heading)
            text = Gtk.TextView()
            text.set_editable(False); text.set_cursor_visible(False)
            text.set_monospace(True); text.set_wrap_mode(Gtk.WrapMode.WORD_CHAR)
            frame.add(text)
            overview.pack_start(frame, False, False, 0)
            return text
        layout_text = text_section("Current Disk Layout")
        changes_text = text_section("Planned Changes")
        after_text = text_section("Disk Layout After Changes")
        overview_scroll = Gtk.ScrolledWindow()
        overview_scroll.set_policy(Gtk.PolicyType.NEVER, Gtk.PolicyType.AUTOMATIC)
        overview_scroll.set_overlay_scrolling(False)      # always show that there is more
        overview_scroll.set_min_content_height(90)
        overview_scroll.add(overview)
        content.pack_start(overview_scroll, True, True, 0)

        dialog.add_button("Cancel", Gtk.ResponseType.CANCEL)
        confirm_btn = dialog.add_button("Confirm & Proceed", Gtk.ResponseType.OK)
        confirm_btn.get_style_context().add_class("suggested-action")

        plan_state = {
            "strategy": "shrink_root", "target_disk": root_disk_path,
            "shrink_dev": None, "shrink_mib": 0,
        }

        def update_all(*_args):
            idx = disk_combo.get_active()
            if idx < 0 or idx >= len(disk_entries):
                return
            linux_gb = int(size_spin.get_value())
            linux_mib = gb_to_mib(linux_gb)
            total_needed_mib = linux_mib + boot_mib + refind_mib
            total_needed_gb = mib_to_display_gb(total_needed_mib)

            sel = disk_entries[idx]
            sel_path = sel["path"]
            is_root_disk = sel["is_root"]
            plan_state["target_disk"] = sel_path

            layout_lines = get_disk_layout_text(sel_path)
            free_mib = get_disk_unallocated_mib(sel_path)
            free_gb = mib_to_display_gb(free_mib)
            if free_gb > 0.01:
                layout_lines.append("")
                layout_lines.append(f"  Total unallocated space: {free_gb} GB")
            layout_text.get_buffer().set_text("\n".join(layout_lines))

            # A disk without a partition table can only be used by the wipe strategy
            has_free = (free_mib >= (boot_mib + refind_mib + gb_to_mib(MIN_LINUX_GB if self._direct else 1))
                        and bool(get_disk_partitions(sel_path)[0]))
            boot_gb_d = mib_to_display_gb(boot_mib)
            linux_gb_d = mib_to_display_gb(linux_mib)
            boot_fs = "ext4" if self._use_ext4_boot() else "FAT32"
            refind_str = f" + {REFIND_MIB} MB rEFInd" if refind_mib else ""

            change_lines = []
            after_lines = []

            radio_memory.set_visible(is_root_disk)
            if not is_root_disk and radio_memory.get_active():
                radio_primary.set_active(True)
            size_spin.set_sensitive(not radio_memory.get_active())
            if is_root_disk:
                radio_wipe.set_visible(False)
                too_small = sel["size_mib"] < gb_to_mib(MIN_LINUX_GB)
                radio_memory.set_label(
                    f"⚠ Erase the entire disk ({sel['size_gb']} GB) and install from memory – "
                    f"this system and ALL DATA ON {sel['name']} WILL BE DESTROYED"
                    if not memory_problem and not too_small else
                    f"Erase the entire disk, installing from memory: not possible here. "
                    f"{memory_problem or 'The disk is too small.'}")
                radio_memory.get_child().set_line_wrap(True)
                radio_memory.set_sensitive(not memory_problem and not too_small)
                fstype = self.fs_info["fstype"] if self.fs_info else ""
                can_shrink = (fstype == "btrfs")

                if has_free and can_shrink:
                    radio_primary.set_label(
                        f"Shrink root btrfs partition by {total_needed_gb} GB "
                        f"for Linux ({linux_gb_d} GB) + boot ({boot_gb_d} GB){refind_str}")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(True)
                    radio_secondary.set_label(
                        f"Use existing unallocated space ({free_gb} GB) – no shrink needed")
                    radio_secondary.set_visible(True); radio_secondary.set_sensitive(True)
                    strat_frame.set_visible(True)
                elif has_free:
                    radio_primary.set_label(
                        f"Use existing unallocated space ({free_gb} GB)")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(True)
                    radio_secondary.set_visible(False)
                    strat_frame.set_visible(True)
                elif can_shrink:
                    radio_primary.set_label(
                        f"Shrink root btrfs partition by {total_needed_gb} GB")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(True)
                    radio_secondary.set_visible(False)
                    strat_frame.set_visible(True)
                else:
                    radio_primary.set_label(
                        f"Cannot proceed: {fstype} is not shrinkable and no free space")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(False)
                    radio_secondary.set_visible(False)
                    strat_frame.set_visible(True)

                use_free = has_free and radio_secondary.get_visible() and radio_secondary.get_active()
                if not can_shrink and has_free:
                    use_free = True

                if use_free:
                    plan_state["strategy"] = "use_free_root"
                    plan_state["shrink_dev"] = None
                    plan_state["shrink_mib"] = 0
                    change_lines.append("  1. Root partition is NOT modified")
                    change_lines.append(
                        f"  2. Create {boot_gb_d} GB {boot_fs} boot partition (LINUX_LIVE)")
                    change_lines.append(
                        f"  3. Remaining space for Linux installer")
                    step = 4
                    if refind_mib:
                        change_lines.append(
                            f"  {step}. Create {REFIND_MIB} MB FAT32 rEFInd partition (at end of free space)")
                        step += 1
                    change_lines.append(
                        f"  {step}. Configure boot for {distro_label}")

                    for p_line in get_disk_layout_text(sel_path):
                        if "[Unallocated]" not in p_line:
                            after_lines.append(p_line.rstrip() + "  (unchanged)")
                    remain_gb = mib_to_display_gb(free_mib - boot_mib - refind_mib)
                    if remain_gb > 0:
                        after_lines.append(
                            f"  [Unallocated – Linux]  {remain_gb} GB  ← for installer")
                    after_lines.append(
                        f"  LINUX_LIVE ({boot_fs})    {boot_gb_d} GB  ← {distro_label}")
                    if refind_mib:
                        after_lines.append(
                            f"  REFIND (FAT32)        {mib_to_display_gb(REFIND_MIB)} GB  ← rEFInd")
                elif not can_shrink:
                    plan_state["strategy"] = "blocked"
                    change_lines.append("  Choose another disk, or erase this one."
                                        if radio_memory.get_sensitive() else "  Choose another disk.")
                else:
                    plan_state["strategy"] = "shrink_root"
                    plan_state["shrink_dev"] = root_dev
                    plan_state["shrink_mib"] = total_needed_mib

                    root_total, _ = get_partition_info(root_dev)
                    root_size_gb = bytes_to_display_gb(root_total or 0)
                    new_size_gb = round(root_size_gb - total_needed_gb, 2)

                    change_lines.append(
                        f"  1. Shrink root ({root_dev}) from "
                        f"{root_size_gb} GB to {new_size_gb} GB  (−{total_needed_gb} GB)")
                    change_lines.append(
                        f"  2. Create {boot_gb_d} GB {boot_fs} boot partition (LINUX_LIVE)")
                    change_lines.append(
                        f"  3. Leave {linux_gb_d} GB for Linux installer")
                    step = 4
                    if refind_mib:
                        change_lines.append(
                            f"  {step}. Create {REFIND_MIB} MB FAT32 rEFInd partition (at end of free space)")
                        step += 1
                    change_lines.append(
                        f"  {step}. Configure boot for {distro_label}")

                    parts, _, _ = get_disk_partitions(sel_path)
                    _, root_part_num = self._resolve_disk_and_part(root_dev)
                    for p in parts:
                        if p["is_free"]:
                            continue
                        s_gb = mib_to_display_gb(p["size_mib"])
                        if p["num"] == root_part_num:
                            after_lines.append(
                                f"  Root ({root_dev})       {new_size_gb} GB  (shrunk)")
                            after_lines.append(
                                f"  LINUX_LIVE ({boot_fs})    {boot_gb_d} GB  ← {distro_label}")
                            after_lines.append(
                                f"  [Unallocated – Linux]  {linux_gb_d} GB  ← for installer")
                            if refind_mib:
                                after_lines.append(
                                    f"  REFIND (FAT32)        {mib_to_display_gb(REFIND_MIB)} GB  ← rEFInd")
                        else:
                            dev_p = _part_dev_path(sel_path, p["num"])
                            lbl = p["name"] or get_partition_fstype(dev_p) or "Partition"
                            after_lines.append(f"  {lbl:<22} {s_gb} GB")

            else:
                # Other disk
                SHRINKABLE_FS = ("btrfs", "ext4", "ext3", "ext2", "ntfs")
                shrinkable = []
                parts, _, _ = get_disk_partitions(sel_path)
                for p in parts:
                    if p["is_free"] or p["num"] == 0:
                        continue
                    dev_p = _part_dev_path(sel_path, p["num"])
                    fs = get_partition_fstype(dev_p)
                    if fs in SHRINKABLE_FS:
                        total_b, free_b = get_partition_usage(dev_p)
                        if not total_b or not free_b:
                            if fs == "ntfs":
                                total_b, free_b = _ntfs_info(dev_p)
                            if not total_b or not free_b:
                                part_size_b = p["size_mib"] * MiB
                                total_b = part_size_b
                                free_b = part_size_b // 2
                        if free_b > mib_to_bytes(total_needed_mib):
                            shrinkable.append({
                                "dev": dev_p, "num": p["num"], "fstype": fs,
                                "size_gb": mib_to_display_gb(p["size_mib"]),
                                "free_gb": bytes_to_display_gb(free_b),
                            })

                has_shrinkable = len(shrinkable) > 0

                non_shrinkable_fs = []
                for p in parts:
                    if p["is_free"] or p["num"] == 0:
                        continue
                    dev_p = _part_dev_path(sel_path, p["num"])
                    fs = get_partition_fstype(dev_p)
                    if fs and fs not in SHRINKABLE_FS and fs not in ("vfat", "swap", ""):
                        non_shrinkable_fs.append({"dev": dev_p, "fstype": fs,
                            "size_gb": mib_to_display_gb(p["size_mib"])})

                if has_free:
                    radio_primary.set_label(
                        f"Use existing unallocated space ({free_gb} GB) on {sel['name']}")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(True)
                    if not radio_primary.get_active() and not radio_secondary.get_active() \
                            and not radio_wipe.get_active():
                        radio_primary.set_active(True)
                else:
                    radio_primary.set_visible(False)
                    radio_primary.set_active(False)

                if has_shrinkable:
                    best = max(shrinkable, key=lambda s: s["free_gb"])
                    radio_secondary.set_label(
                        f"Shrink {best['dev']} ({best['fstype']}, {best['size_gb']} GB, "
                        f"{best['free_gb']} GB free) to make space")
                    radio_secondary.set_visible(True); radio_secondary.set_sensitive(True)
                    if not has_free and not radio_wipe.get_active():
                        radio_secondary.set_active(True)
                else:
                    radio_secondary.set_visible(False)
                    radio_secondary.set_active(False)

                wipe_min = 512 + boot_mib + refind_mib + gb_to_mib(MIN_LINUX_GB if self._direct else 1)
                disk_size_ok = (sel["size_mib"] >= wipe_min)
                radio_wipe.set_label(
                    f"⚠ Wipe & reformat entire disk ({sel['size_gb']} GB) – "
                    f"ALL DATA ON {sel['name']} WILL BE DESTROYED")
                radio_wipe.set_visible(True)
                radio_wipe.set_sensitive(disk_size_ok)

                if not has_free and not has_shrinkable:
                    radio_primary.set_label(
                        f"No unallocated space or shrinkable partitions on {sel['name']}")
                    radio_primary.set_visible(True); radio_primary.set_sensitive(False)
                    if non_shrinkable_fs:
                        fs_list = ", ".join(
                            f"{x['dev']} ({x['fstype']})" for x in non_shrinkable_fs)
                        radio_secondary.set_label(
                            f"Cannot shrink {fs_list} – only btrfs/ext4/NTFS can be resized")
                        radio_secondary.set_visible(True); radio_secondary.set_sensitive(False)
                    if disk_size_ok and not radio_wipe.get_active():
                        radio_wipe.set_active(True)

                strat_frame.set_visible(True)

                using_wipe = radio_wipe.get_visible() and radio_wipe.get_active()
                using_shrink = (has_shrinkable and
                    radio_secondary.get_visible() and radio_secondary.get_active())
                if has_shrinkable and not has_free and not using_wipe:
                    using_shrink = True

                if using_wipe:
                    plan_state["strategy"] = "wipe_disk"
                    plan_state["shrink_dev"] = None
                    plan_state["shrink_mib"] = 0
                    esp_mib = 512
                    usable_gb = mib_to_display_gb(sel["size_mib"] - esp_mib - boot_mib - refind_mib)
                    change_lines.append("  ⚠ WARNING: This will ERASE ALL DATA on this disk!")
                    change_lines.append("")
                    change_lines.append("  1. Root partition is NOT modified (different disk)")
                    change_lines.append(
                        f"  2. Wipe {sel['name']} and create a new GPT partition table")
                    change_lines.append(f"  3. Create 512 MB EFI System Partition (ESP)")
                    if self._direct:
                        usable_gb = mib_to_display_gb(sel["size_mib"] - esp_mib)
                        change_lines.append(f"  4. Install {distro_label} in the other ~{usable_gb} GB")
                        step = 5
                    else:
                        change_lines.append(
                            f"  4. Create {boot_gb_d} GB {boot_fs} boot partition (LINUX_LIVE)")
                        change_lines.append(
                            f"  5. Leave ~{usable_gb} GB unallocated for Linux installer")
                        step = 6
                    if refind_mib:
                        change_lines.append(
                            f"  {step}. Create {REFIND_MIB} MB FAT32 rEFInd partition (at end of disk)")
                        step += 1
                    change_lines.append(
                        f"  {step}. Configure boot for {distro_label}")

                    after_lines.append(f"  EFI System (ESP)       0.5 GB  ← UEFI boot files")
                    if not self._direct:
                        after_lines.append(
                            f"  LINUX_LIVE ({boot_fs})    {boot_gb_d} GB  ← {distro_label}")
                    after_lines.append(
                        f"  [Unallocated – Linux]  ~{usable_gb} GB  ← for installer")
                    if refind_mib:
                        after_lines.append(
                            f"  REFIND (FAT32)        {mib_to_display_gb(REFIND_MIB)} GB  ← rEFInd")

                elif using_shrink:
                    best = max(shrinkable, key=lambda s: s["free_gb"])
                    plan_state["strategy"] = "other_disk_shrink"
                    plan_state["shrink_dev"] = best["dev"]
                    plan_state["shrink_mib"] = total_needed_mib
                    new_size_gb = round(best["size_gb"] - total_needed_gb, 2)
                    change_lines.append("  1. Root partition is NOT modified (different disk)")
                    change_lines.append(
                        f"  2. Shrink {best['dev']} from {best['size_gb']} GB to "
                        f"{new_size_gb} GB  (−{total_needed_gb} GB)")
                    change_lines.append(
                        f"  3. Create {boot_gb_d} GB {boot_fs} boot partition (LINUX_LIVE)")
                    change_lines.append(
                        f"  4. Leave {linux_gb_d} GB for Linux installer")
                    step = 5
                    if refind_mib:
                        change_lines.append(
                            f"  {step}. Create {REFIND_MIB} MB FAT32 rEFInd partition (at end of free space)")
                        step += 1
                    change_lines.append(
                        f"  {step}. Configure boot for {distro_label}")

                elif has_free:
                    plan_state["strategy"] = "other_disk_free"
                    plan_state["shrink_dev"] = None
                    plan_state["shrink_mib"] = 0
                    change_lines.append("  1. Root partition is NOT modified (different disk)")
                    change_lines.append(
                        f"  2. Create {boot_gb_d} GB {boot_fs} (LINUX_LIVE) on {sel['name']}")
                    change_lines.append(
                        f"  3. Remaining space for installer")
                    step = 4
                    if refind_mib:
                        change_lines.append(
                            f"  {step}. Create {REFIND_MIB} MB FAT32 rEFInd partition (at end of free space)")
                        step += 1
                    change_lines.append(
                        f"  {step}. Configure boot for {distro_label}")
                else:
                    plan_state["strategy"] = "blocked"
                    change_lines.append("  Cannot proceed with this disk.")
                    if non_shrinkable_fs:
                        change_lines.append("")
                        for nf in non_shrinkable_fs:
                            change_lines.append(
                                f"  {nf['dev']} is {nf['fstype']} ({nf['size_gb']} GB) – cannot be shrunk.")
                        change_lines.append("")
                        change_lines.append("  To use this disk:")
                        change_lines.append("    – Back up data, shrink/delete partitions with GParted")
                        change_lines.append("    – Re-run ULLI (it will detect the free space)")

            if is_root_disk and radio_memory.get_active():
                plan_state["strategy"] = "erase_from_memory"
                change_lines = [
                    "  ⚠ WARNING: This erases this system and ALL DATA on this disk!", "",
                    f"  1. Restart into an installer that runs only in memory",
                    f"  2. Erase {sel['name']} completely, with every system and file on it",
                    f"  3. Create a 0.5 GB EFI partition and install {distro_label} in the rest",
                    f"  4. Restart into {distro_label}"]
                after_lines = [f"  EFI System (ESP)       0.5 GB",
                               f"  {distro_label.ljust(21)}  ~{round(sel['size_gb'] - 0.5, 1)} GB  ← the new system"]
            elif self._direct:
                change_lines[:] = [self._direct_text(l) for l in change_lines]
                after_lines[:] = [self._direct_text(l) for l in after_lines]
            changes_text.get_buffer().set_text("\n".join(change_lines))
            after_text.get_buffer().set_text(
                "\n".join(after_lines) if after_lines else "(see planned changes above)")
            confirm_btn.set_sensitive(plan_state["strategy"] != "blocked")

        disk_combo.connect("changed", update_all)
        radio_primary.connect("toggled", update_all)
        radio_secondary.connect("toggled", update_all)
        radio_wipe.connect("toggled", update_all)
        radio_memory.connect("toggled", update_all)
        size_spin.connect("value-changed", update_all)
        update_all()

        dialog.show_all()
        update_all()
        while True:
            response = dialog.run()
            if response != Gtk.ResponseType.OK or plan_state["strategy"] != "erase_from_memory" \
                    or self._confirm_erase(dialog, disk_entries[disk_combo.get_active()], distro_label):
                break
        dialog.destroy()

        if response == Gtk.ResponseType.OK:
            return {
                "approved": True,
                "strategy": plan_state["strategy"],
                "target_disk": plan_state["target_disk"],
                "shrink_dev": plan_state["shrink_dev"],
                "shrink_mib": plan_state["shrink_mib"],
                "linux_mib": gb_to_mib(int(size_spin.get_value())),
            }
        return None

    def _memory_install_problem(self):
        """Why the disk of the running system cannot be erased from memory, or an empty text."""
        if self.custom_radio.get_active() or not self._direct or self._direct["system"] != "mint27":
            return "It is only available for the choice Linux Mint 27."
        # The system sees less than what is installed: accept 5.4 GB and more as 6
        if memory_gb() < MIN_MEMORY_GB * 0.9:
            return f"It needs {MIN_MEMORY_GB} GB of memory, this computer has {memory_gb():.1f} GB."
        if not shutil.which("efibootmgr"):
            return "The program efibootmgr is missing."
        problem = image_source("/")
        if isinstance(problem, str) and isinstance(image_source(iso_cache_dir()), str):
            return f"The start-up cannot read this system's partition: {problem}."
        return ""

    def _confirm_erase(self, parent, disk, distro_label):
        """Name the disk and what is on it, and ask for an explicit yes."""
        dlg = Gtk.MessageDialog(transient_for=parent, modal=True, message_type=Gtk.MessageType.WARNING,
                                buttons=Gtk.ButtonsType.NONE, text=f"Erase {disk['label'].split(' – Free')[0]}?")
        dlg.format_secondary_text(
            f"Everything on this disk will be deleted, including the system you are using now:\n\n"
            + "\n".join(get_disk_layout_text(disk["path"])) +
            f"\n\n{distro_label} will be the only system on it. This cannot be undone.\n"
            "Copy your files to another disk first, and keep the computer plugged in.")
        check = Gtk.CheckButton(label=f"Yes, delete everything on {disk['name']}")
        dlg.get_message_area().pack_start(check, False, False, 8)
        dlg.get_message_area().get_style_context().add_class("power-warn-area")
        dlg.add_button("Cancel", Gtk.ResponseType.CANCEL)
        erase = dlg.add_button("Erase disk and install", Gtk.ResponseType.OK)
        erase.get_style_context().add_class("destructive-action")
        erase.set_sensitive(False)
        check.connect("toggled", lambda c: erase.set_sensitive(c.get_active()))
        dlg.set_default_response(Gtk.ResponseType.CANCEL)
        check.show()
        answer = dlg.run()
        dlg.destroy()
        return answer == Gtk.ResponseType.OK

    def _erase_from_memory(self, disk, iso_path):
        """Prepare the restart into the installer in memory, then restart unless it is cancelled."""
        self.set_status("Preparing the restart…")
        self.log("Preparing the restart into the installer in memory…")
        priv_prepare_memory_start(os.path.abspath(iso_path), self._account, disk)
        self.log(f"Ready. The next start erases {disk} and installs {self._distro_label}.")
        answer, done = [None], threading.Event()
        def ask():
            dlg = Gtk.MessageDialog(transient_for=self, modal=True, message_type=Gtk.MessageType.WARNING,
                                    buttons=Gtk.ButtonsType.NONE, text="The computer restarts now")
            dlg.add_button("Cancel, erase nothing", Gtk.ResponseType.CANCEL)
            dlg.add_button("Restart now", Gtk.ResponseType.OK)
            dlg.get_message_area().get_style_context().add_class("power-warn-area")
            left = [30]
            def tick():
                if left[0] <= 0:
                    dlg.response(Gtk.ResponseType.OK)
                    return False
                dlg.format_secondary_text(
                    f"In {left[0]} seconds the computer restarts, erases {disk} and installs "
                    f"{self._distro_label}. Save your work in other programs.")
                left[0] -= 1
                return True
            tick()
            timer = GLib.timeout_add(1000, tick)
            answer[0] = dlg.run()
            if left[0] > 0:
                GLib.source_remove(timer)
            dlg.destroy()
            done.set()
            return False
        GLib.idle_add(ask)
        done.wait()
        if answer[0] == Gtk.ResponseType.OK:
            self.set_status("Restarting…")
            run(["systemctl", "reboot"])
            return
        priv_cancel_memory_start()
        self.log("Cancelled. Nothing was erased, and the next start is a normal one.")
        self.set_status("Ready")

    def _direct_text(self, line):
        """Describe the plan for a system that ULLI installs itself."""
        name = self._distro_label
        for old, new in (
                ("boot partition (LINUX_LIVE)", f"EFI partition for {name}"),
                ("(LINUX_LIVE)", f"EFI partition for {name}"),
                ("LINUX_LIVE (FAT32)", f"{name} EFI".ljust(18)),
                ("[Unallocated – Linux]", name.ljust(21)),
                ("← for installer", "← the new system"),
                ("unallocated for Linux installer", f"for {name} and install it there"),
                ("for Linux installer", f"for {name} and install it there"),
                ("Remaining space for installer", f"Install {name} in the remaining space"),
                ("Leave ", "Use ")):
            line = line.replace(old, new)
        return line.replace(f"Remaining space for {name} and install it there",
                            f"Install {name} in the remaining space")

    def _show_power_warning_dialog(self):
        dlg = Gtk.MessageDialog(
            transient_for=self, modal=True,
            message_type=Gtk.MessageType.WARNING,
            buttons=Gtk.ButtonsType.OK,
            text="Keep your computer plugged in")
        dlg.format_secondary_text(
            "A partition resize is about to begin. Power loss during this process "
            "could corrupt your partition table.\n\n"
            "Make sure your computer is connected to AC power before continuing.")
        dlg.get_message_area().get_style_context().add_class("power-warn-area")
        dlg.run()
        dlg.destroy()

    # ── installation entry point ───────────────────────────────────────────────
    def _run_install(self):
        self.running = True
        GLib.idle_add(self.start_btn.set_sensitive, False)
        try:
            self._do_install()
        except Exception as e:
            self.log(f"FATAL ERROR: {e}", error=True)
            self.set_status("Installation failed!")
        finally:
            self.running = False
            GLib.idle_add(self.start_btn.set_sensitive, True)
            GLib.idle_add(self.set_progress, 0)

    def _do_install(self):
        self.log("=" * 52)
        self.log("Linux Live Installer starting")
        self.log("=" * 52)
        _fix_cache_permissions()

        self.fs_info = get_root_fs_info()
        if not self.fs_info:
            self.log("Cannot detect root filesystem.", error=True)
            return

        fstype = self.fs_info["fstype"]
        device = self.fs_info["device"]
        distro_key = self.selected_distro
        custom_mode = self.custom_radio.get_active()
        if custom_mode and not os.path.isfile(self.custom_iso_path):
            self.log("Select an ISO file first, with \"Browse…\".", error=True)
            self.set_status("Select an ISO file")
            return
        distro = known_image(self.custom_iso_path) if custom_mode else DISTROS[distro_key]

        self.log(f"Root device : {device}")
        self.log(f"Filesystem  : {fstype}")
        if custom_mode:
            iso_basename = os.path.basename(self.custom_iso_path) if self.custom_iso_path else "unknown"
            self.log(f"Distro      : Custom ISO – {iso_basename}")
            distro_label = os.path.splitext(iso_basename)[0]
        else:
            self.log(f"Distro      : {distro['label']}")
            distro_label = distro["label"].split("(")[0].strip()
        self._distro_label = distro_label

        self._direct = self._direct_selected()
        if self._direct:
            self._distro_label = distro_label = self._direct["name"]
            if not os.path.isdir("/sys/firmware/efi"):
                self.log(f"{distro_label} can only be installed from ULLI on a computer that "
                         "started in UEFI mode.", error=True)
                return
            if not custom_mode and not distro["mirrors"] and not find_local_iso(distro["filename"]):
                self.log(f"{distro['filename']} was not found. Put it next to ULLI or in your "
                         "Downloads folder, or choose \"Use existing ISO file\" and select it.", error=True)
                return
            problem = secure_boot_problem(distro_label)
            if problem:
                self.log(problem.replace("\n\n", " "), error=True)
                self.set_status("Secure Boot does not accept this system")
                def show_problem():
                    dialog = Gtk.MessageDialog(
                        transient_for=self, modal=True, message_type=Gtk.MessageType.ERROR,
                        buttons=Gtk.ButtonsType.CLOSE, text="Secure Boot would stop this installation")
                    dialog.format_secondary_text(problem)
                    dialog.run()
                    dialog.destroy()
                    return False
                GLib.idle_add(show_problem)
                return
            account_event = threading.Event()
            def ask_account():
                self._account = self._show_account_dialog()
                account_event.set()
                return False
            GLib.idle_add(ask_account)
            account_event.wait()
            if not self._account:
                self.log("Installation cancelled by user.")
                self.set_status("Ready")
                return

        plan_result = [None]
        plan_event = threading.Event()
        def show_plan_on_main():
            plan_result[0] = self._show_disk_plan(distro_label)
            plan_event.set()
            return False
        GLib.idle_add(show_plan_on_main)
        plan_event.wait()

        plan = plan_result[0]
        if not plan or not plan.get("approved"):
            self.log("Installation cancelled by user.")
            self.set_status("Ready")
            return

        strategy = plan["strategy"]
        target_disk = plan["target_disk"]
        shrink_dev = plan.get("shrink_dev")
        shrink_mib = plan.get("shrink_mib", 0)
        linux_mib = plan.get("linux_mib", gb_to_mib(30))
        self.log(f"Disk plan approved. Strategy: {strategy}, Target: {target_disk}")
        self.log(f"Target size : {mib_to_display_gb(linux_mib)} GB ({linux_mib} MiB)")

        # Resolve ISO
        if custom_mode:
            iso_path = self.custom_iso_path
            if not iso_path or not os.path.exists(iso_path):
                self.log("No valid ISO selected.", error=True)
                return
            self.log(f"Custom ISO: {iso_path}")
        else:
            iso_path = str(iso_cache_dir() / distro["filename"])
            if self._direct:
                iso_path = find_local_iso(distro["filename"])
                if iso_path:
                    self.log(f"Found {iso_path}")
                    if not self._verify_checksum(iso_path, distro["sha256"]):
                        self.log("The file is damaged or a different version. Nothing was changed. "
                                 + ("Delete it, and ULLI downloads the right one." if distro["mirrors"] else
                                    "Choose \"Use existing ISO file\" to install it anyway."), error=True)
                        return
                else:
                    iso_path = str(iso_cache_dir() / distro["filename"])
                    if not self._download_iso(distro, iso_path):
                        return
            elif os.path.exists(iso_path):
                sz = os.path.getsize(iso_path)
                self.log(f"Found cached ISO ({bytes_to_display_gb(sz)} GB): {iso_path}")
                ok = self._verify_checksum(iso_path, distro["sha256"])
                if not ok:
                    self.log("Checksum mismatch – re-downloading.", error=True)
                    os.unlink(iso_path)
                    if not self._download_iso(distro, iso_path):
                        return
            else:
                if not self._download_iso(distro, iso_path):
                    return

        if strategy == "wipe_disk":
            _, source, _ = run(["findmnt", "-n", "-o", "SOURCE", "--target", iso_path])
            if self._resolve_disk_and_part(source.strip().split("[")[0])[0] == target_disk:
                self.log("The ISO file is on the disk that would be erased. "
                         "Move it to another disk first.", error=True)
                return

        self._boot_part_dev = None

        if strategy == "erase_from_memory":
            self._erase_from_memory(target_disk, iso_path)
            return

        if strategy in ("shrink_root", "other_disk_shrink"):
            warn_event = threading.Event()
            def _show_warn():
                self._show_power_warning_dialog()
                warn_event.set()
                return False
            GLib.idle_add(_show_warn)
            warn_event.wait()

        ok = False
        if strategy == "shrink_root":
            if fstype != "btrfs":
                self.log(f"Cannot shrink root: {fstype} not btrfs.", error=True)
                return
            ok = self._strategy_btrfs(device, linux_mib, iso_path, distro, distro_key, custom_mode)
        elif strategy in ("use_free_root", "other_disk_free"):
            ok = self._strategy_use_free(target_disk, linux_mib, iso_path, distro, distro_key, custom_mode)
        elif strategy == "other_disk_shrink":
            if not shrink_dev:
                self.log("No partition selected to shrink.", error=True)
                return
            ok = self._strategy_other_disk_shrink(
                target_disk, shrink_dev, shrink_mib, linux_mib,
                iso_path, distro, distro_key, custom_mode)
        elif strategy == "wipe_disk":
            ok = self._strategy_wipe_disk(
                target_disk, linux_mib, iso_path, distro, distro_key, custom_mode)
        else:
            self.log(f"Unknown strategy: {strategy}", error=True)
            return

        if not ok:
            self.log("Installation aborted.", error=True)
            return

        if self.delete_check.get_active() and not custom_mode and \
                Path(iso_path).parent == iso_cache_dir():
            try:
                os.unlink(iso_path)
                self.log("ISO file deleted.")
            except Exception as e:
                self.log(f"Could not delete ISO: {e}")

        # rEFInd boot entry is configured by _install_refind() if enabled
        self._update_grub()

        if self.restart_check.get_active():
            self._do_restart()

        self.set_status("Installation complete!")
        self.log("=" * 52)
        self.log("All done! Review the log above for any warnings.")
        self.log("=" * 52)

    # ── ISO download / verify ─────────────────────────────────────────────────
    def _download_iso(self, distro, dest):
        for i, url in enumerate(distro["mirrors"]):
            host = url.split("/")[2]
            self.log(f"Trying mirror {i+1}/{len(distro['mirrors'])}: {host}")
            self.set_status(f"Connecting to {host}…")
            try:
                req = urllib.request.Request(url, headers={"User-Agent": "linux-installer/1.0"})
                with urllib.request.urlopen(req, timeout=30) as resp:
                    total = int(resp.headers.get("Content-Length", 0))
                    total_mb = round(total / 1e6, 1)
                    done = 0
                    with open(dest, "wb") as f:
                        while True:
                            chunk = resp.read(1 << 17)
                            if not chunk:
                                break
                            f.write(chunk)
                            done += len(chunk)
                            if total:
                                frac = done / total
                                mb = round(done / 1e6, 1)
                                GLib.idle_add(self.progress.set_fraction, frac)
                                self.set_status(
                                    f"Downloading {frac*100:.0f}%  {mb} / {total_mb} MB")
                self.log(f"Download complete: {bytes_to_display_gb(os.path.getsize(dest))} GB")
                GLib.idle_add(self.progress.set_fraction, 0)

                if not self._verify_checksum(dest, distro["sha256"]):
                    self.log("Checksum failed – trying next mirror.", error=True)
                    os.unlink(dest)
                    continue
                return True
            except Exception as e:
                self.log(f"Download error: {e}", error=True)
                if os.path.exists(dest):
                    os.unlink(dest)

        self.log("All download mirrors failed.", error=True)
        self.log(f"Please download manually and place at:\n  {dest}", error=True)
        return False

    def _verify_checksum(self, path, expected):
        self.log("Verifying SHA-256 checksum…")
        self.set_status("Verifying ISO integrity…")
        def progress_cb(frac):
            GLib.idle_add(self.progress.set_fraction, frac)
            self.set_status(f"Checksumming… {frac*100:.0f}%")
        actual = sha256_file(path, progress_cb)
        GLib.idle_add(self.progress.set_fraction, 0)
        if actual == expected:
            self.log("✓ Checksum OK")
            return True
        self.log(f"✗ Expected: {expected}", error=True)
        self.log(f"✗ Actual:   {actual}", error=True)
        return False

    # ── shared partition helpers ──────────────────────────────────────────────

    def _resize_partition_entry(self, disk_dev, part_num, part_start_mib, new_size_mib):
        """Shrink a partition table entry via sfdisk (with parted fallback)."""
        new_part_end_mib = part_start_mib + new_size_mib
        new_size_sectors = new_size_mib * 2048
        self.log(f"Shrinking partition {part_num}: end → {new_part_end_mib} MiB "
                 f"({new_size_sectors} sectors)")
        self.set_status("Shrinking partition…")

        rc = 1
        if shutil.which("sfdisk"):  # Linux Mint 27 does not install it
            rc, _, sfdisk_err = run(
                ["sfdisk", "--no-reread", "-N", str(part_num), disk_dev],
                input=f"{part_num}: size={new_size_sectors}\n")
            if rc != 0:
                self.log(f"sfdisk resize failed: {sfdisk_err}", error=True)
        if rc != 0:
            self.log("Resizing with parted…")
            part_name = os.path.basename(_part_dev_path(disk_dev, part_num))
            with open(f"/sys/class/block/{part_name}/start") as f:
                start_byte = int(f.read()) * 512
            parted = ["env", "LANG=C", "LC_ALL=C", "parted"]
            # Let the partition table cover the whole disk first, or parted asks about that too
            run(parted + ["-s", "-f", disk_dev, "print"])
            # With -s parted refuses to shrink, so answer its questions instead: that the
            # partition is in use and that shrinking can lose data
            rc2, _, parted_err = run(
                parted + ["---pretend-input-tty", "--", disk_dev,
                          "resizepart", str(part_num), f"{start_byte + mib_to_bytes(new_size_mib) - 1}B"],
                input="Yes\nYes\n")
            if rc2 != 0:
                self.log(f"Partition resize failed: {parted_err}", error=True)
                return None

        run(["partprobe", disk_dev])
        time.sleep(2)

        parts, _, _ = get_disk_partitions(disk_dev)
        for p in parts:
            if not p["is_free"] and p["num"] == part_num:
                self.log(f"Partition {part_num} now ends at {p['end_mib']} MiB.")
                return p["end_mib"]

        self.log("Cannot read partition table after resize.", error=True)
        return None

    def _create_partitions(self, disk_path, boot_start, boot_end,
                            linux_start_hint, linux_end_str, is_gpt):
        """Create LINUX_LIVE, optionally REFIND, and linux partitions.
        Returns (boot_dev, linux_dev, refind_dev_or_None) or None."""
        use_refind = self._use_refind()
        linux_start = boot_end + 1
        refind_start = 0
        refind_end = 0

        if use_refind:
            if linux_end_str == "100%":
                _, _, disk_size_mib = get_disk_partitions(disk_path)
                refind_end = disk_size_mib - 1
                refind_start = refind_end - REFIND_MIB
                linux_end_str = f"{refind_start - 1}MiB"
            else:
                orig_end = int(float(linux_end_str.replace("MiB", "")))
                refind_end = orig_end
                refind_start = refind_end - REFIND_MIB
                linux_end_str = f"{refind_start - 1}MiB"

        self.log(f"Creating partitions: boot {boot_start}-{boot_end} MiB" +
                 (f", refind {refind_start}–{refind_end} MiB" if use_refind else "") +
                 f", linux {linux_start}–{linux_end_str}")
        self.set_status("Creating partitions…")

        boot_fs_hint = "ext4" if self._use_ext4_boot() else "fat32"
        if is_gpt:
            parts_cmd = ["mkpart", "EFI" if self._direct else "LINUX_LIVE", boot_fs_hint,
                         f"{boot_start}MiB", f"{boot_end}MiB"]
            if use_refind:
                parts_cmd += ["mkpart", "REFIND", "fat32",
                              f"{refind_start}MiB", f"{refind_end}MiB"]
            parts_cmd += ["mkpart", "Linux" if self._direct else "linux", "ext4",
                          f"{linux_start}MiB", linux_end_str]
        else:
            parts_cmd = ["mkpart", "primary", boot_fs_hint,
                         f"{boot_start}MiB", f"{boot_end}MiB"]
            if use_refind:
                parts_cmd += ["mkpart", "primary", "fat32",
                              f"{refind_start}MiB", f"{refind_end}MiB"]
            parts_cmd += ["mkpart", "primary", "ext4",
                          f"{linux_start}MiB", linux_end_str]

        code, _, err = run(["parted", "-s", "--", disk_path] + parts_cmd)
        if code != 0:
            self.log(f"parted mkpart: {err} – retrying without FS hints", error=True)
            if is_gpt:
                parts_cmd2 = ["mkpart", "LINUX_LIVE",
                              f"{boot_start}MiB", f"{boot_end}MiB"]
                if use_refind:
                    parts_cmd2 += ["mkpart", "REFIND",
                                   f"{refind_start}MiB", f"{refind_end}MiB"]
                parts_cmd2 += ["mkpart", "linux",
                               f"{linux_start}MiB", linux_end_str]
            else:
                parts_cmd2 = ["mkpart", "primary",
                              f"{boot_start}MiB", f"{boot_end}MiB"]
                if use_refind:
                    parts_cmd2 += ["mkpart", "primary",
                                   f"{refind_start}MiB", f"{refind_end}MiB"]
                parts_cmd2 += ["mkpart", "primary",
                               f"{linux_start}MiB", linux_end_str]
            code, _, err2 = run(["parted", "-s", "--", disk_path] + parts_cmd2)
            if code != 0:
                self.log(f"Cannot create partitions: {err2}", error=True)
                return None

        time.sleep(2)
        run(["partprobe", disk_path])
        time.sleep(2)

        parts, _, _ = get_disk_partitions(disk_path)
        boot_num = linux_num = None
        refind_num = None
        for p in parts:
            if p["is_free"] or p["num"] == 0:
                continue
            if abs(p["start_mib"] - boot_start) <= 2:
                boot_num = p["num"]
            elif use_refind and abs(p["start_mib"] - refind_start) <= 2:
                refind_num = p["num"]
            elif abs(p["start_mib"] - linux_start) <= 2:
                linux_num = p["num"]

        if boot_num is None or linux_num is None or (use_refind and refind_num is None):
            self.log(f"Cannot identify new partitions (boot={boot_num}, "
                     f"refind={refind_num}, linux={linux_num}). "
                     f"Expected starts: {boot_start}, "
                     + (f"{refind_start}, " if use_refind else "")
                     + f"{linux_start} MiB", error=True)
            return None

        boot_dev = _part_dev_path(disk_path, boot_num)
        linux_dev = _part_dev_path(disk_path, linux_num)
        refind_dev = _part_dev_path(disk_path, refind_num) if use_refind else None
        self.log(f"Boot partition  : {boot_dev}")
        if refind_dev:
            self.log(f"rEFInd partition: {refind_dev}")
        self.log(f"Linux partition : {linux_dev}")
        return boot_dev, linux_dev, refind_dev

    def _format_and_populate_boot(self, boot_dev, iso_path, distro, distro_key):
        """Format boot_dev, mount it, copy ISO contents. Returns True on success."""
        if self._direct:
            self._iso_path = iso_path
            code, _, err = run(["mkfs.fat", "-F32", "-n", self._direct["efi_label"], boot_dev])
            if code != 0:
                self.log(f"mkfs.fat failed: {err}", error=True)
            return code == 0
        use_ext4 = self._use_ext4_boot()
        if use_ext4:
            self.set_status("Formatting boot partition ext4…")
            code, _, err = run(["mkfs.ext4", "-F", "-L", "LINUX_LIVE", boot_dev])
            if code != 0:
                self.log(f"mkfs.ext4 failed: {err}", error=True)
                return False
        else:
            self.set_status("Formatting boot partition FAT32…")
            code, _, err = run(["mkfs.fat", "-F32", "-n", "LINUX_LIVE", boot_dev])
            if code != 0:
                self.log(f"mkfs.fat failed: {err}", error=True)
                return False

        mnt = "/mnt/linux_installer_boot"
        priv_makedirs(mnt)
        run(["mount", boot_dev, mnt])
        try:
            ok = self._copy_iso_to_mount(iso_path, mnt, distro, distro_key)
        finally:
            run(["umount", mnt])
        return ok

    def _finalize_strategy(self, boot_dev, linux_dev, refind_dev, distro_label):
        """Install rEFInd if enabled, or set direct UEFI boot entry. Log results."""
        if self._direct:
            self._install_direct(boot_dev, linux_dev, self._iso_path)
            return
        self.log(f"Boot partition ready at {boot_dev}.")
        self.log(f"Linux partition at {linux_dev} – "
                 "the installer will format this during installation.")
        self._boot_part_dev = boot_dev
        if refind_dev and self._use_refind():
            self._install_refind(refind_dev, boot_dev, distro_label)
        else:
            # No rEFInd — set UEFI boot entry pointing directly at the
            # FAT32 LINUX_LIVE partition (firmware can read FAT32 natively)
            self._set_uefi_boot_entry_direct(boot_dev, distro_label)
        self._write_boot_instructions(
            boot_dev=boot_dev, linux_dev=linux_dev, distro_label=distro_label)

    # ── rEFInd download and install ───────────────────────────────────────────
    def _download_refind(self):
        """Download rEFInd binary zip. Returns path or None."""
        dest = str(iso_cache_dir() / REFIND_FILENAME)
        if os.path.exists(dest):
            self.log(f"Found cached rEFInd: {dest}")
            return dest
        self.log("Downloading rEFInd boot manager…")
        self.set_status("Downloading rEFInd…")
        try:
            req = urllib.request.Request(
                REFIND_URL, headers={"User-Agent": "linux-installer/1.0"})
            with urllib.request.urlopen(req, timeout=60) as resp:
                total = int(resp.headers.get("Content-Length", 0))
                done = 0
                with open(dest, "wb") as f:
                    while True:
                        chunk = resp.read(1 << 17)
                        if not chunk:
                            break
                        f.write(chunk)
                        done += len(chunk)
                        if total:
                            GLib.idle_add(self.progress.set_fraction, done / total)
                            self.set_status(f"Downloading rEFInd… {done*100//total}%")
            GLib.idle_add(self.progress.set_fraction, 0)
            self.log(f"rEFInd downloaded: {round(os.path.getsize(dest)/1e6,1)} MB")
            return dest
        except Exception as e:
            self.log(f"rEFInd download failed: {e}", error=True)
            if os.path.exists(dest):
                os.unlink(dest)
            return None

    def _install_refind(self, refind_dev, boot_dev, distro_label):
        """Format rEFInd partition, extract rEFInd, write config, set UEFI entry."""
        self.log("")
        self.log("━━ Installing rEFInd boot manager ━━")

        refind_zip = self._download_refind()
        if not refind_zip:
            self.log("Cannot install rEFInd without the download.", error=True)
            return

        self.log(f"Formatting rEFInd partition {refind_dev} as FAT32…")
        self.set_status("Formatting rEFInd partition…")
        code, _, err = run(["mkfs.fat", "-F32", "-n", "REFIND", refind_dev])
        if code != 0:
            self.log(f"mkfs.fat failed: {err}", error=True)
            return

        refind_mnt = "/mnt/linux_installer_refind"
        priv_makedirs(refind_mnt)
        code, _, err = run(["mount", refind_dev, refind_mnt])
        if code != 0:
            self.log(f"Cannot mount rEFInd partition: {err}", error=True)
            return

        try:
            extract_dir = "/mnt/linux_installer_refind_extract"
            priv_makedirs(extract_dir)
            self.log("Extracting rEFInd…")
            self.set_status("Extracting rEFInd…")
            code, _, err = run(["unzip", "-o", refind_zip, "-d", extract_dir])
            if code != 0:
                self.log(f"unzip failed: {err}", error=True)
                return

            refind_src = os.path.join(extract_dir, "refind-bin-0.14.2", "refind")
            efi_boot = os.path.join(refind_mnt, "EFI", "BOOT")
            priv_makedirs(efi_boot)

            self.log("Copying rEFInd files…")
            self.set_status("Installing rEFInd…")

            # Copy refind_x64.efi as default UEFI loader
            run(["cp",
                 os.path.join(refind_src, "refind_x64.efi"),
                 os.path.join(efi_boot, "BOOTx64.EFI")])

            # Copy filesystem drivers (ext4 needed to read LINUX_LIVE)
            drivers_dst = os.path.join(efi_boot, "drivers_x64")
            priv_makedirs(drivers_dst)
            drivers_src = os.path.join(refind_src, "drivers_x64")
            for drv in ["ext4_x64.efi", "ext2_x64.efi"]:
                src = os.path.join(drivers_src, drv)
                code_chk, _, _ = run(["ls", src])
                if code_chk == 0:
                    run(["cp", src, drivers_dst])
                    self.log(f"  Copied driver: {drv}")

            # Copy icons
            icons_src = os.path.join(refind_src, "icons")
            icons_dst = os.path.join(efi_boot, "icons")
            code_chk, _, _ = run(["ls", icons_src])
            if code_chk == 0:
                run(["rsync", "-a", f"{icons_src}/", f"{icons_dst}/"])
                self.log("  Copied rEFInd icons.")

            # Detect boot layout on LINUX_LIVE
            boot_mnt_chk = "/mnt/linux_installer_refind_bootchk"
            priv_makedirs(boot_mnt_chk)
            code, _, _ = run(["mount", "-o", "ro", boot_dev, boot_mnt_chk])
            boot_mounted = (code == 0)

            has_pxeboot = has_casper = has_live = False
            extra_args = ""

            if boot_mounted:
                has_pxeboot = os.path.exists(
                    os.path.join(boot_mnt_chk, "images", "pxeboot", "vmlinuz"))
                has_casper = os.path.exists(
                    os.path.join(boot_mnt_chk, "casper", "vmlinuz"))
                has_live = os.path.exists(
                    os.path.join(boot_mnt_chk, "live", "vmlinuz"))

                # Extract kernel args from distro's grub.cfg
                for cfg_path in ["EFI/BOOT/grub.cfg", "boot/grub2/grub.cfg",
                                 "boot/grub/grub.cfg"]:
                    full = os.path.join(boot_mnt_chk, cfg_path)
                    if os.path.exists(full):
                        try:
                            content = priv_read_file(full)
                            for line in content.splitlines():
                                s = line.strip()
                                if s.startswith("linux") or s.startswith("linuxefi"):
                                    parts = s.split()
                                    args = []
                                    for p in parts[2:]:
                                        if p.startswith("root="):
                                            continue
                                        if "CDLABEL=" in p or "LABEL=" in p:
                                            p = re.sub(
                                                r'(CDLABEL=|LABEL=)\S+',
                                                r'\g<1>LINUX_LIVE', p)
                                        args.append(p)
                                    extra_args = " ".join(args)
                                    break
                        except Exception:
                            pass
                        if extra_args:
                            break
                run(["umount", boot_mnt_chk])

            # Write refind.conf
            self.log("Writing rEFInd configuration…")
            conf = (
                "# rEFInd configuration – generated by ULLI\n"
                "timeout 10\n"
                "use_graphics_for linux\n"
                "scanfor internal,external,manual\n"
                "scan_all_linux_kernels false\n"
                "\n")

            if has_pxeboot:
                if not extra_args:
                    extra_args = "rd.live.image rhgb quiet"
                conf += (
                    f'menuentry "{distro_label}" {{\n'
                    f'  volume LINUX_LIVE\n'
                    f'  loader /images/pxeboot/vmlinuz\n'
                    f'  initrd /images/pxeboot/initrd.img\n'
                    f'  options "root=live:LABEL=LINUX_LIVE {extra_args}"\n'
                    f'}}\n\n'
                    f'menuentry "{distro_label} (verbose)" {{\n'
                    f'  volume LINUX_LIVE\n'
                    f'  loader /images/pxeboot/vmlinuz\n'
                    f'  initrd /images/pxeboot/initrd.img\n'
                    f'  options "root=live:LABEL=LINUX_LIVE rd.live.image"\n'
                    f'}}\n')
            elif has_casper:
                if not extra_args:
                    extra_args = "quiet splash"
                conf += (
                    f'menuentry "{distro_label}" {{\n'
                    f'  volume LINUX_LIVE\n'
                    f'  loader /casper/vmlinuz\n'
                    f'  initrd /casper/initrd\n'
                    f'  options "boot=casper {extra_args}"\n'
                    f'}}\n')
            elif has_live:
                if not extra_args:
                    extra_args = "boot=live components quiet splash"
                conf += (
                    f'menuentry "{distro_label}" {{\n'
                    f'  volume LINUX_LIVE\n'
                    f'  loader /live/vmlinuz\n'
                    f'  initrd /live/initrd.img\n'
                    f'  options "{extra_args}"\n'
                    f'}}\n')
            else:
                conf += "# Unknown layout – rEFInd will auto-scan.\n"

            priv_write_file(os.path.join(efi_boot, "refind.conf"), conf)
            self.log("rEFInd configuration written.")

            self._set_uefi_boot_entry_refind(refind_dev, distro_label)
            self.log("rEFInd installed successfully.")
            self.log(f"  rEFInd partition: {refind_dev}")

        finally:
            run(["umount", refind_mnt])

    def _set_uefi_boot_entry_refind(self, refind_dev, distro_label):
        """Create UEFI NVRAM entry pointing at the rEFInd FAT32 partition."""
        if not os.path.isdir("/sys/firmware/efi"):
            self.log("System is not UEFI – skipping boot entry.")
            return
        if not shutil.which("efibootmgr"):
            self.log("efibootmgr not found.", error=True)
            return

        disk_dev, part_num = self._resolve_disk_and_part(refind_dev)
        if not disk_dev or not part_num:
            self.log(f"Cannot resolve disk/partition for {refind_dev}", error=True)
            return

        entry_name = "rEFInd – ULLI"
        loader = "\\EFI\\BOOT\\BOOTx64.EFI"

        # Remove existing ULLI rEFInd entries
        code, efi_out, _ = run(["efibootmgr", "-v"])
        if code == 0:
            for line in efi_out.splitlines():
                if "refind" in line.lower() and "ulli" in line.lower():
                    m = re.match(r"Boot(\w{4})", line)
                    if m:
                        self.log(f"Removing existing entry Boot{m.group(1)}")
                        run(["efibootmgr", "-b", m.group(1), "-B"])

        self.log(f"Creating UEFI boot entry: \"{entry_name}\"")
        self.log(f"  Disk: {disk_dev}  Partition: {part_num}  Loader: {loader}")

        code, out, err = run([
            "efibootmgr", "--create",
            "--disk", disk_dev,
            "--part", str(part_num),
            "--label", entry_name,
            "--loader", loader])
        if code != 0:
            self.log(f"efibootmgr --create failed: {err}", error=True)
            return

        new_boot_num = None
        m = re.search(r"Boot(\w{4})\*?\s+" + re.escape(entry_name), out)
        if m:
            new_boot_num = m.group(1)
        if not new_boot_num:
            code, efi_out, _ = run(["efibootmgr"])
            for line in efi_out.splitlines():
                if entry_name in line:
                    m = re.match(r"Boot(\w{4})", line)
                    if m:
                        new_boot_num = m.group(1)
                        break

        if new_boot_num:
            code, efi_out, _ = run(["efibootmgr"])
            boot_order = ""
            for line in efi_out.splitlines():
                if line.startswith("BootOrder:"):
                    boot_order = line.split(":")[1].strip()
                    break
            order_entries = [e.strip() for e in boot_order.split(",") if e.strip()]
            order_entries = [e for e in order_entries if e != new_boot_num]
            new_order = ",".join([new_boot_num] + order_entries)
            code, _, err = run(["efibootmgr", "-o", new_order])
            if code == 0:
                self.log(f"UEFI boot order set: {new_order}")
                self.log(f"Boot{new_boot_num} (\"{entry_name}\") is now the default.")
            else:
                self.log(f"Could not set boot order: {err}", error=True)
        else:
            self.log("UEFI entry created but could not determine boot number.")

        code, efi_out, _ = run(["efibootmgr"])
        if code == 0:
            self.log("Current UEFI boot entries:")
            for line in efi_out.splitlines():
                self.log(f"  {line}")

    def _set_uefi_boot_entry_direct(self, boot_part_dev, distro_label):
        """Create a UEFI boot entry pointing directly at the FAT32 LINUX_LIVE
        partition. Only works when the boot partition is FAT32."""
        self.log("Configuring UEFI boot entry (direct)…")
        self.set_status("Setting UEFI boot order…")

        if not os.path.isdir("/sys/firmware/efi"):
            self.log("System is not UEFI – skipping UEFI boot entry.")
            self.log("You may need to select the boot device manually from "
                     "your BIOS/legacy boot menu.")
            return

        if not shutil.which("efibootmgr"):
            self.log("efibootmgr not found. Install with: sudo apt install efibootmgr",
                     error=True)
            return

        disk_dev, part_num = self._resolve_disk_and_part(boot_part_dev)
        if not disk_dev or not part_num:
            self.log(f"Cannot resolve disk/partition for {boot_part_dev}", error=True)
            return

        # Mount the boot partition to find the EFI loader
        mnt = "/mnt/linux_installer_efi_check"
        priv_makedirs(mnt)
        code, _, _ = run(["mount", "-o", "ro", boot_part_dev, mnt])
        if code != 0:
            code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", boot_part_dev])
            if code == 0 and mnt_out:
                mnt = mnt_out.strip()
            else:
                self.log("Cannot mount boot partition to find EFI loader.", error=True)
                return

        efi_loader = None
        efi_search_paths = [
            "EFI/BOOT/BOOTx64.EFI", "EFI/BOOT/bootx64.efi",
            "EFI/BOOT/grubx64.efi", "EFI/boot/BOOTx64.EFI",
            "EFI/boot/bootx64.efi",
        ]
        for rel_path in efi_search_paths:
            full = os.path.join(mnt, rel_path)
            if os.path.exists(full):
                efi_loader = "\\" + rel_path.replace("/", "\\")
                break

        if not efi_loader:
            efi_dir = os.path.join(mnt, "EFI")
            if os.path.isdir(efi_dir):
                for root, dirs, files in os.walk(efi_dir):
                    for f in files:
                        if f.lower().endswith(".efi"):
                            rel = os.path.relpath(os.path.join(root, f), mnt)
                            efi_loader = "\\" + rel.replace("/", "\\")
                            break
                    if efi_loader:
                        break

        run(["umount", mnt])

        if not efi_loader:
            self.log("No EFI bootloader found on the boot partition.", error=True)
            self.log("You may need to boot from the UEFI firmware menu manually.")
            return

        self.log(f"Found EFI loader: {efi_loader}")

        entry_name = distro_label.split("–")[0].strip().rstrip('"').strip()

        # Remove existing entries with the same name
        code, efi_out, _ = run(["efibootmgr", "-v"])
        if code == 0:
            for line in efi_out.splitlines():
                if entry_name.lower() in line.lower():
                    m = re.match(r"Boot(\w{4})", line)
                    if m:
                        boot_num = m.group(1)
                        self.log(f"Removing existing UEFI entry Boot{boot_num}")
                        run(["efibootmgr", "-b", boot_num, "-B"])

        self.log(f"Creating UEFI boot entry: \"{entry_name}\"")
        self.log(f"  Disk: {disk_dev}  Partition: {part_num}  Loader: {efi_loader}")

        code, out, err = run([
            "efibootmgr", "--create",
            "--disk", disk_dev,
            "--part", str(part_num),
            "--label", entry_name,
            "--loader", efi_loader])
        if code != 0:
            self.log(f"efibootmgr --create failed: {err}", error=True)
            self.log("You may need to select the boot device from the UEFI firmware menu.")
            return

        new_boot_num = None
        m = re.search(r"Boot(\w{4})\*?\s+" + re.escape(entry_name), out)
        if m:
            new_boot_num = m.group(1)

        if not new_boot_num:
            code, efi_out, _ = run(["efibootmgr"])
            for line in efi_out.splitlines():
                if entry_name in line:
                    m = re.match(r"Boot(\w{4})", line)
                    if m:
                        new_boot_num = m.group(1)
                        break

        if new_boot_num:
            code, efi_out, _ = run(["efibootmgr"])
            boot_order = ""
            for line in efi_out.splitlines():
                if line.startswith("BootOrder:"):
                    boot_order = line.split(":")[1].strip()
                    break
            order_entries = [e.strip() for e in boot_order.split(",") if e.strip()]
            order_entries = [e for e in order_entries if e != new_boot_num]
            new_order = ",".join([new_boot_num] + order_entries)
            code, _, err = run(["efibootmgr", "-o", new_order])
            if code == 0:
                self.log(f"UEFI boot order set: {new_order}")
                self.log(f"Boot{new_boot_num} (\"{entry_name}\") is now the default.")
            else:
                self.log(f"Could not set boot order: {err}", error=True)
        else:
            self.log("UEFI entry created but could not determine its boot number.")
            self.log("Check with: sudo efibootmgr -v")

        code, efi_out, _ = run(["efibootmgr"])
        if code == 0:
            self.log("Current UEFI boot entries:")
            for line in efi_out.splitlines():
                self.log(f"  {line}")

    # ── btrfs strategy ────────────────────────────────────────────────────────
    def _strategy_btrfs(self, device, linux_mib, iso_path, distro, distro_key, custom_mode):
        """Shrink root btrfs, resize partition entry, create partitions."""
        self.log("")
        self.log("━━ Strategy: btrfs shrink + new partition ━━")

        boot_mib = gb_to_mib(self._boot_gb())
        refind_mib = REFIND_MIB if self._use_refind() else 0
        total_shrink_mib = linux_mib + boot_mib + refind_mib

        # Get btrfs usage
        self.set_status("Querying btrfs filesystem usage…")
        code, out, err = run(["btrfs", "filesystem", "usage", "-b", "/"])
        if code != 0:
            self.log(f"btrfs usage failed: {err}", error=True)
            return False

        dev_size = used = 0
        for line in out.splitlines():
            stripped = line.strip()
            if stripped.startswith("Device size:"):
                dev_size = int(stripped.split(":")[1].strip().split()[0])
            elif stripped.startswith("Used:"):
                used = int(stripped.split(":")[1].strip().split()[0])

        free_bytes = dev_size - used
        needed_bytes = mib_to_bytes(total_shrink_mib)
        safe_free = free_bytes - (10 * GiB)

        self.log(f"btrfs device size : {bytes_to_display_gb(dev_size)} GB")
        self.log(f"btrfs used        : {bytes_to_display_gb(used)} GB")
        self.log(f"Available to shrink: {bytes_to_display_gb(safe_free)} GB")

        if safe_free < needed_bytes:
            self.log(
                f"Not enough space! Need {mib_to_display_gb(total_shrink_mib)} GB, "
                f"have only {bytes_to_display_gb(safe_free)} GB safe to use.", error=True)
            return False

        new_fs_size_mib = bytes_to_mib(dev_size) - total_shrink_mib
        new_fs_size_bytes = mib_to_bytes(new_fs_size_mib)

        self.log(f"Shrinking btrfs to {mib_to_display_gb(new_fs_size_mib)} GB "
                 f"({new_fs_size_mib} MiB, {new_fs_size_bytes} bytes)…")
        self.set_status("Shrinking btrfs filesystem (this may take a while)…")

        code, out, err = self._resize_btrfs("/", new_fs_size_bytes)
        if code != 0:
            self.log(f"btrfs resize failed: {err}", error=True)
            self.log("TIP: try running 'btrfs balance start /' first.", error=True)
            return False
        self.log("btrfs filesystem shrunk successfully.")

        # Verify shrink
        self.set_status("Verifying btrfs shrink…")
        code2, out2, _ = run(["btrfs", "filesystem", "usage", "-b", "/"])
        if code2 == 0:
            actual_size = 0
            for line in out2.splitlines():
                stripped = line.strip()
                if stripped.startswith("Device size:"):
                    actual_size = int(stripped.split(":")[1].strip().split()[0])
            if actual_size > 0:
                tolerance = 100 * MiB
                if actual_size > new_fs_size_bytes + tolerance:
                    self.log(
                        f"Post-shrink check failed: btrfs still reports "
                        f"{bytes_to_display_gb(actual_size)} GB, expected "
                        f"{bytes_to_display_gb(new_fs_size_bytes)} GB. "
                        f"Aborting to avoid partition table corruption.", error=True)
                    return False
                self.log(f"Post-shrink verified: btrfs is now "
                         f"{bytes_to_display_gb(actual_size)} GB.")

        # Find parent disk and partition
        disk_dev, part_num = self._resolve_disk_and_part(device)
        if not disk_dev:
            self.log("Cannot resolve parent disk for partition.", error=True)
            return False
        self.log(f"Disk: {disk_dev}  Partition: {part_num}")

        parts, disk_label, _ = get_disk_partitions(disk_dev)
        is_gpt = "gpt" in disk_label.lower()

        part_start_mib = part_end_mib = None
        next_part_start_mib = None
        for p in parts:
            if p["is_free"]:
                continue
            if p["num"] == part_num:
                part_start_mib = p["start_mib"]
                part_end_mib = p["end_mib"]
            elif p["num"] > part_num and next_part_start_mib is None:
                next_part_start_mib = p["start_mib"]

        if part_start_mib is None or part_end_mib is None:
            self.log("Cannot determine partition boundaries.", error=True)
            return False

        new_part_size_mib = new_fs_size_mib
        current_part_size_mib = part_end_mib - part_start_mib
        if new_part_size_mib > current_part_size_mib:
            self.log(f"New partition size ({new_part_size_mib} MiB) would exceed "
                     f"current ({current_part_size_mib} MiB). Aborting.", error=True)
            return False

        actual_new_end = self._resize_partition_entry(
            disk_dev, part_num, part_start_mib, new_part_size_mib)
        if actual_new_end is None:
            self.log("You may need to grow btrfs back: btrfs filesystem resize max /", error=True)
            return False

        boot_start = actual_new_end + 1
        boot_end = boot_start + boot_mib
        if next_part_start_mib is not None:
            linux_end_str = f"{next_part_start_mib - 1}MiB"
        else:
            linux_end_str = "100%"

        result = self._create_partitions(
            disk_dev, boot_start, boot_end, 0, linux_end_str, is_gpt)
        if result is None:
            return False
        boot_part_dev, linux_part_dev, refind_part_dev = result

        if not self._format_and_populate_boot(boot_part_dev, iso_path, distro, distro_key):
            return False

        self._finalize_strategy(boot_part_dev, linux_part_dev, refind_part_dev,
                                self._distro_label)
        return True

    # ── use-free-space strategy ───────────────────────────────────────────────
    def _strategy_use_free(self, disk_path, linux_mib, iso_path, distro,
                           distro_key, custom_mode):
        self.log("")
        self.log("━━ Strategy: use existing unallocated space ━━")

        boot_mib = gb_to_mib(self._boot_gb())
        refind_mib = REFIND_MIB if self._use_refind() else 0
        total_needed_mib = linux_mib + boot_mib + refind_mib

        parts, disk_label, _ = get_disk_partitions(disk_path)
        is_gpt = "gpt" in disk_label.lower()

        best_free = None
        for p in parts:
            if p["is_free"] and p["size_mib"] >= total_needed_mib:
                if best_free is None or p["size_mib"] > best_free["size_mib"]:
                    best_free = p

        if not best_free:
            self.log("No suitable unallocated region found on disk.", error=True)
            return False

        self.log(f"Using free region: {best_free['start_mib']}–{best_free['end_mib']} MiB "
                 f"({mib_to_display_gb(best_free['size_mib'])} GB)")

        boot_start = best_free["start_mib"] + 1
        boot_end = boot_start + boot_mib
        linux_end_str = f"{best_free['end_mib'] - 1}MiB"

        result = self._create_partitions(
            disk_path, boot_start, boot_end, 0, linux_end_str, is_gpt)
        if result is None:
            return False
        boot_dev, linux_dev, refind_dev = result

        if not self._format_and_populate_boot(boot_dev, iso_path, distro, distro_key):
            return False

        self._finalize_strategy(boot_dev, linux_dev, refind_dev, self._distro_label)
        return True

    # ── filesystem shrink helpers ─────────────────────────────────────────────
    def _resize_btrfs(self, mountpoint, size_bytes):
        """Resize a mounted btrfs. A swap file in use cannot be moved: pause it meanwhile."""
        def fs_uuid(path):
            return run(["findmnt", "-n", "-o", "UUID", "-T", path])[1].strip()

        def offset(path):
            code, out, _ = run(["btrfs", "inspect-internal", "map-swapfile", "-r", path])
            return out.strip() if code == 0 else ""

        with open("/proc/swaps") as f:
            swaps = [line.split() for line in f.read().splitlines()[1:]]
        uuid = fs_uuid(mountpoint)
        paused = []
        try:
            for fields in swaps:
                path = fields[0]
                if fields[1] != "file" or not uuid or fs_uuid(path) != uuid:
                    continue
                before = offset(path)
                self.log(f"Pausing the swap file {path}")
                code, out, err = run(["swapoff", path])
                if code != 0:
                    return code, out, f"the swap file {path} is in use: {err}"
                paused.append((path, before))
            return run(["btrfs", "filesystem", "resize", str(size_bytes), mountpoint])
        finally:
            for path, before in paused:
                code, _, err = run(["swapon", path])
                if code != 0:
                    self.log(f"The swap file {path} could not be switched on again: {err}", error=True)
                after = offset(path)
                if before and after and before != after:
                    self._update_resume_offset(before, after)

    def _update_resume_offset(self, before, after):
        """Hibernation finds the swap file by its place on the disk, which has changed."""
        config = "/etc/default/grub.d/62_live-installer-resume.cfg"
        if run(["grep", "-q", f"resume_offset={before}\\b", config])[0] != 0:
            return
        run(["sed", "-i", f"s/resume_offset={before}\\b/resume_offset={after}/", config])
        code, _, err = run(["update-grub"])
        if code != 0:
            self.log(f"Hibernation needs 'sudo update-grub' to work again: {err}", error=True)

    def _shrink_btrfs(self, dev, shrink_mib):
        """Shrink a btrfs filesystem by shrink_mib MiB."""
        code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", dev])
        if code != 0 or not mnt_out.strip():
            tmp_mnt = "/mnt/linux_installer_shrink_target"
            priv_makedirs(tmp_mnt)
            code, _, err = run(["mount", dev, tmp_mnt])
            if code != 0:
                self.log(f"Cannot mount {dev}: {err}", error=True)
                return False
            mountpoint = tmp_mnt
            was_mounted = False
        else:
            mountpoint = mnt_out.strip()
            was_mounted = True

        try:
            self.set_status(f"Querying btrfs usage on {dev}…")
            code, out, err = run(["btrfs", "filesystem", "usage", "-b", mountpoint])
            if code != 0:
                self.log(f"btrfs usage failed: {err}", error=True)
                return False

            dev_size = 0
            for line in out.splitlines():
                stripped = line.strip()
                if stripped.startswith("Device size:"):
                    dev_size = int(stripped.split(":")[1].strip().split()[0])

            new_fs_mib = bytes_to_mib(dev_size) - shrink_mib
            new_fs_bytes = mib_to_bytes(new_fs_mib)

            self.log(f"Shrinking btrfs from {bytes_to_display_gb(dev_size)} GB "
                     f"to {mib_to_display_gb(new_fs_mib)} GB ({new_fs_mib} MiB)")
            self.set_status(f"Shrinking btrfs on {dev}…")
            code, _, err = self._resize_btrfs(mountpoint, new_fs_bytes)
            if code != 0:
                self.log(f"btrfs resize failed: {err}", error=True)
                return False
            self.log("btrfs filesystem shrunk successfully.")

            # Verify
            code2, out2, _ = run(["btrfs", "filesystem", "usage", "-b", mountpoint])
            if code2 == 0:
                actual_size = 0
                for line in out2.splitlines():
                    stripped = line.strip()
                    if stripped.startswith("Device size:"):
                        actual_size = int(stripped.split(":")[1].strip().split()[0])
                if actual_size > 0:
                    tolerance = 100 * MiB
                    if actual_size > new_fs_bytes + tolerance:
                        self.log(
                            f"Post-shrink check failed: btrfs still reports "
                            f"{bytes_to_display_gb(actual_size)} GB.", error=True)
                        return False
                    self.log(f"Post-shrink verified: btrfs is now "
                             f"{bytes_to_display_gb(actual_size)} GB.")
            return True
        finally:
            if not was_mounted:
                run(["umount", mountpoint])

    def _shrink_ext(self, dev, shrink_mib):
        """Shrink an ext2/3/4 filesystem. Must be unmounted."""
        code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", dev])
        if code == 0 and mnt_out.strip():
            self.log(f"{dev} is mounted at {mnt_out.strip()} — unmounting…")
            code, _, err = run(["umount", dev])
            if code != 0:
                self.log(f"Cannot unmount {dev}: {err}", error=True)
                return False

        self.set_status(f"Checking filesystem on {dev}…")
        self.log(f"Running e2fsck on {dev}…")
        code, out, err = run(["e2fsck", "-f", "-y", dev])
        if code not in (0, 1):  # 1 = errors fixed
            self.log(f"e2fsck failed ({code}): {err}", error=True)
            return False

        code, out, _ = run(["dumpe2fs", "-h", dev])
        block_size = block_count = 0
        for line in out.splitlines():
            if line.startswith("Block size:"):
                block_size = int(line.split(":")[1].strip())
            elif line.startswith("Block count:"):
                block_count = int(line.split(":")[1].strip())

        if block_size == 0 or block_count == 0:
            self.log("Cannot determine ext filesystem size.", error=True)
            return False

        current_size = block_size * block_count
        shrink_bytes = mib_to_bytes(shrink_mib)
        new_size = current_size - shrink_bytes
        new_blocks = new_size // block_size

        self.log(f"ext filesystem: {bytes_to_display_gb(current_size)} GB → "
                 f"{bytes_to_display_gb(new_size)} GB ({new_blocks} blocks)")

        self.set_status(f"Shrinking ext filesystem on {dev}…")
        code, _, err = run(["resize2fs", dev, f"{new_blocks}"])
        if code != 0:
            self.log(f"resize2fs failed: {err}", error=True)
            self.log(f"You may need to grow back: resize2fs {dev}", error=True)
            return False
        self.log("ext filesystem shrunk successfully.")

        # Verify
        code2, out2, _ = run(["dumpe2fs", "-h", dev])
        if code2 == 0:
            actual_bs = actual_bc = 0
            for line in out2.splitlines():
                if line.startswith("Block size:"):
                    actual_bs = int(line.split(":")[1].strip())
                elif line.startswith("Block count:"):
                    actual_bc = int(line.split(":")[1].strip())
            if actual_bs > 0 and actual_bc > 0:
                actual_size = actual_bs * actual_bc
                tolerance = 100 * MiB
                if actual_size > new_size + tolerance:
                    self.log(f"Post-shrink check failed.", error=True)
                    return False
                self.log(f"Post-shrink verified: ext is now "
                         f"{bytes_to_display_gb(actual_size)} GB.")
        return True

    def _shrink_ntfs(self, dev, shrink_mib):
        """Shrink NTFS using ntfsresize. Must be unmounted."""
        code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", dev])
        if code == 0 and mnt_out.strip():
            self.log(f"{dev} is mounted — unmounting…")
            code, _, err = run(["umount", dev])
            if code != 0:
                self.log(f"Cannot unmount {dev}: {err}", error=True)
                return False

        if not shutil.which("ntfsresize"):
            self.log("ntfsresize not found. Install ntfs-3g.", error=True)
            return False

        self.set_status(f"Querying NTFS info on {dev}…")
        code, out, err = run(["ntfsresize", "--info", "--force", dev])
        if code != 0:
            self.log(f"ntfsresize --info failed: {err}", error=True)
            return False

        current_size = 0
        for line in out.splitlines():
            if "Current volume size" in line and "bytes" in line:
                current_size = _parse_bytes_value(line)
                break
        if current_size == 0:
            self.log("Cannot determine NTFS volume size.", error=True)
            return False

        shrink_bytes = mib_to_bytes(shrink_mib)
        new_size = current_size - shrink_bytes
        if new_size < GiB:
            self.log(f"New NTFS size too small: {bytes_to_display_gb(new_size)} GB", error=True)
            return False

        self.log(f"NTFS: {bytes_to_display_gb(current_size)} GB → "
                 f"{bytes_to_display_gb(new_size)} GB")

        # Dry run
        self.set_status(f"Testing NTFS resize on {dev}…")
        code, out, err = run(["ntfsresize", "--no-action", "--size",
                               str(new_size), "--force", dev])
        if code != 0:
            self.log(f"ntfsresize dry run failed: {err}", error=True)
            return False
        self.log("Dry run OK, proceeding with actual resize…")

        self.set_status(f"Shrinking NTFS on {dev}…")
        code, out, err = run(["ntfsresize", "--size", str(new_size), "--force", dev])
        if code != 0:
            self.log(f"ntfsresize failed: {err}", error=True)
            self.log("You may need to run chkdsk from Windows.", error=True)
            return False
        self.log("NTFS filesystem shrunk successfully.")

        # Verify
        code2, out2, _ = run(["ntfsresize", "--info", "--force", dev])
        if code2 == 0:
            actual_size = 0
            for line in out2.splitlines():
                if "Current volume size" in line and "bytes" in line:
                    actual_size = _parse_bytes_value(line)
                    break
            if actual_size > 0:
                tolerance = 100 * MiB
                if actual_size > new_size + tolerance:
                    self.log(f"Post-shrink check failed.", error=True)
                    return False
                self.log(f"Post-shrink verified: NTFS is now "
                         f"{bytes_to_display_gb(actual_size)} GB.")
        return True

    # ── other-disk-shrink strategy ────────────────────────────────────────────
    def _strategy_other_disk_shrink(self, disk_path, shrink_dev, shrink_mib,
                                     linux_mib, iso_path, distro, distro_key,
                                     custom_mode):
        self.log("")
        self.log("━━ Strategy: shrink partition on another disk ━━")
        self.log(f"Target disk: {disk_path}")
        self.log(f"Shrinking: {shrink_dev} by {mib_to_display_gb(shrink_mib)} GB "
                 f"({shrink_mib} MiB)")

        boot_mib = gb_to_mib(self._boot_gb())
        refind_mib = REFIND_MIB if self._use_refind() else 0
        total_needed_mib = linux_mib + boot_mib + refind_mib

        fstype = get_partition_fstype(shrink_dev)
        if fstype not in ("btrfs", "ext4", "ext3", "ext2", "ntfs"):
            self.log(f"Cannot shrink {shrink_dev}: filesystem is {fstype}.", error=True)
            return False

        shrink_fn = {"btrfs": self._shrink_btrfs, "ntfs": self._shrink_ntfs}.get(
            fstype, self._shrink_ext)
        if not shrink_fn(shrink_dev, shrink_mib):
            return False

        _, part_num = self._resolve_disk_and_part(shrink_dev)
        if not part_num:
            self.log(f"Cannot resolve partition number for {shrink_dev}", error=True)
            return False

        parts, disk_label, _ = get_disk_partitions(disk_path)
        is_gpt = "gpt" in disk_label.lower()

        part_start_mib = part_end_mib = None
        next_part_start_mib = None
        for p in parts:
            if p["is_free"]:
                continue
            if p["num"] == part_num:
                part_start_mib = p["start_mib"]
                part_end_mib = p["end_mib"]
            elif p["num"] > part_num and next_part_start_mib is None:
                next_part_start_mib = p["start_mib"]

        if part_start_mib is None or part_end_mib is None:
            self.log("Cannot determine partition boundaries.", error=True)
            return False

        new_part_size_mib = part_end_mib - part_start_mib - total_needed_mib
        actual_new_end = self._resize_partition_entry(
            disk_path, part_num, part_start_mib, new_part_size_mib)
        if actual_new_end is None:
            return False

        boot_start = actual_new_end + 1
        boot_end = boot_start + boot_mib
        linux_end_str = f"{next_part_start_mib - 1}MiB" if next_part_start_mib else "100%"

        result = self._create_partitions(
            disk_path, boot_start, boot_end, 0, linux_end_str, is_gpt)
        if result is None:
            return False
        boot_dev, linux_dev, refind_dev = result

        if not self._format_and_populate_boot(boot_dev, iso_path, distro, distro_key):
            return False

        self._finalize_strategy(boot_dev, linux_dev, refind_dev, self._distro_label)
        return True

    # ── wipe-disk strategy ────────────────────────────────────────────────────
    def _strategy_wipe_disk(self, disk_path, linux_mib, iso_path, distro,
                            distro_key, custom_mode):
        self.log("")
        self.log("━━ Strategy: wipe & reformat entire disk ━━")
        self.log(f"Target disk: {disk_path}")

        boot_mib = gb_to_mib(self._boot_gb())
        esp_mib = 512
        use_refind = self._use_refind()
        refind_mib = REFIND_MIB if use_refind else 0

        # Safety check
        root_info = get_root_fs_info()
        if root_info:
            root_disk, _ = self._resolve_disk_and_part(root_info["device"])
            if root_disk and root_disk == disk_path:
                self.log("REFUSING to wipe the disk containing the running OS!", error=True)
                return False

        # Unmount everything on the target disk
        self.log("Unmounting any mounted partitions on target disk…")
        self.set_status("Unmounting target disk…")
        parts, _, _ = get_disk_partitions(disk_path)
        for p in parts:
            if p["is_free"] or p["num"] == 0:
                continue
            dev_p = _part_dev_path(disk_path, p["num"])

            code, swap_out, _ = run(["swapon", "--show=NAME", "--noheadings"])
            if code == 0 and dev_p in swap_out:
                self.log(f"  Deactivating swap on {dev_p}")
                run(["swapoff", dev_p])

            code, mnt_out, _ = run(["findmnt", "-n", "-o", "TARGET", dev_p])
            if code == 0 and mnt_out.strip():
                self.log(f"  Unmounting {dev_p} from {mnt_out.strip()}")
                code, _, err = run(["umount", "-f", dev_p])
                if code != 0:
                    self.log(f"  Force unmount failed, trying lazy…")
                    code, _, err = run(["umount", "-l", dev_p])
                    if code != 0:
                        self.log(f"  Failed to unmount {dev_p}: {err}", error=True)
                        return False

        # Remove device-mapper references
        for p in parts:
            if p["is_free"] or p["num"] == 0:
                continue
            dev_p = _part_dev_path(disk_path, p["num"])
            dev_name = os.path.basename(dev_p)
            holders_dir = f"/sys/class/block/{dev_name}/holders"
            if os.path.isdir(holders_dir):
                for holder in os.listdir(holders_dir):
                    self.log(f"  Removing device-mapper mapping: {holder}")
                    run(["dmsetup", "remove", "--force", holder])

        run(["partprobe", disk_path])
        time.sleep(1)

        # Inhibit automounting
        udev_rule_path = "/run/udev/rules.d/99-ulli-inhibit.rules"
        disk_basename = os.path.basename(disk_path)
        udev_rule_installed = False
        udisks_was_running = False

        try:
            priv_makedirs("/run/udev/rules.d")
            udev_content = (
                f'SUBSYSTEM=="block", KERNEL=="{disk_basename}*", '
                f'ENV{{UDISKS_IGNORE}}="1", ENV{{UDISKS_AUTO}}="0"\n')
            priv_write_file(udev_rule_path, udev_content)
            run(["udevadm", "control", "--reload-rules"])
            udev_rule_installed = True
            self.log("Automount inhibit rule installed.")
        except Exception as e:
            self.log(f"Note: could not set udev inhibit rule: {e}")

        if shutil.which("systemctl"):
            code, _, _ = run(["systemctl", "is-active", "--quiet", "udisks2"])
            if code == 0:
                self.log("Stopping udisks2…")
                run(["systemctl", "stop", "udisks2"])
                udisks_was_running = True

        try:
            # Wipe signatures
            if shutil.which("wipefs"):
                self.log(f"Wiping filesystem signatures on {disk_path}…")
                run(["wipefs", "--all", "--force", disk_path])
                for p in parts:
                    if p["is_free"] or p["num"] == 0:
                        continue
                    dev_p = _part_dev_path(disk_path, p["num"])
                    if os.path.exists(dev_p):
                        run(["wipefs", "--all", "--force", dev_p])
            time.sleep(1)

            # Create GPT
            self.log(f"Creating new GPT partition table on {disk_path}…")
            self.set_status("Creating new partition table…")
            code, _, err = run(["parted", "-s", disk_path, "mklabel", "gpt"])
            if code != 0:
                self.log(f"parted mklabel failed: {err}", error=True)
                if shutil.which("sgdisk"):
                    self.log("Trying sgdisk fallback…")
                    run(["sgdisk", "--zap-all", disk_path])
                    code3, _, err3 = run(["sgdisk", "-o", disk_path])
                    if code3 != 0:
                        self.log(f"sgdisk failed: {err3}", error=True)
                        return False
                else:
                    return False

            run(["partprobe", disk_path])
            time.sleep(1)

            # Partition layout
            esp_start = 1
            esp_end = esp_start + esp_mib
            boot_start = esp_end
            boot_end = boot_start + boot_mib
            # rEFInd goes at the END of the disk so free space is contiguous
            if use_refind:
                _, _, disk_size_mib = get_disk_partitions(disk_path)
                refind_end = disk_size_mib - 1  # leave 1 MiB for GPT backup
                refind_start = refind_end - REFIND_MIB
            else:
                refind_start = refind_end = 0

            self.log(f"Creating ESP: {esp_start}–{esp_end} MiB")
            self.log(f"Creating {self._distro_label}: rest of the disk" if self._direct else
                     f"Creating boot: {boot_start}–{boot_end} MiB")
            if use_refind:
                self.log(f"Creating rEFInd: {refind_start}–{refind_end} MiB")
            self.set_status("Creating partitions…")

            # Create ESP
            code, _, err = run(["parted", "-s", "--", disk_path,
                                "mkpart", "EFI", "fat32",
                                f"{esp_start}MiB", f"{esp_end}MiB",
                                "set", "1", "esp", "on"])
            if code != 0:
                self.log(f"Failed to create ESP: {err}", error=True)
                return False

            # Create boot partition
            boot_fs_hint = "ext2" if self._use_ext4_boot() else "fat32"
            code, _, err = run(["parted", "-s", "--", disk_path,
                                "mkpart", "Linux" if self._direct else "LINUX_LIVE",
                                "ext4" if self._direct else boot_fs_hint,
                                f"{boot_start}MiB",
                                "100%" if self._direct else f"{boot_end}MiB"])
            if code != 0:
                self.log(f"Failed to create boot partition: {err}", error=True)
                return False

            # Create rEFInd partition at end of disk if enabled
            if use_refind:
                code, _, err = run(["parted", "-s", "--", disk_path,
                                    "mkpart", "REFIND", "fat32",
                                    f"{refind_start}MiB", f"{refind_end}MiB"])
                if code != 0:
                    self.log(f"Failed to create rEFInd partition: {err}", error=True)
                    return False

            time.sleep(1)
            run(["partprobe", disk_path])
            if shutil.which("udevadm"):
                run(["udevadm", "settle", "--timeout=10"])
            time.sleep(1)

            esp_dev = _part_dev_path(disk_path, 1)
            boot_dev = _part_dev_path(disk_path, 2)
            refind_dev = _part_dev_path(disk_path, 3) if use_refind else None

            devs_to_prep = [esp_dev, boot_dev]
            if refind_dev:
                devs_to_prep.append(refind_dev)

            for dev in devs_to_prep:
                if not os.path.exists(dev):
                    time.sleep(3)
                    run(["partprobe", disk_path])
                    if shutil.which("udevadm"):
                        run(["udevadm", "settle", "--timeout=10"])
                    time.sleep(2)
                    if not os.path.exists(dev):
                        self.log(f"Partition device {dev} not found.", error=True)
                        return False

            # Force-release and wipe
            for dev in devs_to_prep:
                run(["umount", "-f", dev])
                if shutil.which("fuser"):
                    run(["fuser", "-k", dev])
                dev_name = os.path.basename(dev)
                holders_dir = f"/sys/class/block/{dev_name}/holders"
                if os.path.isdir(holders_dir):
                    for holder in os.listdir(holders_dir):
                        run(["dmsetup", "remove", "--force", holder])

            time.sleep(1)
            for dev in devs_to_prep:
                run(["dd", "if=/dev/zero", f"of={dev}",
                     "bs=1M", "count=2", "conv=notrunc", "status=none"])
            run(["partprobe", disk_path])
            if shutil.which("udevadm"):
                run(["udevadm", "settle", "--timeout=5"])
            time.sleep(1)

            # Format ESP
            self.log(f"Formatting ESP ({esp_dev}) as FAT32…")
            fmt_ok = False
            for attempt in range(4):
                code, _, err = run(["mkfs.fat", "-F32", "-n", "EFI", esp_dev])
                if code == 0:
                    fmt_ok = True; break
                self.log(f"  Format attempt {attempt+1}/4 failed: {err}")
                run(["umount", "-f", esp_dev])
                if shutil.which("fuser"):
                    run(["fuser", "-k", esp_dev])
                run(["dd", "if=/dev/zero", f"of={esp_dev}",
                     "bs=1M", "count=1", "conv=notrunc", "status=none"])
                time.sleep(2)
            if not fmt_ok:
                self.log(f"ESP format failed: {err}", error=True)
                return False

            if self._direct:
                self._install_direct(esp_dev, boot_dev, iso_path)
                return True

            # Format LINUX_LIVE
            self.log(f"Formatting boot partition ({boot_dev})…")
            fmt_ok = False
            for attempt in range(4):
                if self._use_ext4_boot():
                    code, _, err = run(["mkfs.ext4", "-F", "-L", "LINUX_LIVE", boot_dev])
                else:
                    code, _, err = run(["mkfs.fat", "-F32", "-n", "LINUX_LIVE", boot_dev])
                if code == 0:
                    fmt_ok = True; break
                self.log(f"  Format attempt {attempt+1}/4 failed: {err}")
                run(["umount", "-f", boot_dev])
                if shutil.which("fuser"):
                    run(["fuser", "-k", boot_dev])
                run(["dd", "if=/dev/zero", f"of={boot_dev}",
                     "bs=1M", "count=1", "conv=notrunc", "status=none"])
                time.sleep(2)
            if not fmt_ok:
                self.log(f"Boot format failed: {err}", error=True)
                return False

        finally:
            if udev_rule_installed:
                try:
                    priv_unlink(udev_rule_path)
                    run(["udevadm", "control", "--reload-rules"])
                    self.log("Automount inhibit rule removed.")
                except Exception:
                    pass
            if udisks_was_running:
                self.log("Restarting udisks2…")
                run(["systemctl", "start", "udisks2"])

        # Mount and copy ISO
        mnt = "/mnt/linux_installer_boot"
        priv_makedirs(mnt)
        run(["mount", boot_dev, mnt])
        try:
            ok = self._copy_iso_to_mount(iso_path, mnt, distro, distro_key)
        finally:
            run(["umount", mnt])

        if not ok:
            return False

        # Log final layout
        self.log("")
        boot_fs = "ext4" if self._use_ext4_boot() else "FAT32"
        self.log(f"Disk {disk_path} wiped and reformatted:")
        self.log(f"  Partition 1: {esp_dev}  – ESP (512 MB, FAT32)")
        self.log(f"  Partition 2: {boot_dev} – LINUX_LIVE "
                 f"({mib_to_display_gb(boot_mib)} GB, {boot_fs})")
        if refind_dev:
            self.log(f"  Partition 3: {refind_dev} – rEFInd ({REFIND_MIB} MB, FAT32)")
        disk_total_mib = get_disk_partitions(disk_path)[2]
        remaining_mib = disk_total_mib - esp_mib - boot_mib - refind_mib
        if remaining_mib > 0:
            self.log(f"  Remaining:   ~{mib_to_display_gb(remaining_mib)} GB unallocated")

        self._boot_part_dev = boot_dev
        if use_refind and refind_dev:
            self._install_refind(refind_dev, boot_dev, self._distro_label)
        else:
            self._set_uefi_boot_entry_direct(boot_dev, self._distro_label)
        self._write_boot_instructions(
            boot_dev=boot_dev,
            linux_dev=f"{disk_path} (remaining unallocated space)",
            distro_label=self._distro_label)
        return True

    # ── ISO copy / GRUB integration ───────────────────────────────────────────
    def _copy_iso_to_mount(self, iso_path, mnt, distro, distro_key):
        """Mount ISO read-only and rsync its contents to mnt."""
        iso_mnt = "/mnt/linux_installer_iso_copy"
        priv_makedirs(iso_mnt)

        hybrid = distro.get("hybrid", False) and shutil.which("7z") is not None

        if not hybrid:
            code, _, err = run(["mount", "-o", "loop,ro", iso_path, iso_mnt])
            if code != 0:
                self.log(f"Cannot mount ISO: {err}", error=True)
                return False

        try:
            if hybrid:
                self.log("Hybrid ISO detected – extracting with 7z…")
                code, _, err = run(["7z", "x", f"-o{mnt}", iso_path, "-y"],
                                   capture_output=False)
                if code not in (0, 1):
                    self.log(f"7z extraction failed ({code}): {err}", error=True)
                    return False
            else:
                self.log("Copying ISO contents to boot partition (10–20 min)…")
                self.set_status("Copying files…")

                exclude_args = []
                try:
                    for entry in os.listdir(iso_mnt):
                        full = os.path.join(iso_mnt, entry)
                        if os.path.islink(full):
                            target = os.path.realpath(full)
                            if os.path.realpath(iso_mnt) == target:
                                exclude_args += ["--exclude", f"/{entry}"]
                                self.log(f"Skipping self-referential symlink: {entry} -> .")
                except OSError:
                    pass

                code, _, err = run(
                    ["rsync", "-a", "--copy-links", "--info=progress2"]
                    + exclude_args +
                    [f"{iso_mnt}/", f"{mnt}/"],
                    capture_output=False)
                if code != 0:
                    self.log(f"rsync failed: {err}", error=True)
                    return False

            self._patch_live_labels(mnt, "LINUX_LIVE")

        finally:
            if not hybrid:
                run(["umount", iso_mnt])

        self.log("ISO contents copied.")
        return True

    def _patch_live_labels(self, mnt, label):
        """Fedora and its relatives look for the volume name of the image, which is not the one of the partition."""
        cfg_files = [
            f"{mnt}/EFI/BOOT/grub.cfg",
            f"{mnt}/boot/grub/grub.cfg",
            f"{mnt}/boot/grub2/grub.cfg",
            f"{mnt}/isolinux/isolinux.cfg",
        ]
        for p in cfg_files:
            if not os.path.exists(p):
                continue
            content = priv_read_file(p)
            patched = re.sub(r"(root=live:(?:CD)?LABEL=)(\S+)", rf"\g<1>{label}", content)
            patched = re.sub(r"(set isolabel=)(\S+)", rf"\g<1>{label}", patched)
            patched = re.sub(r"(archiso(?:search)?label=)(\S+)", rf"\g<1>{label}", patched)
            if patched != content:
                priv_write_file(p, patched)
                self.log(f"Boot menu adapted to the partition name {label}: {Path(p).name}")

    def _update_grub(self):
        self.log("Updating GRUB…")
        self.set_status("Running GRUB update…")

        candidates = []
        if os.path.isdir("/sys/firmware/efi"):
            candidates.append((
                ["grub2-mkconfig", "-o", "/boot/efi/EFI/fedora/grub.cfg"],
                "Fedora/RHEL UEFI grub2-mkconfig"))
            candidates.append((
                ["grub-mkconfig", "-o", "/boot/grub/grub.cfg"],
                "Arch/CachyOS grub-mkconfig"))

        candidates.append((
            ["grub2-mkconfig", "-o", "/boot/grub2/grub.cfg"],
            "grub2-mkconfig (BIOS / generic)"))
        candidates.append((
            ["update-grub"],
            "update-grub (Debian/Ubuntu)"))
        candidates.append((
            ["grub2-mkconfig", "-o", "/boot/grub/grub.cfg"],
            "grub2-mkconfig (openSUSE / generic)"))

        for cmd, desc in candidates:
            if not shutil.which(cmd[0]):
                continue
            self.log(f"Trying: {desc}  ({' '.join(cmd)})")
            code, _, err = run(cmd)
            if code == 0:
                self.log(f"GRUB updated successfully via: {desc}")
                return True
            self.log(f"  → returned {code}: {err.splitlines()[0] if err else '(no output)'}")

        self.log("Could not update GRUB automatically.", error=True)
        self.log("Run one of the following manually after reboot:")
        self.log("  Fedora/RHEL (UEFI):  sudo grub2-mkconfig -o /boot/efi/EFI/fedora/grub.cfg")
        self.log("  Arch/CachyOS:        sudo grub-mkconfig -o /boot/grub/grub.cfg")
        self.log("  Debian/Ubuntu:       sudo update-grub")
        return False

    # ── helpers ───────────────────────────────────────────────────────────────
    def _resolve_disk_and_part(self, device):
        m = re.match(r"^(/dev/(?:nvme\d+n\d+|[a-z]+))p?(\d+)$", device)
        if m:
            return m.group(1), int(m.group(2))
        return None, None

    def _write_boot_instructions(self, boot_dev, linux_dev, distro_label):
        dest = Path.home() / "Desktop" / "Linux_Installer_Instructions.txt"
        use_ext4 = self._use_ext4_boot()
        fs_type = "ext4" if use_ext4 else "FAT32"

        if self._use_refind():
            boot_method = (
                "rEFInd boot manager has been installed and set as the default UEFI boot entry.\n"
                "\n"
                "To boot the live environment:\n"
                "  1. Restart your computer.\n"
                f'  2. rEFInd should appear automatically and show "{distro_label}".\n'
                "  3. If rEFInd doesn't appear, enter UEFI/BIOS (F2/F10/F12/DEL)\n"
                '     and select "rEFInd – ULLI" from the boot menu.\n'
                "  4. Disable Secure Boot if needed.\n")
        else:
            boot_method = (
                "To boot the live environment:\n"
                "  1. Restart your computer.\n"
                "  2. Enter UEFI/BIOS (F2 / F10 / F12 / DEL / ESC at POST).\n"
                f"  3. Set Boot Order to prioritise: {boot_dev}\n"
                "  4. Disable Secure Boot if enabled.\n"
                "  5. Save & exit – the system boots into the live environment.\n")

        body = f"""
Linux Installer – Boot Instructions
====================================
Distro:          {distro_label}
Boot partition:  {boot_dev}  ({fs_type} – contains live ISO files)
Linux partition: {linux_dev}  (for the installer)

{boot_method}
During installation the installer will auto-detect {linux_dev}
as free space and offer "Install alongside existing Linux".
"""
        try:
            dest.write_text(body)
            self.log(f"Instructions written to {dest}")
        except Exception:
            pass

    def _do_restart(self):
        self.log("Restarting in 15 seconds… (close this window to cancel)")
        self.set_status("Restarting in 15 seconds…")
        for i in range(15, 0, -1):
            if self.cancel_restart:
                self.log("Restart cancelled.")
                return
            self.set_status(f"Restarting in {i} seconds…")
            time.sleep(1)
        run(["reboot"])


# ─── entry point ──────────────────────────────────────────────────────────────

def check_deps():
    missing = []
    for tool in ["parted", "rsync", "mkfs.ext4", "mkfs.fat",
                 "btrfs", "blkid", "unshare", "wipefs",
                 "resize2fs", "e2fsck", "lsblk",
                 "ntfsresize", "unzip"]:
        if shutil.which(tool) is None:
            missing.append(tool)
    grub_tools = ["update-grub", "grub2-mkconfig", "grub-mkconfig"]
    if not any(shutil.which(t) for t in grub_tools):
        missing.append("grub tool (one of: update-grub / grub2-mkconfig / grub-mkconfig)")
    return missing


if __name__ == "__main__":
    if "--check-deps" in sys.argv:
        m = check_deps()
        if m:
            print("Missing tools:", ", ".join(m))
            print("Install with:")
            print("  Debian/Ubuntu:  sudo apt install " +
                  "parted rsync dosfstools e2fsprogs btrfs-progs grub-common " +
                  "fdisk util-linux ntfs-3g unzip")
            print("  Fedora/RHEL:    sudo dnf install " +
                  "parted rsync dosfstools e2fsprogs btrfs-progs grub2-tools " +
                  "util-linux ntfsprogs efibootmgr unzip")
            print("  Arch/CachyOS:   sudo pacman -S " +
                  "parted rsync dosfstools e2fsprogs btrfs-progs grub " +
                  "util-linux ntfs-3g efibootmgr unzip")
        else:
            print("All dependencies satisfied.")
        sys.exit(0)

    app = InstallerApp()
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    sys.exit(app.run(sys.argv))
