#!/usr/bin/python3 -u
"""Install Linux Mint 27 without asking anything, from a file written by ULLI.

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
"""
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
    """Read and check the answers. They end up in shell commands: allow nothing unexpected."""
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
    """Return the disk to erase. Raise an error unless it is certainly the right one and nothing uses it."""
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
    """Delete the answers from the disk, so that starting the installer again cannot erase anything."""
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
    """Create an EFI and a root partition on the empty disk. Return both and the identifiers of the old partitions."""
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
    """Copy Mint's installer to memory, with btrfs as the default, a swap file on btrfs and faster unpacking."""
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
        """Mint's start-up screen covers the progress bar with its logo and hides messages. Change that in memory."""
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

CLEANUP = r"""[Unit]
Description=Remove the installation files from the EFI partition
RequiresMountsFor=/boot/efi

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'cd /boot/efi && rm -rf casper pool dists isolinux boot .disk efi.img md5sum.txt md5sum.README ulli autorun.inf'
ExecStartPost=/bin/rm -f /etc/systemd/system/ulli-cleanup.service /etc/systemd/system/multi-user.target.wants/ulli-cleanup.service

[Install]
WantedBy=multi-user.target
"""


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
            """The engine ignores most failures: check the result before calling it a success."""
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
    """Make Linux Mint the first firmware boot entry. Drop entries to the same partition and to erased ones."""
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
    """Remove the loader and the firmware entry that ULLI on Windows added to start the installation."""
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
