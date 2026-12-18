# Linux Installer for Windows 11 UEFI Systems - Enhanced Edition with Auto-Restart
# PowerShell GUI Version - Fixed unit conversions for proper partition placement
# Run as Administrator: powershell -ExecutionPolicy Bypass -File linux_installer.ps1
# Distributions: Linux Mint 22.3 "Zena" (Cinnamon Edition), CachyOS Desktop, Ubuntu 24.04.4 LTS, Kubuntu 24.04.4 LTS, Debian Live 13.3.0 KDE, Fedora 43 KDE
# Optional rEFInd boot manager on a dedicated FAT32 partition with ext4 driver
# Optional ext4 boot partition (12 GB) via WSL instead of FAT32 (7 GB) - requires WSL + rEFInd

#Requires -Version 5.1

# ─── Auto-elevate to Administrator ────────────────────────────────────────────
if (-not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    try {
        Start-Process powershell.exe -ArgumentList @(
            "-ExecutionPolicy", "Bypass",
            "-File", "`"$PSCommandPath`""
        ) -Verb RunAs
    } catch {
        Write-Host "ERROR: Administrator privileges are required to run ULLI." -ForegroundColor Red
        Write-Host "Please right-click the script and select 'Run as Administrator'."
        Read-Host "Press Enter to exit"
    }
    exit
}

# Add required assemblies
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# Global variables
$script:MinPartitionSizeGB = 7
$script:MinLinuxSizeGB = 20
$script:RefindUrl = "https://sourceforge.net/projects/refind/files/0.14.2/refind-bin-0.14.2.zip/download"
$script:RefindFilename = "refind-bin-0.14.2.zip"
$script:RefindSizeMB = 100  # 100 MB FAT32 partition for rEFInd
$script:MinPartitionSizeGBExt4 = 12  # 12 GB ext4 boot partition (requires WSL + rEFInd)

# ─── Distro Data Table ────────────────────────────────────────────────────────
$script:Distros = [ordered]@{
    mint = @{
        Name          = "Linux Mint 22.3"
        RadioLabel    = 'Linux Mint 22.3 "Zena" - Cinnamon Edition (approx. 2.9 GB)'
        ExpectedSize  = "approximately 2.9 GB"
        Mirrors       = @(
            "https://mirrors.kernel.org/linuxmint/stable/22.3/linuxmint-22.3-cinnamon-64bit.iso",
            "https://mirror.csclub.uwaterloo.ca/linuxmint/stable/22.3/linuxmint-22.3-cinnamon-64bit.iso",
            "https://mirrors.seas.harvard.edu/linuxmint/stable/22.3/linuxmint-22.3-cinnamon-64bit.iso",
            "https://mirror.arizona.edu/linuxmint/stable/22.3/linuxmint-22.3-cinnamon-64bit.iso"
        )
        Checksum      = "a081ab202cfda17f6924128dbd2de8b63518ac0531bcfe3f1a1b88097c459bd4"
        IsoFilename   = "linuxmint-22.3-cinnamon-64bit.iso"
        DownloadPage  = "https://linuxmint.com/edition.php?id=326"
        DownloadMsg   = "Please download Linux Mint 22.3 Cinnamon (64-bit) and save it as:"
        Keyword       = "Mint"
        ValidationFile = "casper\vmlinuz"
        IsHybrid      = $false
    }
    cachyos = @{
        Name          = "CachyOS Desktop"
        RadioLabel    = "CachyOS Desktop (approx. 2.6 GB)"
        ExpectedSize  = "approximately 2.6 GB"
        Mirrors       = @(
            "https://cdn77.cachyos.org/ISO/desktop/260308/cachyos-desktop-linux-260308.iso"
        )
        Checksum      = "69f1ffbded158d4d95e6567e994b1813d0d040d323742aef9f489a0b71ad1d29"
        IsoFilename   = "cachyos-desktop-linux-260308.iso"
        DownloadPage  = "https://cachyos.org/download/"
        DownloadMsg   = "Please download CachyOS Desktop and save it as:"
        Keyword       = "CachyOS"
        ValidationFile = "arch\boot\x86_64\vmlinuz-linux-cachyos"
        IsHybrid      = $true
    }
    ubuntu = @{
        Name          = "Ubuntu 24.04.4 LTS"
        RadioLabel    = "Ubuntu 24.04.4 LTS - GNOME Edition (approx. 5.9 GB)"
        ExpectedSize  = "approximately 5.9 GB"
        Mirrors       = @(
            "https://releases.ubuntu.com/24.04.4/ubuntu-24.04.4-desktop-amd64.iso",
            "https://mirror.cs.uchicago.edu/ubuntu-releases/24.04.4/ubuntu-24.04.4-desktop-amd64.iso",
            "https://mirrors.mit.edu/ubuntu-releases/24.04.4/ubuntu-24.04.4-desktop-amd64.iso",
            "https://ubuntu.osuosl.org/ubuntu-releases/24.04.4/ubuntu-24.04.4-desktop-amd64.iso"
        )
        Checksum      = "3a4c9877b483ab46d7c3fbe165a0db275e1ae3cfe56a5657e5a47c2f99a99d1e"
        IsoFilename   = "ubuntu-24.04.4-desktop-amd64.iso"
        DownloadPage  = "https://ubuntu.com/download/desktop"
        DownloadMsg   = "Please download Ubuntu 24.04.4 LTS (64-bit) and save it as:"
        Keyword       = "Ubuntu"
        ValidationFile = "casper\vmlinuz"
        IsHybrid      = $false
    }
    kubuntu = @{
        Name          = "Kubuntu 24.04.4 LTS"
        RadioLabel    = "Kubuntu 24.04.4 LTS - KDE Plasma 5 Edition (approx. 4.2 GB)"
        ExpectedSize  = "approximately 4.2 GB"
        Mirrors       = @(
            "https://cdimage.ubuntu.com/kubuntu/releases/24.04.4/release/kubuntu-24.04.4-desktop-amd64.iso",
            "https://mirror.netzwerge.de/ubuntu-dvd/kubuntu/releases/24.04/release/kubuntu-24.04.4-desktop-amd64.iso",
            "https://ftpmirror.your.org/pub/ubuntu/cdimage/kubuntu/releases/24.04/release/kubuntu-24.04.4-desktop-amd64.iso",
            "https://www.mirrorservice.org/sites/cdimage.ubuntu.com/cdimage/kubuntu/releases/24.04/release/kubuntu-24.04.4-desktop-amd64.iso"
        )
        Checksum      = "02cda2568cb96c090b0438a31a7d2e7b07357fde16217c215e7c3f45263bcc49"
        IsoFilename   = "kubuntu-24.04.4-desktop-amd64.iso"
        DownloadPage  = "https://kubuntu.org/getkubuntu/"
        DownloadMsg   = "Please download Kubuntu 24.04.4 LTS (64-bit) and save it as:"
        Keyword       = "Kubuntu"
        ValidationFile = "casper\vmlinuz"
        IsHybrid      = $false
    }
    debian = @{
        Name          = "Debian Live 13.3.0 KDE"
        RadioLabel    = "Debian Live 13.3.0 - KDE Edition (approx. 3.2 GB)"
        ExpectedSize  = "approximately 3.2 GB"
        Mirrors       = @(
            "https://cdimage.debian.org/debian-cd/current-live/amd64/iso-hybrid/debian-live-13.3.0-amd64-kde.iso",
            "https://mirrors.kernel.org/debian-cd/current-live/amd64/iso-hybrid/debian-live-13.3.0-amd64-kde.iso",
            "https://mirror.csclub.uwaterloo.ca/debian-cd/current-live/amd64/iso-hybrid/debian-live-13.3.0-amd64-kde.iso",
            "https://mirrors.mit.edu/debian-cd/current-live/amd64/iso-hybrid/debian-live-13.3.0-amd64-kde.iso"
        )
        Checksum      = "6a162340bca02edf67e159c847cd605618a77d50bf82088ee514f83369e43b89"
        IsoFilename   = "debian-live-13.3.0-amd64-kde.iso"
        DownloadPage  = "https://www.debian.org/CD/live/"
        DownloadMsg   = "Please download Debian Live 13.3.0 KDE (amd64) and save it as:"
        Keyword       = "Debian"
        ValidationFile = "live\vmlinuz"
        IsHybrid      = $true
    }
    fedora = @{
        Name          = "Fedora 43 KDE"
        RadioLabel    = "Fedora 43 - KDE Plasma Desktop (approx. 3.0 GB)"
        ExpectedSize  = "approximately 3.0 GB"
        Mirrors       = @(
            "https://d2lzkl7pfhq30w.cloudfront.net/pub/fedora/linux/releases/43/KDE/x86_64/iso/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso",
            "https://mirror.web-ster.com/fedora/releases/43/KDE/x86_64/iso/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso",
            "https://forksystems.mm.fcix.net/fedora/linux/releases/43/KDE/x86_64/iso/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso",
            "https://southfront.mm.fcix.net/fedora/linux/releases/43/KDE/x86_64/iso/Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso"
        )
        Checksum      = "181fe3e265fb5850c929f5afb7bdca91bb433b570ef39ece4a7076187435fdab"
        IsoFilename   = "Fedora-KDE-Desktop-Live-43-1.6.x86_64.iso"
        DownloadPage  = "https://fedoraproject.org/kde/download/"
        DownloadMsg   = "Please download Fedora 43 KDE Plasma Desktop (x86_64) and save it as:"
        Keyword       = "Fedora"
        ValidationFile = "LiveOS\squashfs.img"
        IsHybrid      = $true
    }
}

$script:IsoPath = ""
$script:CustomIsoPath = ""
$script:IsRunning = $false
$script:MaxAvailableGB = 10000

# Detect screen resolution and adapt window size
$primaryScreen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$scrW = $primaryScreen.Width
$scrH = $primaryScreen.Height
if ($scrH -le 900) {
    $formW = 720
    $formH = [Math]::Min($scrH - 60, 670)
} else {
    $formW = 720
    $formH = 690
}

# Create main form
$form = New-Object System.Windows.Forms.Form
$form.Text = "USB-less Linux Installer for Windows"
$form.Size = New-Object System.Drawing.Size($formW, $formH)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "Sizable"
$form.MinimumSize = New-Object System.Drawing.Size(720, 480)
$form.AutoScroll = $true
$form.Icon = [System.Drawing.SystemIcons]::Application

# Create fonts
$headerFont = New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
$normalFont = New-Object System.Drawing.Font("Segoe UI", 9)
$boldFont = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)

# Header label
$headerLabel = New-Object System.Windows.Forms.Label
$headerLabel.Text = "USB-less Linux Installer for Windows"
$headerLabel.Font = $headerFont
$headerLabel.ForeColor = [System.Drawing.Color]::FromArgb(135, 185, 74)
$headerLabel.Location = New-Object System.Drawing.Point(10, 10)
$headerLabel.Size = New-Object System.Drawing.Size(680, 30)
$headerLabel.TextAlign = "MiddleCenter"
$form.Controls.Add($headerLabel)

# Sub-header label
$subHeaderLabel = New-Object System.Windows.Forms.Label
$subHeaderLabel.Text = "Mint 22.3, Ubuntu 24.04.4, Kubuntu 24.04.4, Debian 13.3.0, or Fedora 43  |  No USB required"
$subHeaderLabel.Font = $normalFont
$subHeaderLabel.ForeColor = [System.Drawing.Color]::DimGray
$subHeaderLabel.Location = New-Object System.Drawing.Point(10, 42)
$subHeaderLabel.Size = New-Object System.Drawing.Size(680, 18)
$subHeaderLabel.TextAlign = "MiddleCenter"
$form.Controls.Add($subHeaderLabel)

# Status label
$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = "Ready to install"
$statusLabel.Font = $normalFont
$statusLabel.Location = New-Object System.Drawing.Point(10, 62)
$statusLabel.Size = New-Object System.Drawing.Size(680, 20)
$statusLabel.TextAlign = "MiddleCenter"
$form.Controls.Add($statusLabel)

# Progress bar
$progressBar = New-Object System.Windows.Forms.ProgressBar
$progressBar.Location = New-Object System.Drawing.Point(10, 84)
$progressBar.Size = New-Object System.Drawing.Size(680, 14)
$progressBar.Style = "Continuous"
$form.Controls.Add($progressBar)

# ISO source group
$isoGroup = New-Object System.Windows.Forms.GroupBox
$isoGroup.Text = "Distribution"
$isoGroup.Font = $normalFont
$isoGroup.Location = New-Object System.Drawing.Point(10, 104)
$isoGroup.Size = New-Object System.Drawing.Size(680, 100)
$form.Controls.Add($isoGroup)

# ─── Distro dropdown list ─────────────────────────────────────────────────────
$script:DistroKeys = @($script:Distros.Keys)
$distroCombo = New-Object System.Windows.Forms.ComboBox
$distroCombo.Font = $boldFont
$distroCombo.Location = New-Object System.Drawing.Point(10, 22)
$distroCombo.Size = New-Object System.Drawing.Size(650, 24)
$distroCombo.ForeColor = [System.Drawing.Color]::Black
$distroCombo.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
foreach ($distroId in $script:DistroKeys) {
    $distroCombo.Items.Add($script:Distros[$distroId].RadioLabel) | Out-Null
}
$distroCombo.SelectedIndex = 0
$isoGroup.Controls.Add($distroCombo)

# Custom ISO checkbox
$customRadio = New-Object System.Windows.Forms.CheckBox
$customRadio.Text = "Use existing ISO file:"
$customRadio.Font = $normalFont
$customRadio.Location = New-Object System.Drawing.Point(10, 56)
$customRadio.Size = New-Object System.Drawing.Size(160, 20)
$isoGroup.Controls.Add($customRadio)

# Custom ISO path textbox
$customIsoTextbox = New-Object System.Windows.Forms.TextBox
$customIsoTextbox.Font = $normalFont
$customIsoTextbox.Location = New-Object System.Drawing.Point(172, 54)
$customIsoTextbox.Size = New-Object System.Drawing.Size(388, 24)
$customIsoTextbox.ReadOnly = $true
$customIsoTextbox.Enabled = $false
$isoGroup.Controls.Add($customIsoTextbox)

# Browse button
$browseButton = New-Object System.Windows.Forms.Button
$browseButton.Text = "Browse..."
$browseButton.Font = $normalFont
$browseButton.Location = New-Object System.Drawing.Point(568, 53)
$browseButton.Size = New-Object System.Drawing.Size(100, 26)
$browseButton.Enabled = $false
$isoGroup.Controls.Add($browseButton)

# Disk info group
$diskGroup = New-Object System.Windows.Forms.GroupBox
$diskGroup.Text = "Disk Information"
$diskGroup.Font = $normalFont
$diskGroup.Location = New-Object System.Drawing.Point(10, 214)
$diskGroup.Size = New-Object System.Drawing.Size(680, 130)
$form.Controls.Add($diskGroup)

# Disk info text
$diskInfoText = New-Object System.Windows.Forms.Label
$diskInfoText.Font = $normalFont
$diskInfoText.Location = New-Object System.Drawing.Point(10, 20)
$diskInfoText.Size = New-Object System.Drawing.Size(660, 100)
$diskGroup.Controls.Add($diskInfoText)

# Log group
$logGroup = New-Object System.Windows.Forms.GroupBox
$logGroup.Text = "Installation Log"
$logGroup.Font = $normalFont
$logGroup.Location = New-Object System.Drawing.Point(10, 353)
$logGroup.Size = New-Object System.Drawing.Size(680, 90)
$form.Controls.Add($logGroup)

# Log text box
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Multiline = $true
$logBox.ScrollBars = "Vertical"
$logBox.ReadOnly = $true
$logBox.Font = New-Object System.Drawing.Font("Consolas", 9)
$logBox.Location = New-Object System.Drawing.Point(10, 20)
$logBox.Size = New-Object System.Drawing.Size(660, 60)
$logGroup.Controls.Add($logBox)

# Delete ISO checkbox
$deleteIsoCheck = New-Object System.Windows.Forms.CheckBox
$deleteIsoCheck.Text = "Delete ISO file after installation"
$deleteIsoCheck.Font = $normalFont
$deleteIsoCheck.Location = New-Object System.Drawing.Point(10, 453)
$deleteIsoCheck.Size = New-Object System.Drawing.Size(300, 25)
$form.Controls.Add($deleteIsoCheck)

# Auto-restart checkbox
$autoRestartCheck = New-Object System.Windows.Forms.CheckBox
$autoRestartCheck.Text = "Automatically restart and configure UEFI boot"
$autoRestartCheck.Font = $normalFont
$autoRestartCheck.Location = New-Object System.Drawing.Point(10, 478)
$autoRestartCheck.Size = New-Object System.Drawing.Size(300, 25)
$autoRestartCheck.Checked = $true
$form.Controls.Add($autoRestartCheck)

# rEFInd checkbox
$refindCheck = New-Object System.Windows.Forms.CheckBox
$refindCheck.Text = "Install rEFInd boot manager  -  requires disabling Secure Boot"
$refindCheck.Font = $normalFont
$refindCheck.Location = New-Object System.Drawing.Point(10, 503)
$refindCheck.Size = New-Object System.Drawing.Size(680, 25)
$refindCheck.Checked = $false
$form.Controls.Add($refindCheck)

# ext4 boot partition checkbox
$ext4BootCheck = New-Object System.Windows.Forms.CheckBox
$ext4BootCheck.Text = "Use ext4 boot partition (12 GB) instead of FAT32 (7 GB)  -  requires WSL + rEFInd"
$ext4BootCheck.Font = $normalFont
$ext4BootCheck.Location = New-Object System.Drawing.Point(10, 528)
$ext4BootCheck.Size = New-Object System.Drawing.Size(680, 25)
$ext4BootCheck.Checked = $false
$form.Controls.Add($ext4BootCheck)

# Start button
$startButton = New-Object System.Windows.Forms.Button
$startButton.Text = "Start Installation"
$startButton.Font = $boldFont
$startButton.Location = New-Object System.Drawing.Point(390, 560)
$startButton.Size = New-Object System.Drawing.Size(140, 35)
$startButton.BackColor = [System.Drawing.Color]::FromArgb(135, 185, 74)
$startButton.ForeColor = [System.Drawing.Color]::White
$startButton.FlatStyle = "Flat"
$form.Controls.Add($startButton)

# Exit button
$exitButton = New-Object System.Windows.Forms.Button
$exitButton.Text = "Exit"
$exitButton.Font = $normalFont
$exitButton.Location = New-Object System.Drawing.Point(540, 560)
$exitButton.Size = New-Object System.Drawing.Size(140, 35)
$form.Controls.Add($exitButton)

# ============================================================
# HELPER FUNCTIONS
# ============================================================

function Log-Message {
    param(
        [string]$Message,
        [switch]$Error
    )

    $timestamp = Get-Date -Format "HH:mm:ss"
    $fullMessage = "[$timestamp] $Message"

    $logBox.AppendText("$fullMessage`r`n")
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.ScrollToCaret()

    if ($Error) {
        Write-Host $fullMessage -ForegroundColor Red
    } else {
        Write-Host $fullMessage
    }
}

function Set-Status {
    param([string]$Status)
    $statusLabel.Text = $Status
    $form.Refresh()
}

function Test-WslAvailable {
    try {
        $wslOutput = & wsl --list --quiet 2>&1
        if ($LASTEXITCODE -ne 0) { return $false }
        $distros = @($wslOutput | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ })
        return ($distros.Count -gt 0)
    } catch {
        return $false
    }
}

function Install-WslDistro {
    # Install just a WSL distro -- called only after WSL features are confirmed installed (flag file exists)
    Log-Message "Installing WSL Ubuntu distribution..."
    Set-Status "Installing WSL Ubuntu distribution (this may take a few minutes)..."
    $form.Refresh()

    $distroOutput = & wsl --install -d Ubuntu --no-launch 2>&1
    $distroExit = $LASTEXITCODE
    # Convert ErrorRecord objects to strings for reliable pattern matching
    $distroLines = @($distroOutput | ForEach-Object { ("$_" -replace "`0", "").Trim() } | Where-Object { $_ })
    foreach ($line in $distroLines) {
        Log-Message "  WSL: $line"
    }

    # Check for errors indicating Hyper-V/VMP still not functional
    $featureMissing = $distroLines | Where-Object {
        $_ -match "HCS_E_HYPERV_NOT_INSTALLED|Virtual Machine Platform|not supported with your current|EnableVirtualization|0x80370102"
    }
    if ($featureMissing) {
        Log-Message "WSL2 virtualization is not available on this system." -Error
        Log-Message "  Ensure hardware virtualization (VT-x/AMD-V) is enabled in BIOS/UEFI."
        Log-Message "  If running in a VM, enable nested virtualization and fully power off/restart the VM."
        return $false
    }

    Start-Sleep -Seconds 5

    if (Test-WslAvailable) {
        Log-Message "WSL Ubuntu distribution installed successfully."
        return $true
    }

    # Distro may need initialization -- try launching it briefly
    Log-Message "Initializing WSL distribution..."
    & wsl -e true 2>&1 | Out-Null
    Start-Sleep -Seconds 5

    if (Test-WslAvailable) {
        Log-Message "WSL is now available."
        return $true
    }

    Log-Message "Failed to install WSL Ubuntu distribution." -Error
    return $false
}

function Get-WslDefaultDistro {
    try {
        $distros = @(& wsl --list --quiet 2>&1 | ForEach-Object { ($_ -replace "`0", "").Trim() } | Where-Object { $_ })
        if ($distros.Count -gt 0) { return $distros[0] }
    } catch {}
    return $null
}

function Get-BootPartSizeGB {
    if ($ext4BootCheck.Checked) { return $script:MinPartitionSizeGBExt4 }
    return $script:MinPartitionSizeGB
}

function Get-BootPartFsType {
    if ($ext4BootCheck.Checked) { return "ext4" }
    return "FAT32"
}

function Format-PartitionExt4Wsl {
    param(
        [int]$DiskNumber,
        [int]$PartitionNumber,
        [string]$Label = "LINUX_LIVE"
    )

    $physDrive = "\\.\PHYSICALDRIVE$DiskNumber"

    # Remove Windows drive letter if assigned (Windows can't use ext4)
    try {
        $part = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $PartitionNumber -ErrorAction Stop
        if ($part.DriveLetter) {
            Remove-PartitionAccessPath -DiskNumber $DiskNumber -PartitionNumber $PartitionNumber `
                -AccessPath "$($part.DriveLetter):\" -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 1
        }
    } catch {}

    # Attach raw device to WSL2
    Log-Message "Attaching disk to WSL for ext4 formatting..."
    $result = & wsl --mount $physDrive --partition $PartitionNumber --bare 2>&1
    if ($LASTEXITCODE -ne 0) {
        Log-Message "Failed to attach disk to WSL: $result" -Error
        return $false
    }

    Start-Sleep -Seconds 3

    # Find the block device exposed by WSL --mount --bare
    $devPath = (& wsl -u root bash -c "lsblk -rno PATH,TYPE 2>/dev/null | grep 'part' | tail -1 | awk '{print `$1}'" 2>&1).Trim()
    $devPath = $devPath -replace "`0", ""

    if (-not $devPath -or -not $devPath.StartsWith("/dev/")) {
        Log-Message "Could not find block device in WSL (got: '$devPath')" -Error
        & wsl --unmount $physDrive 2>$null
        return $false
    }

    Log-Message "Block device in WSL: $devPath"

    # Format as ext4
    Log-Message "Formatting as ext4 via WSL (label: $Label)..."
    Set-Status "Formatting boot partition ext4 via WSL..."
    $result = & wsl -u root mkfs.ext4 -F -L $Label $devPath 2>&1
    $mkfsExit = $LASTEXITCODE

    # Detach
    & wsl --unmount $physDrive 2>$null
    Start-Sleep -Seconds 1

    if ($mkfsExit -ne 0) {
        Log-Message "mkfs.ext4 failed: $result" -Error
        return $false
    }

    Log-Message "ext4 filesystem created successfully."
    return $true
}

function Mount-Ext4PartitionWsl {
    param(
        [int]$DiskNumber,
        [int]$PartitionNumber
    )

    $physDrive = "\\.\PHYSICALDRIVE$DiskNumber"

    Log-Message "Mounting ext4 partition via WSL..."
    Set-Status "Mounting ext4 partition via WSL..."
    $result = & wsl --mount $physDrive --partition $PartitionNumber --type ext4 2>&1
    if ($LASTEXITCODE -ne 0) {
        Log-Message "Failed to mount ext4 via WSL: $result" -Error
        return $null
    }

    Start-Sleep -Seconds 3

    # Find mount point
    $mountPoint = (& wsl -u root bash -c "findmnt -rno TARGET -t ext4 2>/dev/null | tail -1" 2>&1).Trim()
    $mountPoint = $mountPoint -replace "`0", ""

    if (-not $mountPoint) {
        Log-Message "Could not determine WSL mount point" -Error
        & wsl --unmount $physDrive 2>$null
        return $null
    }

    # Get default WSL distro name
    $wslDistro = Get-WslDefaultDistro
    if (-not $wslDistro) {
        Log-Message "Could not determine default WSL distribution" -Error
        & wsl --unmount $physDrive 2>$null
        return $null
    }

    $wslWinPath = "\\wsl.localhost\$wslDistro$mountPoint"

    Log-Message "WSL mount point: $mountPoint"
    Log-Message "Windows UNC path: $wslWinPath"

    return @{
        WslPath   = $mountPoint
        WinPath   = $wslWinPath
        PhysDrive = $physDrive
    }
}

function Dismount-Ext4PartitionWsl {
    param([string]$PhysDrive)

    if ($PhysDrive) {
        & wsl --unmount $PhysDrive 2>$null
        Log-Message "ext4 partition unmounted from WSL."
    }
}

function Get-SelectedDistro {
    if ($customRadio.Checked) {
        $isoSource = if ($script:CustomIsoPath) { $script:CustomIsoPath } else { $script:IsoPath }
        if (-not $isoSource) {
            return $null
        }
        return @{
            Name        = [System.IO.Path]::GetFileNameWithoutExtension($isoSource)
            IsoFilename = [System.IO.Path]::GetFileName($isoSource)
            Custom      = $true
        }
    }
    else {
        $idx = $distroCombo.SelectedIndex
        if ($idx -ge 0 -and $idx -lt $script:DistroKeys.Count) {
            return $script:Distros[$script:DistroKeys[$idx]]
        }
    }
    return $script:Distros["mint"]
}

function Get-PartitionLabel {
    param($Part)
    if ($Part.DriveLetter -eq 'C') {
        return "C: (Windows/NTFS)    "
    } elseif ($Part.DriveLetter) {
        return "$($Part.DriveLetter): drive               "
    } elseif ($Part.Type -eq "Recovery" -or $Part.GptType -match "de94bba4") {
        return "Recovery             "
    } elseif ($Part.IsSystem) {
        return "EFI System (ESP)     "
    } elseif ($Part.GptType -match "e3c9e316") {
        return "Microsoft Reserved   "
    } else {
        return "Partition            "
    }
}

function Format-AfterLayout {
    param(
        [array]$Partitions,
        [string]$DistroName,
        [int]$BootPartSizeGB,
        [int]$LinuxSizeGB = 0,
        [string]$ShrinkLetter = $null,
        [double]$NewShrinkSizeGB = 0,
        [switch]$ShrinkLinuxOnly,
        [switch]$AppendLinuxAndBoot,
        [double]$RemainingFreeGB = 0,
        [switch]$ShowUnchanged,
        [switch]$NoChanges,
        [switch]$UseRefind
    )
    $lines = @()
    foreach ($part in $Partitions) {
        $sGB = [math]::Round($part.Size / 1GB, 2)

        if ($ShrinkLetter -and $part.DriveLetter -eq $ShrinkLetter) {
            $label = Get-PartitionLabel -Part $part
            $lines += "  $label $NewShrinkSizeGB GB  (shrunk)"
            $lines += "  [Unallocated - Linux]  $LinuxSizeGB GB  <-- for Linux installer"
            if (-not $ShrinkLinuxOnly) {
                $lines += "  LINUX_LIVE ($bootPartFsType)     $BootPartSizeGB GB  <-- $DistroName live boot"
            }
            if ($UseRefind) {
                $lines += "  REFIND (FAT32)         0.1 GB  <-- rEFInd boot manager"
            }
            continue
        }

        $label = Get-PartitionLabel -Part $part
        $suffix = if ($ShowUnchanged -and $part.DriveLetter) { "  (unchanged)" }
                  elseif ($NoChanges -and $part.DriveLetter) { "  (unchanged)" }
                  else { "" }
        $lines += "  $label $sGB GB$suffix"
    }

    if ($AppendLinuxAndBoot) {
        if ($RemainingFreeGB -gt 0) {
            $lines += "  [Unallocated - Linux]  $RemainingFreeGB GB  <-- for Linux installer"
        }
        $lines += "  LINUX_LIVE ($bootPartFsType)     $BootPartSizeGB GB  <-- $DistroName live boot"
        if ($UseRefind) {
            $lines += "  REFIND (FAT32)         0.1 GB  <-- rEFInd boot manager"
        }
    }

    if ($NoChanges) {
        $lines += ""
        $lines += "  (No changes - disk cannot be used as-is)"
    }

    return $lines
}

function Shrink-Partition {
    param(
        [string]$DriveLetter,
        [double]$ShrinkAmountGB
    )
    try {
        $currentSize = (Get-Partition -DriveLetter $DriveLetter).Size
        $newSize = $currentSize - ($ShrinkAmountGB * 1GB)
        Resize-Partition -DriveLetter $DriveLetter -Size $newSize -ErrorAction Stop
        Log-Message "${DriveLetter}: partition shrunk successfully!"
        return $true
    }
    catch {
        Log-Message "Trying diskpart method..."
        $sizeMB = [int]($ShrinkAmountGB * 1024)
        $diskpartScript = @"
select volume $DriveLetter
shrink desired=$sizeMB
exit
"@
        $scriptPath = Join-Path $env:TEMP "shrink_script.txt"
        $diskpartScript | Out-File -FilePath $scriptPath -Encoding ASCII

        $result = diskpart /s $scriptPath
        Remove-Item $scriptPath -Force

        if ($result -match "successfully") {
            Log-Message "${DriveLetter}: partition shrunk successfully!"
            return $true
        } else {
            $hint = if ($DriveLetter -eq 'C') {
                "You may need to: 1) Run disk cleanup 2) Disable hibernation (powercfg -h off) 3) Reboot"
            } else {
                "You may need to: 1) Run disk cleanup 2) Defragment the drive 3) Reboot"
            }
            Log-Message "Failed to shrink ${DriveLetter}: partition!" -Error
            Log-Message $hint -Error
            return $false
        }
    }
}

function Get-FirmwareBootEntries {
    # Parse `bcdedit /enum firmware /v` into objects (ID, Description, Device, Path).
    # Locale-independent: the identifier is taken as the first "<key> {guid}" line of
    # each block (its key is localized, e.g. "Bezeichner" on German Windows), while
    # the description/device/path keys are not localized.
    $entries = @()
    $output = & bcdedit.exe /enum firmware /v 2>&1
    if ($LASTEXITCODE -ne 0) {
        Log-Message "bcdedit /enum firmware failed: $($output -join ' ')" -Error
        return $entries
    }
    $blocks = (($output | ForEach-Object { "$_" }) -join "`n") -split "`n\s*`n"
    foreach ($block in $blocks) {
        $entry = [ordered]@{ ID = $null; Description = $null; Device = $null; Path = $null }
        foreach ($line in ($block -split "`n")) {
            if (-not $entry.ID -and $line -match '^\S+\s+(\{[0-9a-fA-F-]{36}\})\s*$') {
                $entry.ID = $matches[1]
            } elseif ($line -match '^description\s+(.+)$') {
                $entry.Description = $matches[1].Trim()
            } elseif ($line -match '^device\s+(.+)$') {
                $entry.Device = $matches[1].Trim()
            } elseif ($line -match '^path\s+(.+)$') {
                $entry.Path = $matches[1].Trim()
            }
        }
        if ($entry.ID) { $entries += [pscustomobject]$entry }
    }
    return $entries
}

function Remove-StaleBootEntries {
    # Delete firmware boot entries left behind by earlier ULLI runs (same description).
    # Such entries may point at a partition/bootloader that no longer exists, and
    # firmware then silently falls back to Windows. Never touches Windows entries.
    param([string]$Description)
    try {
        $stale = Get-FirmwareBootEntries | Where-Object {
            $_.Description -eq $Description -and $_.Path -and
            $_.Path -notmatch '\\EFI\\Microsoft\\'
        }
        foreach ($entry in $stale) {
            Log-Message "Removing old boot entry '$($entry.Description)' [$($entry.ID)] ($($entry.Device) $($entry.Path))"
            $out = & bcdedit.exe /delete $entry.ID 2>&1
            if ($LASTEXITCODE -ne 0) {
                Log-Message "  Could not remove $($entry.ID): $($out -join ' ')" -Error
            }
        }
    } catch {
        Log-Message "Could not check for old boot entries: $_" -Error
    }
}

function New-UefiBootEntry {
    param(
        [string]$DistroName,
        [string]$DevicePartition,
        [string]$EfiPath
    )
    $bootCreated = $false
    try {
        $copyOutput = & bcdedit.exe /copy "{bootmgr}" /d "`"$DistroName`"" 2>&1
        $copyOutputStr = $copyOutput -join " "

        if ($copyOutputStr -match '\{[0-9a-fA-F-]+\}') {
            $newGuid = $matches[0]
            Log-Message "Created new entry: $newGuid"

            $inheritedProps = @("default", "displayorder", "toolsdisplayorder", "timeout", "resumeobject", "inherit", "locale")
            foreach ($prop in $inheritedProps) {
                Start-Process "bcdedit.exe" -ArgumentList "/deletevalue", $newGuid, $prop -Wait -NoNewWindow -ErrorAction SilentlyContinue 2>$null | Out-Null
            }

            Log-Message "Setting device=partition=$DevicePartition path=$EfiPath"

            $r1 = Start-Process "bcdedit.exe" -ArgumentList "/set", $newGuid, "device", "partition=$DevicePartition" -Wait -PassThru -NoNewWindow
            $r2 = Start-Process "bcdedit.exe" -ArgumentList "/set", $newGuid, "path", $EfiPath -Wait -PassThru -NoNewWindow
            Start-Process "bcdedit.exe" -ArgumentList "/set", $newGuid, "description", "`"$DistroName`"" -Wait -NoNewWindow -ErrorAction SilentlyContinue | Out-Null
            # Put it first in the firmware BootOrder (persistent)
            $r3 = Start-Process "bcdedit.exe" -ArgumentList "/set", "{fwbootmgr}", "displayorder", $newGuid, "/addfirst" -Wait -PassThru -NoNewWindow

            if ($r1.ExitCode -eq 0 -and $r2.ExitCode -eq 0 -and $r3.ExitCode -eq 0) {
                # Also set BootNext (one-time) so the very next restart boots Linux even on
                # firmware that re-sorts BootOrder. Not fatal if unsupported.
                $r4 = Start-Process "bcdedit.exe" -ArgumentList "/set", "{fwbootmgr}", "bootsequence", $newGuid -Wait -PassThru -NoNewWindow
                if ($r4.ExitCode -ne 0) {
                    Log-Message "Could not set one-time BootNext (exit code $($r4.ExitCode)); relying on boot order" -Error
                }
                Log-Message "UEFI boot entry created and set as default!"
                $bootCreated = $true
            } else {
                Log-Message "Some bcdedit commands failed (exit codes: device=$($r1.ExitCode), path=$($r2.ExitCode), displayorder=$($r3.ExitCode))" -Error
                Start-Process "bcdedit.exe" -ArgumentList "/delete", $newGuid -Wait -NoNewWindow -ErrorAction SilentlyContinue
            }
        } else {
            Log-Message "bcdedit /copy did not return a GUID: $copyOutputStr" -Error
        }
    }
    catch {
        Log-Message "Failed to create boot entry: $_" -Error
    }
    return $bootCreated
}

function Set-UILocked {
    param([bool]$Locked)
    $enabled = -not $Locked
    $startButton.Enabled = $enabled
    $exitButton.Enabled = $enabled
    $deleteIsoCheck.Enabled = $enabled
    $autoRestartCheck.Enabled = $enabled
    $customRadio.Enabled = $enabled
    $browseButton.Enabled = $enabled
    $distroCombo.Enabled = $enabled
    $refindCheck.Enabled = $enabled
}

function Update-DiskInfo {
    try {
        $cDrive = Get-Partition -DriveLetter C -ErrorAction Stop | Select-Object -First 1
        $disk = Get-Disk -Number $cDrive.DiskNumber -ErrorAction Stop
        $volume = Get-Volume -DriveLetter C -ErrorAction Stop

        $partitionNumber = if ($cDrive.PartitionNumber) {
            $cDrive.PartitionNumber
        } else {
            (Get-Partition -DiskNumber $cDrive.DiskNumber | Where-Object { $_.DriveLetter -eq 'C' }).PartitionNumber
        }

        $diskInfo = @"
C: Drive Information:
Total Size: $([math]::Round($volume.Size / 1GB, 2)) GB
Free Space: $([math]::Round($volume.SizeRemaining / 1GB, 2)) GB
File System: $($volume.FileSystem)
Disk Number: $($cDrive.DiskNumber)
Partition Number: $partitionNumber
"@

        $diskInfoText.Text = $diskInfo

        $script:CDriveInfo = @{
            DiskNumber = $cDrive.DiskNumber
            PartitionNumber = $partitionNumber
            FreeGB = [math]::Round($volume.SizeRemaining / 1GB, 2)
            TotalGB = [math]::Round($volume.Size / 1GB, 2)
        }

        # Max available stored for the disk plan dialog
        $script:MaxAvailableGB = [math]::Floor($script:CDriveInfo.FreeGB - $script:MinPartitionSizeGB - 10)
    }
    catch {
        Log-Message "Error getting disk information: $_" -Error
        $diskInfoText.Text = "Error retrieving disk information"
    }
}

# ============================================================
# DISK PLAN DIALOG
# ============================================================
function Get-DiskLayoutText {
    param(
        [int]$DiskNumber
    )
    $disk = Get-Disk -Number $DiskNumber
    $partitions = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Sort-Object Offset
    $lines = @()

    if (-not $partitions -or $partitions.Count -eq 0) {
        $lines += "  [Entire disk is unallocated]  $([math]::Round($disk.Size / 1GB, 2)) GB"
        return $lines
    }

    $previousEnd = [int64]0
    foreach ($part in $partitions) {
        if ($part.Offset -gt ($previousEnd + 1MB)) {
            $gapGB = [math]::Round(($part.Offset - $previousEnd) / 1GB, 2)
            if ($gapGB -gt 0.01) {
                $lines += "  [Unallocated]             $gapGB GB"
            }
        }

        $sizeGB = [math]::Round($part.Size / 1GB, 2)
        $label = Get-PartitionLabel -Part $part

        $freeNote = ""
        if ($part.DriveLetter) {
            try {
                $vol = Get-Volume -DriveLetter $part.DriveLetter -ErrorAction Stop
                if ($vol.SizeRemaining) {
                    $freeNote = "  (Free: $([math]::Round($vol.SizeRemaining / 1GB, 2)) GB)"
                }
            } catch {}
        }

        $lines += "  $label $sizeGB GB$freeNote"
        $previousEnd = $part.Offset + $part.Size
    }
    # Trailing
    if ($disk.Size -gt ($previousEnd + 1MB)) {
        $trailGB = [math]::Round(($disk.Size - $previousEnd) / 1GB, 2)
        if ($trailGB -gt 0.01) {
            $lines += "  [Unallocated]             $trailGB GB"
        }
    }

    return $lines
}

function Get-DiskUnallocatedGB {
    param(
        [int]$DiskNumber,
        [int64]$AfterOffset = 0
    )
    $disk = Get-Disk -Number $DiskNumber
    $partitions = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Sort-Object Offset

    $total = [int64]0
    $previousEnd = [int64]0

    if ($partitions) {
        foreach ($part in $partitions) {
            $gap = $part.Offset - $previousEnd
            if ($gap -gt 1MB -and $previousEnd -ge $AfterOffset) {
                $total += $gap
            }
            $previousEnd = $part.Offset + $part.Size
        }
    }
    $trailing = $disk.Size - $previousEnd
    if ($trailing -gt 1MB -and $previousEnd -ge $AfterOffset) {
        $total += $trailing
    }

    return [math]::Round($total / 1GB, 2)
}

function Show-DiskPlan {
    param(
        [string]$DistroName
    )

    $bootPartSizeGB = Get-BootPartSizeGB     # 7 GB (FAT32) or 12 GB (ext4)
    $bootPartFsType = Get-BootPartFsType     # "FAT32" or "ext4"

    # ---- Enumerate all suitable disks ----
    $allDisks = Get-Disk | Where-Object {
        $_.OperationalStatus -eq 'Online' -and $_.Size -gt 10GB
    } | Sort-Object Number

    $cDiskNumber = $script:CDriveInfo.DiskNumber

    # Build dropdown items: C: disk first, then others
    $diskItems = @()
    foreach ($d in $allDisks) {
        $dSizeGB = [math]::Round($d.Size / 1GB, 1)
        $dFreeGB = Get-DiskUnallocatedGB -DiskNumber $d.Number
        $busType = if ($d.BusType) { $d.BusType } else { "Unknown" }
        $model = if ($d.Model) { $d.Model.Trim() } else { "Disk" }

        $letters = (Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue |
            Where-Object { $_.DriveLetter } |
            ForEach-Object { "$($_.DriveLetter):" }) -join ", "
        $letterInfo = if ($letters) { " [$letters]" } else { "" }

        $isCDisk = ($d.Number -eq $cDiskNumber)
        $prefix = if ($isCDisk) { "Disk $($d.Number) (Windows)" } else { "Disk $($d.Number)" }

        $diskItems += [PSCustomObject]@{
            Number = $d.Number
            Label = "$prefix - $model - $dSizeGB GB ($busType)$letterInfo - Free: $dFreeGB GB"
            IsCDisk = $isCDisk
            TotalGB = $dSizeGB
            FreeGB = $dFreeGB
        }
    }

    # ---- Build the dialog ----
    $planForm = New-Object System.Windows.Forms.Form
    $planForm.Text = "Disk Plan - Review Before Proceeding"
    $planForm.Size = New-Object System.Drawing.Size(720, 780)
    $planForm.StartPosition = "CenterParent"
    $planForm.FormBorderStyle = "Sizable"
    $planForm.MinimumSize = New-Object System.Drawing.Size(720, 480)
    $planForm.MaximizeBox = $true
    $planForm.MinimizeBox = $false
    $planForm.AutoScroll = $true

    $planFont = New-Object System.Drawing.Font("Segoe UI", 9)
    $planBoldFont = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $planHeaderFont = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $planMonoFont = New-Object System.Drawing.Font("Consolas", 9)

    $yPos = 12

    # Title
    $titleLabel = New-Object System.Windows.Forms.Label
    $titleLabel.Text = "Review Disk Changes for $DistroName"
    $titleLabel.Font = $planHeaderFont
    $titleLabel.Location = New-Object System.Drawing.Point(16, $yPos)
    $titleLabel.Size = New-Object System.Drawing.Size(670, 26)
    $planForm.Controls.Add($titleLabel)
    $yPos += 32

    # Warning banner
    $warningPanel = New-Object System.Windows.Forms.Panel
    $warningPanel.Location = New-Object System.Drawing.Point(16, $yPos)
    $warningPanel.Size = New-Object System.Drawing.Size(670, 42)
    $warningPanel.BackColor = [System.Drawing.Color]::FromArgb(255, 248, 220)
    $warningPanel.BorderStyle = "FixedSingle"
    $planForm.Controls.Add($warningPanel)

    $warningLabel = New-Object System.Windows.Forms.Label
    $warningLabel.Text = [char]0x26A0 + "  These changes modify your disk's partition table. Some options (like wipe and reformat) will DESTROY ALL DATA on the target disk. Make sure you have a backup of important files before proceeding."
    $warningLabel.Font = $planFont
    $warningLabel.Location = New-Object System.Drawing.Point(8, 4)
    $warningLabel.Size = New-Object System.Drawing.Size(650, 34)
    $warningPanel.Controls.Add($warningLabel)
    $yPos += 52

    # ---- TARGET DISK SELECTOR ----
    $diskSelectGroup = New-Object System.Windows.Forms.GroupBox
    $diskSelectGroup.Text = "Target Disk"
    $diskSelectGroup.Font = $planBoldFont
    $diskSelectGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $diskSelectGroup.Size = New-Object System.Drawing.Size(670, 56)
    $planForm.Controls.Add($diskSelectGroup)

    $diskCombo = New-Object System.Windows.Forms.ComboBox
    $diskCombo.Font = $planFont
    $diskCombo.DropDownStyle = "DropDownList"
    $diskCombo.Location = New-Object System.Drawing.Point(10, 22)
    $diskCombo.Size = New-Object System.Drawing.Size(648, 24)
    $diskSelectGroup.Controls.Add($diskCombo)

    foreach ($item in $diskItems) {
        $diskCombo.Items.Add($item.Label) | Out-Null
    }
    $cIndex = 0
    for ($i = 0; $i -lt $diskItems.Count; $i++) {
        if ($diskItems[$i].IsCDisk) { $cIndex = $i; break }
    }
    $diskCombo.SelectedIndex = $cIndex
    $yPos += 66

    # ---- LINUX PARTITION SIZE ----
    $sizeGroup = New-Object System.Windows.Forms.GroupBox
    $sizeGroup.Text = "Linux Partition Size"
    $sizeGroup.Font = $planBoldFont
    $sizeGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $sizeGroup.Size = New-Object System.Drawing.Size(670, 56)
    $planForm.Controls.Add($sizeGroup)

    $sizeLabel = New-Object System.Windows.Forms.Label
    $sizeLabel.Text = "Size for Linux (GB):"
    $sizeLabel.Font = $planFont
    $sizeLabel.Location = New-Object System.Drawing.Point(10, 24)
    $sizeLabel.Size = New-Object System.Drawing.Size(130, 20)
    $sizeGroup.Controls.Add($sizeLabel)

    $sizeNumeric = New-Object System.Windows.Forms.NumericUpDown
    $sizeNumeric.Font = $planFont
    $sizeNumeric.Location = New-Object System.Drawing.Point(145, 22)
    $sizeNumeric.Size = New-Object System.Drawing.Size(80, 24)
    $sizeNumeric.Minimum = $script:MinLinuxSizeGB
    $sizeNumeric.Maximum = if ($script:MaxAvailableGB -gt $script:MinLinuxSizeGB) { $script:MaxAvailableGB } else { 10000 }
    $sizeNumeric.Value = 30
    $sizeGroup.Controls.Add($sizeNumeric)

    $sizeHelpLabel = New-Object System.Windows.Forms.Label
    $sizeHelpLabel.Text = "Minimum: 20 GB, Recommended: 100+ GB"
    $sizeHelpLabel.Font = $planFont
    $sizeHelpLabel.Location = New-Object System.Drawing.Point(240, 24)
    $sizeHelpLabel.Size = New-Object System.Drawing.Size(400, 20)
    $sizeGroup.Controls.Add($sizeHelpLabel)
    $yPos += 66

    # ---- CURRENT LAYOUT ----
    $currentGroup = New-Object System.Windows.Forms.GroupBox
    $currentGroup.Text = "Current Disk Layout"
    $currentGroup.Font = $planBoldFont
    $currentGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $currentGroup.Size = New-Object System.Drawing.Size(670, 150)
    $planForm.Controls.Add($currentGroup)

    $currentText = New-Object System.Windows.Forms.TextBox
    $currentText.Multiline = $true
    $currentText.ReadOnly = $true
    $currentText.ScrollBars = "Vertical"
    $currentText.Font = $planMonoFont
    $currentText.Location = New-Object System.Drawing.Point(10, 20)
    $currentText.Size = New-Object System.Drawing.Size(648, 120)
    $currentText.BackColor = [System.Drawing.Color]::White
    $currentGroup.Controls.Add($currentText)
    $yPos += 160

    # ---- STRATEGY SELECTION ----
    $strategyGroup = New-Object System.Windows.Forms.GroupBox
    $strategyGroup.Text = "Installation Strategy"
    $strategyGroup.Font = $planBoldFont
    $strategyGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $strategyGroup.Size = New-Object System.Drawing.Size(670, 104)
    $planForm.Controls.Add($strategyGroup)

    $stratPanel = New-Object System.Windows.Forms.Panel
    $stratPanel.Location = New-Object System.Drawing.Point(10, 18)
    $stratPanel.Size = New-Object System.Drawing.Size(648, 80)
    $strategyGroup.Controls.Add($stratPanel)

    $radioShrink = New-Object System.Windows.Forms.RadioButton
    $radioShrink.Font = $planFont
    $radioShrink.Location = New-Object System.Drawing.Point(0, 0)
    $radioShrink.Size = New-Object System.Drawing.Size(640, 20)
    $radioShrink.Checked = $true
    $stratPanel.Controls.Add($radioShrink)

    $radioFreeAll = New-Object System.Windows.Forms.RadioButton
    $radioFreeAll.Font = $planFont
    $radioFreeAll.Location = New-Object System.Drawing.Point(0, 24)
    $radioFreeAll.Size = New-Object System.Drawing.Size(640, 20)
    $stratPanel.Controls.Add($radioFreeAll)

    $radioWipe = New-Object System.Windows.Forms.RadioButton
    $radioWipe.Font = $planFont
    $radioWipe.ForeColor = [System.Drawing.Color]::DarkRed
    $radioWipe.Location = New-Object System.Drawing.Point(0, 48)
    $radioWipe.Size = New-Object System.Drawing.Size(640, 20)
    $radioWipe.Visible = $false
    $stratPanel.Controls.Add($radioWipe)
    $yPos += 112

    # ---- PLANNED CHANGES ----
    $changesGroup = New-Object System.Windows.Forms.GroupBox
    $changesGroup.Text = "Planned Changes"
    $changesGroup.Font = $planBoldFont
    $changesGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $changesGroup.Size = New-Object System.Drawing.Size(670, 100)
    $planForm.Controls.Add($changesGroup)

    $changesText = New-Object System.Windows.Forms.TextBox
    $changesText.Multiline = $true
    $changesText.ReadOnly = $true
    $changesText.Font = $planMonoFont
    $changesText.Location = New-Object System.Drawing.Point(10, 20)
    $changesText.Size = New-Object System.Drawing.Size(648, 70)
    $changesText.BackColor = [System.Drawing.Color]::White
    $changesGroup.Controls.Add($changesText)
    $yPos += 110

    # ---- AFTER LAYOUT ----
    $afterGroup = New-Object System.Windows.Forms.GroupBox
    $afterGroup.Text = "Disk Layout After Changes"
    $afterGroup.Font = $planBoldFont
    $afterGroup.Location = New-Object System.Drawing.Point(16, $yPos)
    $afterGroup.Size = New-Object System.Drawing.Size(670, 130)
    $planForm.Controls.Add($afterGroup)

    $afterText = New-Object System.Windows.Forms.TextBox
    $afterText.Multiline = $true
    $afterText.ReadOnly = $true
    $afterText.ScrollBars = "Vertical"
    $afterText.Font = $planMonoFont
    $afterText.Location = New-Object System.Drawing.Point(10, 20)
    $afterText.Size = New-Object System.Drawing.Size(648, 100)
    $afterText.BackColor = [System.Drawing.Color]::White
    $afterGroup.Controls.Add($afterText)
    $yPos += 140

    # Track selected disk number and shrink info
    $script:DiskPlanStrategy = "shrink_all"
    $script:DiskPlanTargetDisk = $cDiskNumber
    $script:DiskPlanShrinkLetter = $null
    $script:DiskPlanShrinkAmount = 0

    # ---- Master update function ----
    $updateAll = {
        $selIndex = $diskCombo.SelectedIndex
        if ($selIndex -lt 0) { return }
        $selDisk = $diskItems[$selIndex]
        $selDiskNum = $selDisk.Number
        $isTargetCDisk = $selDisk.IsCDisk

        $LinuxSizeGB = [int]$sizeNumeric.Value
        $useRefind = $refindCheck.Checked
        $refindGB = if ($useRefind) { 0.1 } else { 0 }
        $totalNeededGB = $LinuxSizeGB + $bootPartSizeGB + $refindGB

        $script:DiskPlanTargetDisk = $selDiskNum

        # Update current layout text
        $layoutLines = Get-DiskLayoutText -DiskNumber $selDiskNum
        $diskObj = Get-Disk -Number $selDiskNum
        $dTotalGB = [math]::Round($diskObj.Size / 1GB, 2)
        $currentGroup.Text = "Current Disk Layout  (Disk $selDiskNum - $dTotalGB GB)"

        $totalFreeGB = Get-DiskUnallocatedGB -DiskNumber $selDiskNum
        if ($totalFreeGB -gt 0.01) {
            $layoutLines += ""
            $layoutLines += "  Total unallocated space: $totalFreeGB GB"
        }
        $currentText.Text = ($layoutLines -join "`r`n")

        if ($isTargetCDisk) {
            # ---- C: disk strategies ----
            $radioWipe.Visible = $false
            $radioWipe.Checked = $false
            $cPartition = Get-Partition -DriveLetter C
            $cSizeGB = [math]::Round($cPartition.Size / 1GB, 2)
            $cFreeGB = $script:CDriveInfo.FreeGB
            $cPartitionEnd = $cPartition.Offset + $cPartition.Size
            $usableFreeGB = Get-DiskUnallocatedGB -DiskNumber $selDiskNum -AfterOffset $cPartitionEnd

            $canFreeAll = ($usableFreeGB -ge ($totalNeededGB + 1))
            $canFreeBoot = ($usableFreeGB -ge ($bootPartSizeGB + $refindGB + 1))

            $refindNote = if ($useRefind) { " + rEFInd (0.1 GB)" } else { "" }
            $radioShrink.Text = "Shrink C: by $totalNeededGB GB for Linux ($LinuxSizeGB GB) + boot ($bootPartSizeGB GB)$refindNote"
            $radioShrink.Visible = $true
            $radioShrink.Enabled = $true

            if ($canFreeAll) {
                $radioFreeAll.Text = "Use existing unallocated space ($([math]::Round($usableFreeGB, 1)) GB available) - no shrink needed"
                $radioFreeAll.Visible = $true
                $radioFreeAll.Enabled = $true
            } elseif ($canFreeBoot) {
                $radioFreeAll.Text = "Use existing free space for $bootPartSizeGB GB boot partition, shrink C: by $LinuxSizeGB GB for Linux only"
                $radioFreeAll.Visible = $true
                $radioFreeAll.Enabled = $true
            } else {
                $radioFreeAll.Visible = $false
                $radioFreeAll.Checked = $false
                if (-not $radioShrink.Checked) { $radioShrink.Checked = $true }
            }

            $strategyGroup.Visible = $true

            $strategy = "shrink_all"
            if ($radioFreeAll.Visible -and $radioFreeAll.Checked) {
                if ($canFreeAll) { $strategy = "use_free_all" }
                elseif ($canFreeBoot) { $strategy = "use_free_boot" }
            }
            $script:DiskPlanStrategy = $strategy

            $changeLines = @()
            $afterLines = @()
            $partitions = Get-Partition -DiskNumber $selDiskNum | Sort-Object Offset

            # Always resolve the selected distro first
            $distro = Get-SelectedDistro
            $distroName = if ($customRadio.Checked -and $script:CustomIsoPath) {
                [System.IO.Path]::GetFileNameWithoutExtension($script:CustomIsoPath)
            } elseif ($distro -and $distro.Name) {
                $distro.Name
            } else {
                $DistroName
            }
            switch ($strategy) {
                "shrink_all" {
                    $newCSizeGB = [math]::Round($cSizeGB - $totalNeededGB, 2)
                    $step = 1
                    $changeLines += "  $step. Shrink C: partition from $cSizeGB GB to $newCSizeGB GB  (-$totalNeededGB GB)"
                    $step++
                    $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE) with $distroName files"
                    if ($useRefind) {
                        $step++
                        $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                    }
                    $step++
                    $changeLines += "  $step. Leave $LinuxSizeGB GB unallocated for Linux installation"
                    $step++
                    if ($useRefind) {
                        $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                    } else {
                        $changeLines += "  $step. Configure UEFI boot entry for $distroName"
                    }

                    $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $distroName `
                        -BootPartSizeGB $bootPartSizeGB -LinuxSizeGB $LinuxSizeGB `
                        -ShrinkLetter 'C' -NewShrinkSizeGB $newCSizeGB -UseRefind:$useRefind
                }
                "use_free_all" {
                    $step = 1
                    $changeLines += "  $step. C: partition is NOT modified (stays at $cSizeGB GB)"
                    $step++
                    $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE) in existing free space"
                    if ($useRefind) {
                        $step++
                        $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                    }
                    $step++
                    $remainFreeGB = [math]::Round($usableFreeGB - $bootPartSizeGB - $refindGB, 1)
                    $changeLines += "  $step. Remaining ~$remainFreeGB GB stays unallocated for Linux"
                    $step++
                    if ($useRefind) {
                        $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                    } else {
                        $changeLines += "  $step. Configure UEFI boot entry for $distroName"
                    }

                    $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $distroName `
                        -BootPartSizeGB $bootPartSizeGB -ShowUnchanged -AppendLinuxAndBoot `
                        -RemainingFreeGB $remainFreeGB -UseRefind:$useRefind
                }
                "use_free_boot" {
                    $newCSizeGB = [math]::Round($cSizeGB - $LinuxSizeGB, 2)
                    $step = 1
                    $changeLines += "  $step. Shrink C: partition from $cSizeGB GB to $newCSizeGB GB  (-$LinuxSizeGB GB)"
                    $step++
                    $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE) in existing free space"
                    if ($useRefind) {
                        $step++
                        $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                    }
                    $step++
                    $changeLines += "  $step. Leave $LinuxSizeGB GB (from C: shrink) unallocated for Linux"
                    $step++
                    if ($useRefind) {
                        $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                    } else {
                        $changeLines += "  $step. Configure UEFI boot entry for $distroName"
                    }

                    $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $distroName `
                        -BootPartSizeGB $bootPartSizeGB -LinuxSizeGB $LinuxSizeGB `
                        -ShrinkLetter 'C' -NewShrinkSizeGB $newCSizeGB -ShrinkLinuxOnly
                    $afterLines += "  LINUX_LIVE ($bootPartFsType)     $bootPartSizeGB GB  <-- $distroName live boot"
                    if ($useRefind) {
                        $afterLines += "  REFIND (FAT32)         0.1 GB  <-- rEFInd boot manager"
                    }
                }
            }

            $changesText.Text = ($changeLines -join "`r`n")
            $afterText.Text = ($afterLines -join "`r`n")

        } else {
            # ---- Other disk ----
            $shrinkablePartitions = @()
            $partitions = Get-Partition -DiskNumber $selDiskNum -ErrorAction SilentlyContinue | Sort-Object Offset
            if ($partitions) {
                foreach ($part in $partitions) {
                    if ($part.DriveLetter) {
                        try {
                            $vol = Get-Volume -DriveLetter $part.DriveLetter -ErrorAction Stop
                            if ($vol.FileSystem -eq "NTFS" -and $vol.SizeRemaining -gt ($totalNeededGB * 1GB)) {
                                $shrinkablePartitions += [PSCustomObject]@{
                                    DriveLetter = $part.DriveLetter
                                    SizeGB = [math]::Round($part.Size / 1GB, 2)
                                    FreeGB = [math]::Round($vol.SizeRemaining / 1GB, 2)
                                    PartitionNumber = $part.PartitionNumber
                                }
                            }
                        } catch {}
                    }
                }
            }

            $diskFreeGB = $selDisk.FreeGB
            $hasFreeSpace = ($diskFreeGB -ge ($bootPartSizeGB + $refindGB + 1))
            $hasShrinkable = ($shrinkablePartitions.Count -gt 0)

            $nonNtfsPartitions = @()
            if ($partitions) {
                foreach ($part in $partitions) {
                    if ($part.DriveLetter) {
                        try {
                            $vol = Get-Volume -DriveLetter $part.DriveLetter -ErrorAction Stop
                            if ($vol.FileSystem -ne "NTFS" -and $vol.FileSystem) {
                                $nonNtfsPartitions += [PSCustomObject]@{
                                    DriveLetter = $part.DriveLetter
                                    FileSystem = $vol.FileSystem
                                    SizeGB = [math]::Round($part.Size / 1GB, 2)
                                }
                            }
                        } catch {}
                    }
                }
            }

            # Configure radio buttons for other-drive strategies
            if ($hasFreeSpace) {
                $radioShrink.Text = "Use existing unallocated space ($([math]::Round($diskFreeGB, 1)) GB) on Disk $selDiskNum"
                $radioShrink.Visible = $true
                $radioShrink.Enabled = $true
                if (-not $radioShrink.Checked -and -not $radioFreeAll.Checked -and -not $radioWipe.Checked) {
                    $radioShrink.Checked = $true
                }
            } else {
                $radioShrink.Visible = $false
                $radioShrink.Checked = $false
            }

            if ($hasShrinkable) {
                $bestShrink = $shrinkablePartitions | Sort-Object FreeGB -Descending | Select-Object -First 1
                $radioFreeAll.Text = "Shrink $($bestShrink.DriveLetter): ($($bestShrink.SizeGB) GB, $($bestShrink.FreeGB) GB free) on Disk $selDiskNum to make space"
                $radioFreeAll.Visible = $true
                $radioFreeAll.Enabled = $true
                if (-not $hasFreeSpace -and -not $radioWipe.Checked) {
                    $radioFreeAll.Checked = $true
                }
            } else {
                $radioFreeAll.Visible = $false
                $radioFreeAll.Checked = $false
            }

            # Always offer wipe & reformat for non-C: disks if disk is large enough
            $wipeMinGB = $bootPartSizeGB + $refindGB + 1
            $diskSizeOK = ($selDisk.TotalGB -ge $wipeMinGB)
            $radioWipe.Text = [char]0x26A0 + " Wipe & reformat entire disk ($($selDisk.TotalGB) GB) - ALL DATA ON DISK $selDiskNum WILL BE DESTROYED"
            $radioWipe.Visible = $true
            $radioWipe.Enabled = $diskSizeOK

            if (-not $hasFreeSpace -and -not $hasShrinkable) {
                if ($diskSizeOK) {
                    $radioShrink.Text = "No unallocated space or shrinkable partitions on Disk $selDiskNum"
                    $radioShrink.Visible = $true
                    $radioShrink.Enabled = $false
                    $radioShrink.Checked = $false

                    if ($nonNtfsPartitions.Count -gt 0) {
                        $fsTypes = ($nonNtfsPartitions | ForEach-Object { "$($_.DriveLetter): ($($_.FileSystem))" }) -join ", "
                        $radioFreeAll.Text = "Cannot shrink $fsTypes - only NTFS partitions can be resized by Windows"
                        $radioFreeAll.Visible = $true
                        $radioFreeAll.Enabled = $false
                        $radioFreeAll.Checked = $false
                    }

                    if (-not $radioWipe.Checked) {
                        $radioWipe.Checked = $true
                    }
                } else {
                    $radioShrink.Text = "No unallocated space or shrinkable partitions on Disk $selDiskNum"
                    $radioShrink.Visible = $true
                    $radioShrink.Enabled = $false
                    $radioShrink.Checked = $false
                    $radioFreeAll.Visible = $false

                    if ($nonNtfsPartitions.Count -gt 0) {
                        $fsTypes = ($nonNtfsPartitions | ForEach-Object { "$($_.DriveLetter): ($($_.FileSystem))" }) -join ", "
                        $radioFreeAll.Text = "Cannot shrink $fsTypes - only NTFS partitions can be resized by Windows"
                        $radioFreeAll.Visible = $true
                        $radioFreeAll.Enabled = $false
                        $radioFreeAll.Checked = $false
                    }
                }
            }

            $strategyGroup.Visible = $true

            $usingWipe = ($radioWipe.Visible -and $radioWipe.Checked)

            if ($usingWipe) {
                $usingShrink = $false
            } elseif ($hasShrinkable -and -not $hasFreeSpace -and -not $usingWipe) {
                $usingShrink = $true
            } elseif ($hasFreeSpace -and -not $hasShrinkable) {
                $usingShrink = $false
            } elseif ($hasFreeSpace -and $hasShrinkable) {
                $usingShrink = $radioFreeAll.Checked
            } else {
                $usingShrink = $false
            }

            if ($usingWipe) {
                $script:DiskPlanStrategy = "wipe_disk"
                $script:DiskPlanShrinkLetter = $null
                $script:DiskPlanShrinkAmount = 0
            } elseif ($usingShrink) {
                $script:DiskPlanStrategy = "other_drive_shrink"
                $script:DiskPlanShrinkLetter = $bestShrink.DriveLetter
                $script:DiskPlanShrinkAmount = $totalNeededGB
            } else {
                $script:DiskPlanStrategy = "other_drive"
                $script:DiskPlanShrinkLetter = $null
                $script:DiskPlanShrinkAmount = 0
            }

            $changeLines = @()
            $afterLines = @()

            if ($usingWipe) {
                $usableGB = [math]::Round($selDisk.TotalGB - $bootPartSizeGB - $refindGB, 1)

                $changeLines += "  ** WARNING: This will ERASE ALL DATA on this disk! **"
                $changeLines += ""
                $step = 1
                $changeLines += "  $step. C: partition is NOT modified (different disk)"
                $step++
                $changeLines += "  $step. Wipe Disk $selDiskNum and create a new GPT partition table"
                $step++
                $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE)"
                if ($useRefind) {
                    $step++
                    $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                }
                $step++
                $changeLines += "  $step. Leave ~$usableGB GB unallocated for Linux installation"
                $step++
                if ($useRefind) {
                    $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                } else {
                    $changeLines += "  $step. Install bootloader to Windows ESP and configure UEFI boot entry for $DistroName"
                }

                $afterLines += "  LINUX_LIVE ($bootPartFsType)     $bootPartSizeGB GB  <-- $DistroName live boot"
                if ($useRefind) {
                    $afterLines += "  REFIND (FAT32)         0.1 GB  <-- rEFInd boot manager"
                }
                $afterLines += "  [Unallocated - Linux]  ~$usableGB GB  <-- for Linux installer"
            } elseif ($usingShrink) {
                $shrinkTarget = $bestShrink
                $newPartSizeGB = [math]::Round($shrinkTarget.SizeGB - $totalNeededGB, 2)
                $step = 1
                $changeLines += "  $step. C: partition is NOT modified (different disk selected)"
                $step++
                $changeLines += "  $step. Shrink $($shrinkTarget.DriveLetter): from $($shrinkTarget.SizeGB) GB to $newPartSizeGB GB  (-$totalNeededGB GB)"
                $step++
                $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE) on Disk $selDiskNum"
                if ($useRefind) {
                    $step++
                    $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                }
                $step++
                $changeLines += "  $step. Leave $LinuxSizeGB GB unallocated for Linux installation"
                $step++
                if ($useRefind) {
                    $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                } else {
                    $changeLines += "  $step. Configure UEFI boot entry for $DistroName"
                }

                if ($partitions) {
                    $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $DistroName `
                        -BootPartSizeGB $bootPartSizeGB -LinuxSizeGB $LinuxSizeGB `
                        -ShrinkLetter $shrinkTarget.DriveLetter -NewShrinkSizeGB $newPartSizeGB -UseRefind:$useRefind
                }
            } else {
                if ($hasFreeSpace) {
                    $step = 1
                    $changeLines += "  $step. C: partition is NOT modified (different disk selected)"
                    $step++
                    $changeLines += "  $step. Create $bootPartSizeGB GB $bootPartFsType boot partition (LINUX_LIVE) on Disk $selDiskNum"
                    if ($useRefind) {
                        $step++
                        $changeLines += "  $step. Create 100 MB FAT32 rEFInd partition"
                    }
                    $step++
                    $changeLines += "  $step. Remaining unallocated space on Disk $selDiskNum available for Linux"
                    $step++
                    if ($useRefind) {
                        $changeLines += "  $step. Install rEFInd boot manager and configure UEFI boot entry"
                    } else {
                        $changeLines += "  $step. Configure UEFI boot entry for $DistroName"
                    }

                    $remainFreeGB = [math]::Round($diskFreeGB - $bootPartSizeGB - $refindGB, 1)
                    if ($partitions) {
                        $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $DistroName `
                            -BootPartSizeGB $bootPartSizeGB -ShowUnchanged -AppendLinuxAndBoot `
                            -RemainingFreeGB $remainFreeGB -UseRefind:$useRefind
                    }
                } else {
                    $changeLines += "  Cannot proceed with this disk."
                    $changeLines += ""
                    if ($nonNtfsPartitions.Count -gt 0) {
                        foreach ($nfp in $nonNtfsPartitions) {
                            $changeLines += "  $($nfp.DriveLetter): is $($nfp.FileSystem) ($($nfp.SizeGB) GB) - cannot be shrunk by Windows."
                        }
                        $changeLines += ""
                        $changeLines += "  To use this disk, you would need to:"
                        $changeLines += "    - Back up your data from the drive"
                        $changeLines += "    - Shrink or delete the partition using Disk Management"
                        $changeLines += "    - Re-run ULLI (it will detect the free space)"
                    } else {
                        $changeLines += "  No unallocated space available on this disk."
                    }

                    if ($partitions) {
                        $afterLines = Format-AfterLayout -Partitions $partitions -DistroName $DistroName `
                            -BootPartSizeGB $bootPartSizeGB -NoChanges
                    }
                }
            }

            $changesText.Text = ($changeLines -join "`r`n")
            $afterText.Text = ($afterLines -join "`r`n")
        }
    }

    # Wire events
    $diskCombo.Add_SelectedIndexChanged({
        $radioShrink.Checked = $true
        & $updateAll
    })
    $sizeNumeric.Add_ValueChanged({ & $updateAll })
    $radioShrink.Add_CheckedChanged({ & $updateAll })
    $radioFreeAll.Add_CheckedChanged({ & $updateAll })
    $radioWipe.Add_CheckedChanged({ & $updateAll })

    # Initial update
    & $updateAll

    # ---- BUTTONS ----
    $confirmButton = New-Object System.Windows.Forms.Button
    $confirmButton.Text = "Confirm && Proceed"
    $confirmButton.Font = $planBoldFont
    $confirmButton.Size = New-Object System.Drawing.Size(160, 38)
    $confirmButton.Location = New-Object System.Drawing.Point(362, $yPos)
    $confirmButton.BackColor = [System.Drawing.Color]::FromArgb(135, 185, 74)
    $confirmButton.ForeColor = [System.Drawing.Color]::White
    $confirmButton.FlatStyle = "Flat"
    $planForm.Controls.Add($confirmButton)

    $cancelPlanButton = New-Object System.Windows.Forms.Button
    $cancelPlanButton.Text = "Cancel"
    $cancelPlanButton.Font = $planFont
    $cancelPlanButton.Size = New-Object System.Drawing.Size(120, 38)
    $cancelPlanButton.Location = New-Object System.Drawing.Point(532, $yPos)
    $planForm.Controls.Add($cancelPlanButton)

    $script:DiskPlanApproved = $false

    $confirmButton.Add_Click({
        $selIndex = $diskCombo.SelectedIndex
        $selDisk = $diskItems[$selIndex]

        if (-not $selDisk.IsCDisk) {
            $strat = $script:DiskPlanStrategy
            if ($strat -eq "other_drive") {
                $minFreeNeeded = $bootPartSizeGB + $refindGB + 1
                if ($selDisk.FreeGB -lt $minFreeNeeded) {
                    [System.Windows.Forms.MessageBox]::Show(
                        "Disk $($selDisk.Number) does not have enough unallocated space.`n`n" +
                        "Need at least $minFreeNeeded GB of free space, but only $($selDisk.FreeGB) GB available.`n`n" +
                        "Please select a different disk or choose to shrink a partition.",
                        "Insufficient Space on Target Disk",
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Warning
                    )
                    return
                }
            } elseif ($strat -eq "other_drive_shrink") {
                $powerConfirm = [System.Windows.Forms.MessageBox]::Show(
                    "Keep your computer plugged in!`n`n" +
                    "A partition resize is about to begin. Power loss during this process " +
                    "could corrupt your partition table.`n`n" +
                    "Make sure your computer is connected to AC power before continuing.",
                    "Power Requirement Warning",
                    [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                if ($powerConfirm -ne [System.Windows.Forms.DialogResult]::OK) {
                    return
                }
            } elseif ($strat -eq "wipe_disk") {
                $powerConfirm = [System.Windows.Forms.MessageBox]::Show(
                    "Keep your computer plugged in!`n`n" +
                    "A partition resize is about to begin. Power loss during this process " +
                    "could corrupt your partition table.`n`n" +
                    "Make sure your computer is connected to AC power before continuing.",
                    "Power Requirement Warning",
                    [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                if ($powerConfirm -ne [System.Windows.Forms.DialogResult]::OK) {
                    return
                }
                
                $wipeConfirm = [System.Windows.Forms.MessageBox]::Show(
                    "WARNING: You are about to ERASE ALL DATA on Disk $($selDisk.Number)!`n`n" +
                    "This will:`n" +
                    "  - Destroy the partition table`n" +
                    "  - Delete ALL partitions and data`n" +
                    "  - Create a fresh GPT layout`n`n" +
                    "This action CANNOT be undone.`n`n" +
                    "Are you absolutely sure?",
                    "Confirm Disk Wipe",
                    [System.Windows.Forms.MessageBoxButtons]::YesNo,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                if ($wipeConfirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                    return
                }
            } elseif ($strat -eq "other_drive" -and -not ($selDisk.FreeGB -ge ($bootPartSizeGB + $refindGB + 1))) {
                [System.Windows.Forms.MessageBox]::Show(
                    "Disk $($selDisk.Number) cannot be used as-is.`n`n" +
                    "It has no unallocated space and no NTFS partitions that can be shrunk.`n" +
                    "You may need to shrink or remove a partition manually first.",
                    "Cannot Use Target Disk",
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                return
            } else {
                [System.Windows.Forms.MessageBox]::Show(
                    "Disk $($selDisk.Number) has no unallocated space and no shrinkable NTFS partitions.`n`n" +
                    "Please select a different disk.",
                    "Cannot Use Target Disk",
                    [System.Windows.Forms.MessageBoxButtons]::OK,
                    [System.Windows.Forms.MessageBoxIcon]::Warning
                )
                return
            }
        }

        $script:DiskPlanApproved = $true
        $planForm.Close()
    })

    $cancelPlanButton.Add_Click({
        $script:DiskPlanApproved = $false
        $planForm.Close()
    })

    $planScreenH = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea.Height
    $desiredH = $yPos + 52 + ($planForm.Size.Height - $planForm.ClientSize.Height)
    $cappedH = [Math]::Min($desiredH, $planScreenH - 40)
    $planForm.ClientSize = New-Object System.Drawing.Size(702, ($yPos + 52))
    if ($desiredH -gt ($planScreenH - 40)) {
        $planForm.Size = New-Object System.Drawing.Size($planForm.Size.Width, $cappedH)
    }

    $planForm.ShowDialog($form)

    return @{
        Approved = $script:DiskPlanApproved
        Strategy = $script:DiskPlanStrategy
        TargetDiskNumber = $script:DiskPlanTargetDisk
        ShrinkDriveLetter = $script:DiskPlanShrinkLetter
        ShrinkAmountGB = $script:DiskPlanShrinkAmount
        LinuxSizeGB = [int]$sizeNumeric.Value
        UseRefind = $refindCheck.Checked
        UseExt4Boot = $ext4BootCheck.Checked
    }
}

function Verify-ISOChecksum {
    param(
        [string]$FilePath
    )

    Log-Message "Verifying ISO checksum..."
    Set-Status "Verifying ISO integrity..."

    try {
        $distro = Get-SelectedDistro
        $expectedHash = $distro.Checksum
        Log-Message "Expected SHA256: $expectedHash"

        Log-Message "Calculating SHA256 checksum of downloaded ISO (this may take a minute)..."
        $actualHash = (Get-FileHash -Path $FilePath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLower()
        Log-Message "Actual SHA256:   $actualHash"

        if ($actualHash -eq $expectedHash) {
            Log-Message "[PASS] Checksum verification PASSED - ISO is authentic!"
            return $true
        } else {
            Log-Message "[FAIL] Checksum verification FAILED - ISO may be corrupted or tampered!" -Error

            $response = [System.Windows.Forms.MessageBox]::Show(
                "The ISO file checksum does not match the expected checksum!`n`n" +
                "Expected: $expectedHash`n" +
                "Actual:   $actualHash`n`n" +
                "This could mean the file is corrupted or has been tampered with.`n" +
                "Do you want to delete it and re-download?",
                "Checksum Verification Failed",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )

            if ($response -eq [System.Windows.Forms.DialogResult]::Yes) {
                try {
                    Remove-Item $FilePath -Force
                    Log-Message "Corrupted ISO deleted"
                } catch {
                    Log-Message "Error deleting ISO: $_" -Error
                }
            }

            return $false
        }
    }
    catch {
        Log-Message "Error calculating checksum: $_" -Error

        $response = [System.Windows.Forms.MessageBox]::Show(
            "Unable to verify the ISO checksum. Error: $_`n`n" +
            "Do you want to continue anyway?",
            "Checksum Verification Error",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        return ($response -eq [System.Windows.Forms.DialogResult]::Yes)
    }
}

function Download-LinuxISO {
    param(
        [string]$Destination
    )

    $distro = Get-SelectedDistro
    $isoName = $distro.Name
    $expectedSize = $distro.ExpectedSize
    $mirrors = $distro.Mirrors

    Log-Message "Downloading $isoName ISO ($expectedSize)..."
    Log-Message "This may take a while depending on your internet speed..."

    foreach ($i in 0..($mirrors.Count - 1)) {
        $mirror = $mirrors[$i]
        Log-Message "Trying mirror $($i + 1)/$($mirrors.Count): $($mirror.Split('/')[2])"
        Set-Status "Connecting to mirror..."

        try {
            Add-Type -AssemblyName System.Net.Http

            $httpClient = New-Object System.Net.Http.HttpClient
            $httpClient.Timeout = [TimeSpan]::FromMinutes(60)

            $response = $httpClient.GetAsync($mirror, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).Result

            if ($response.IsSuccessStatusCode) {
                $totalBytes = $response.Content.Headers.ContentLength
                $totalMB = [math]::Round($totalBytes / 1MB, 1)
                Log-Message "File size: $totalMB MB"

                $fileStream = [System.IO.File]::Create($Destination)
                $downloadStream = $response.Content.ReadAsStreamAsync().Result

                $buffer = New-Object byte[] 81920
                $totalRead = 0
                $lastUpdate = [DateTime]::Now
                $updateInterval = [TimeSpan]::FromMilliseconds(500)

                Set-Status "Downloading..."

                while ($true) {
                    $bytesRead = $downloadStream.Read($buffer, 0, $buffer.Length)

                    if ($bytesRead -eq 0) {
                        break
                    }

                    $fileStream.Write($buffer, 0, $bytesRead)
                    $totalRead += $bytesRead

                    $now = [DateTime]::Now
                    if (($now - $lastUpdate) -gt $updateInterval) {
                        $percent = [int](($totalRead / $totalBytes) * 100)
                        $mbDownloaded = [math]::Round($totalRead / 1MB, 1)

                        $progressBar.Value = $percent
                        Set-Status "Downloading: $percent% - $mbDownloaded MB / $totalMB MB"

                        [System.Windows.Forms.Application]::DoEvents()
                        $lastUpdate = $now
                    }
                }

                $fileStream.Close()
                $downloadStream.Close()
                $response.Dispose()
                $httpClient.Dispose()

                $progressBar.Value = 100
                Set-Status "Download complete!"
                Start-Sleep -Milliseconds 500
                $progressBar.Value = 0
                $statusLabel.Text = ""

                $fileInfo = Get-Item $Destination
                $fileSizeGB = [math]::Round($fileInfo.Length / 1GB, 2)
                Log-Message "Downloaded file size: $fileSizeGB GB"

                if ($fileInfo.Length -lt 2GB) {
                    Log-Message "File size too small, download may be corrupted" -Error
                    Remove-Item $Destination -Force
                    continue
                }

                if (-not (Verify-ISOChecksum -FilePath $Destination)) {
                    Log-Message "Checksum verification failed, trying next mirror..." -Error
                    continue
                }

                return $true
            } else {
                throw "HTTP Error: $($response.StatusCode)"
            }
        }
        catch {
            Log-Message "Download failed: $_" -Error

            if (Test-Path $Destination) {
                try {
                    Remove-Item $Destination -Force -ErrorAction SilentlyContinue
                    Log-Message "Removed incomplete download"
                } catch {}
            }

            if ($i -lt $mirrors.Count - 1) {
                Log-Message "Trying next mirror..."
            }
        }
    }

    # All mirrors failed
    Log-Message "All automatic download attempts failed" -Error

    $response = [System.Windows.Forms.MessageBox]::Show(
        "Automatic download failed. Would you like to:`n`n" +
        "- Download manually from your browser?`n" +
        "- Place the file at: $Destination`n" +
        "- Then run the installer again`n`n" +
        "Click Yes to open the $isoName download page, No to cancel",
        "Download Failed",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Information
    )

    if ($response -eq [System.Windows.Forms.DialogResult]::Yes) {
        Start-Process $distro.DownloadPage
        Log-Message $distro.DownloadMsg
        Log-Message $Destination
        Log-Message "Then run the installer again"
    }

    return $false
}

# ============================================================
# rEFInd DOWNLOAD AND INSTALL
# ============================================================
function Download-Refind {
    $dest = Join-Path $env:TEMP $script:RefindFilename
    if (Test-Path $dest) {
        Log-Message "Found cached rEFInd: $dest"
        return $dest
    }
    Log-Message "Downloading rEFInd boot manager..."
    Set-Status "Downloading rEFInd..."
    try {
        Add-Type -AssemblyName System.Net.Http
        $handler = New-Object System.Net.Http.HttpClientHandler
        $handler.AllowAutoRedirect = $true
        $httpClient = New-Object System.Net.Http.HttpClient($handler)
        $httpClient.Timeout = [TimeSpan]::FromMinutes(10)
        $httpClient.DefaultRequestHeaders.UserAgent.ParseAdd("windows-installer/1.0")

        $response = $httpClient.GetAsync(
            $script:RefindUrl,
            [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead
        ).Result

        if ($response.IsSuccessStatusCode) {
            $totalBytes = $response.Content.Headers.ContentLength
            $fileStream = [System.IO.File]::Create($dest)
            $downloadStream = $response.Content.ReadAsStreamAsync().Result
            $buffer = New-Object byte[] 81920
            $totalRead = [int64]0
            $lastUpdate = [DateTime]::Now

            while ($true) {
                $bytesRead = $downloadStream.Read($buffer, 0, $buffer.Length)
                if ($bytesRead -eq 0) { break }
                $fileStream.Write($buffer, 0, $bytesRead)
                $totalRead += $bytesRead
                $now = [DateTime]::Now
                if (($now - $lastUpdate).TotalMilliseconds -gt 500) {
                    if ($totalBytes -gt 0) {
                        $percent = [int](($totalRead / $totalBytes) * 100)
                        Set-Status "Downloading rEFInd... $percent%"
                    }
                    [System.Windows.Forms.Application]::DoEvents()
                    $lastUpdate = $now
                }
            }

            $fileStream.Close()
            $downloadStream.Close()
            $response.Dispose()
            $httpClient.Dispose()

            $sizeMB = [math]::Round((Get-Item $dest).Length / 1MB, 1)
            Log-Message "rEFInd downloaded: $sizeMB MB"
            Set-Status ""
            return $dest
        } else {
            throw "HTTP Error: $($response.StatusCode)"
        }
    }
    catch {
        Log-Message "rEFInd download failed: $_" -Error
        if (Test-Path $dest) { Remove-Item $dest -Force }
        return $null
    }
}

function Install-Refind {
    param(
        [string]$RefindDriveLetter,
        [string]$BootDriveLetter = "",
        [string]$BootDrivePath = "",
        [string]$DistroLabel
    )

    Log-Message ""
    Log-Message "== Installing rEFInd boot manager =="

    $refindZip = Download-Refind
    if (-not $refindZip) {
        Log-Message "Cannot install rEFInd without the download." -Error
        return $false
    }

    # Extract rEFInd
    Log-Message "Extracting rEFInd..."
    Set-Status "Extracting rEFInd..."
    $extractDir = Join-Path $env:TEMP "refind_extract"
    if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force }

    try {
        Expand-Archive -Path $refindZip -DestinationPath $extractDir -Force
    }
    catch {
        Log-Message "Failed to extract rEFInd: $_" -Error
        return $false
    }

    $refindSrc = Join-Path $extractDir "refind-bin-0.14.2\refind"
    $refindDrive = "${RefindDriveLetter}:"
    $efiBoot = Join-Path $refindDrive "EFI\BOOT"
    New-Item -Path $efiBoot -ItemType Directory -Force | Out-Null

    Log-Message "Copying rEFInd files..."
    Set-Status "Installing rEFInd..."

    # Copy refind_x64.efi as default UEFI loader
    $srcEfi = Join-Path $refindSrc "refind_x64.efi"
    if (Test-Path $srcEfi) {
        Copy-Item $srcEfi (Join-Path $efiBoot "BOOTx64.EFI") -Force
        Log-Message "  Copied refind_x64.efi as BOOTx64.EFI"
    } else {
        Log-Message "refind_x64.efi not found in extracted archive!" -Error
        return $false
    }

    # Copy filesystem drivers (ext4 needed to read LINUX_LIVE if ext4)
    $driversDir = Join-Path $efiBoot "drivers_x64"
    New-Item -Path $driversDir -ItemType Directory -Force | Out-Null
    $driversSrc = Join-Path $refindSrc "drivers_x64"
    foreach ($drv in @("ext4_x64.efi", "ext2_x64.efi")) {
        $src = Join-Path $driversSrc $drv
        if (Test-Path $src) {
            Copy-Item $src $driversDir -Force
            Log-Message "  Copied driver: $drv"
        }
    }

    # Copy icons
    $iconsSrc = Join-Path $refindSrc "icons"
    if (Test-Path $iconsSrc) {
        $iconsDir = Join-Path $efiBoot "icons"
        New-Item -Path $iconsDir -ItemType Directory -Force | Out-Null
        robocopy $iconsSrc $iconsDir /E /R:2 /W:2 /NP /NFL /NDL | Out-Null
        Log-Message "  Copied rEFInd icons."
    }

    # Detect boot layout on LINUX_LIVE partition
    $bootDrive = if ($BootDrivePath) { $BootDrivePath } else { "${BootDriveLetter}:" }
    $hasPxeboot = Test-Path (Join-Path $bootDrive "images\pxeboot\vmlinuz")
    $hasCasper = Test-Path (Join-Path $bootDrive "casper\vmlinuz")
    $hasLive = Test-Path (Join-Path $bootDrive "live\vmlinuz")

    # Extract kernel args from distro's grub.cfg
    $extraArgs = ""
    foreach ($cfgPath in @("EFI\BOOT\grub.cfg", "boot\grub2\grub.cfg", "boot\grub\grub.cfg")) {
        $full = Join-Path $bootDrive $cfgPath
        if (Test-Path $full) {
            try {
                $content = Get-Content $full -Raw -ErrorAction Stop
                foreach ($line in ($content -split "`n")) {
                    $s = $line.Trim()
                    if ($s -match "^(linux|linuxefi)\s") {
                        $parts = $s -split "\s+"
                        $args = @()
                        for ($i = 2; $i -lt $parts.Count; $i++) {
                            $p = $parts[$i]
                            if ($p -match "^root=") { continue }
                            if ($p -match "CDLABEL=" -or $p -match "LABEL=") {
                                $p = $p -replace "(CDLABEL=|LABEL=)\S+", '$1LINUX_LIVE'
                            }
                            $args += $p
                        }
                        $extraArgs = $args -join " "
                        break
                    }
                }
            } catch {}
            if ($extraArgs) { break }
        }
    }

    # Write refind.conf
    Log-Message "Writing rEFInd configuration..."
    $conf = "# rEFInd configuration - generated by ULLI`n"
    $conf += "timeout 10`n"
    $conf += "use_graphics_for linux`n"
    $conf += "scanfor internal,external,manual`n"
    $conf += "scan_all_linux_kernels false`n"
    $conf += "`n"

    if ($hasPxeboot) {
        if (-not $extraArgs) { $extraArgs = "rd.live.image rhgb quiet" }
        $conf += "menuentry `"$DistroLabel`" {`n"
        $conf += "  volume LINUX_LIVE`n"
        $conf += "  loader /images/pxeboot/vmlinuz`n"
        $conf += "  initrd /images/pxeboot/initrd.img`n"
        $conf += "  options `"root=live:LABEL=LINUX_LIVE $extraArgs`"`n"
        $conf += "}`n`n"
        $conf += "menuentry `"$DistroLabel (verbose)`" {`n"
        $conf += "  volume LINUX_LIVE`n"
        $conf += "  loader /images/pxeboot/vmlinuz`n"
        $conf += "  initrd /images/pxeboot/initrd.img`n"
        $conf += "  options `"root=live:LABEL=LINUX_LIVE rd.live.image`"`n"
        $conf += "}`n"
    }
    elseif ($hasCasper) {
        if (-not $extraArgs) { $extraArgs = "quiet splash" }
        $conf += "menuentry `"$DistroLabel`" {`n"
        $conf += "  volume LINUX_LIVE`n"
        $conf += "  loader /casper/vmlinuz`n"
        $conf += "  initrd /casper/initrd`n"
        $conf += "  options `"boot=casper $extraArgs`"`n"
        $conf += "}`n"
    }
    elseif ($hasLive) {
        if (-not $extraArgs) { $extraArgs = "boot=live components quiet splash" }
        $conf += "menuentry `"$DistroLabel`" {`n"
        $conf += "  volume LINUX_LIVE`n"
        $conf += "  loader /live/vmlinuz`n"
        $conf += "  initrd /live/initrd.img`n"
        $conf += "  options `"$extraArgs`"`n"
        $conf += "}`n"
    }
    else {
        $conf += "# Unknown layout - rEFInd will auto-scan.`n"
    }

    Set-Content -Path (Join-Path $efiBoot "refind.conf") -Value $conf -Encoding UTF8 -Force
    Log-Message "rEFInd configuration written."

    # Clean up extract dir
    if (Test-Path $extractDir) { Remove-Item $extractDir -Recurse -Force -ErrorAction SilentlyContinue }

    Log-Message "rEFInd installed successfully."
    Log-Message "  rEFInd partition: $refindDrive"
    return $true
}

function New-RefindPartition {
    param(
        [int]$DiskNumber,
        [int64]$AfterOffset = 0
    )

    Log-Message "Creating 100 MB rEFInd partition..."
    Set-Status "Creating rEFInd partition..."

    $refindSize = [int64]($script:RefindSizeMB * 1MB)
    $refindDriveLetter = $null

    # Align offset to 1 MB boundary
    if ($AfterOffset -gt 0) {
        $alignedOffset = [int64]([Math]::Ceiling($AfterOffset / 1MB)) * 1MB
    } else {
        $alignedOffset = 0
    }

    try {
        if ($alignedOffset -gt 0) {
            $refindPartition = New-Partition -DiskNumber $DiskNumber `
                -Offset $alignedOffset `
                -Size $refindSize `
                -AssignDriveLetter `
                -ErrorAction Stop
        } else {
            $refindPartition = New-Partition -DiskNumber $DiskNumber `
                -Size $refindSize `
                -AssignDriveLetter `
                -ErrorAction Stop
        }

        Start-Sleep -Seconds 2
        $refindDriveLetter = $refindPartition.DriveLetter

        if (-not $refindDriveLetter) {
            $refindPartition | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction SilentlyContinue | Out-Null
            Start-Sleep -Seconds 2
            $refindPartition = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $refindPartition.PartitionNumber
            $refindDriveLetter = $refindPartition.DriveLetter
        }

        if (-not $refindDriveLetter) {
            throw "Could not assign a drive letter to the rEFInd partition"
        }

        Format-Volume -DriveLetter $refindDriveLetter `
            -FileSystem FAT32 `
            -NewFileSystemLabel "REFIND" `
            -Confirm:$false `
            -ErrorAction Stop | Out-Null

        Log-Message "rEFInd partition created as ${refindDriveLetter}: (REFIND)"
        return $refindDriveLetter
    }
    catch {
        Log-Message "Failed to create rEFInd partition: $_" -Error

        # Fallback: try diskpart
        if ($alignedOffset -gt 0) {
            Log-Message "Trying diskpart method for rEFInd partition..."
            $offsetMB = [int64]([Math]::Floor($alignedOffset / 1MB))
            $sizeMB = $script:RefindSizeMB

            $diskpartScript = @"
select disk $DiskNumber
create partition primary offset=$offsetMB size=$sizeMB
assign
exit
"@
            $scriptPath = Join-Path $env:TEMP "create_refind_partition.txt"
            $diskpartScript | Out-File -FilePath $scriptPath -Encoding ASCII
            $result = & diskpart /s $scriptPath 2>&1
            Remove-Item $scriptPath -Force

            $resultString = $result -join "`n"
            if ($resultString -match "successfully created") {
                Start-Sleep -Seconds 3

                # Find the new partition
                $targetSize = [int64]($sizeMB * 1MB)
                $tolerance = [int64](10MB)
                $newParts = Get-Partition -DiskNumber $DiskNumber |
                    Where-Object { [Math]::Abs($_.Size - $targetSize) -lt $tolerance }
                $refPart = $newParts | Sort-Object Offset -Descending | Select-Object -First 1

                if ($refPart) {
                    $refindDriveLetter = $refPart.DriveLetter
                    if (-not $refindDriveLetter) {
                        $refPart | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction SilentlyContinue | Out-Null
                        Start-Sleep -Seconds 2
                        $refPart = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $refPart.PartitionNumber
                        $refindDriveLetter = $refPart.DriveLetter
                    }

                    if ($refindDriveLetter) {
                        Format-Volume -DriveLetter $refindDriveLetter `
                            -FileSystem FAT32 `
                            -NewFileSystemLabel "REFIND" `
                            -Confirm:$false `
                            -ErrorAction Stop | Out-Null
                        Log-Message "rEFInd partition created via diskpart as ${refindDriveLetter}: (REFIND)"
                        return $refindDriveLetter
                    }
                }
            }
        }

        Log-Message "All rEFInd partition creation methods failed" -Error
        return $null
    }
}

function Start-Installation {
    if ($script:IsRunning) {
        return
    }

    $distro = Get-SelectedDistro
    $distroName = $distro.Name

    # ========================================
    # SHOW DISK PLAN - user must approve
    # ========================================
    $planResult = Show-DiskPlan -DistroName $distroName

    if (-not $planResult.Approved) {
        Log-Message "Installation cancelled by user at disk plan review."
        Set-Status "Ready to install"
        return
    }

    $selectedStrategy = $planResult.Strategy
    $targetDiskNumber = $planResult.TargetDiskNumber
    $isOtherDrive = ($selectedStrategy -eq "other_drive" -or $selectedStrategy -eq "other_drive_shrink" -or $selectedStrategy -eq "wipe_disk")
    $otherDriveShrinkLetter = $planResult.ShrinkDriveLetter
    $otherDriveShrinkAmountGB = $planResult.ShrinkAmountGB
    $linuxSizeGB = $planResult.LinuxSizeGB
    $useRefind = $planResult.UseRefind
    $useExt4Boot = $planResult.UseExt4Boot
    $bootPartSizeGB = if ($useExt4Boot) { $script:MinPartitionSizeGBExt4 } else { $script:MinPartitionSizeGB }
    $bootPartFsType = if ($useExt4Boot) { "ext4" } else { "FAT32" }
    $refindGB = if ($useRefind) { 0.1 } else { 0 }
    $totalNeededGB = $linuxSizeGB + $bootPartSizeGB + $refindGB
    $refindNote = if ($useRefind) { ", rEFInd: yes" } else { "" }
    $ext4Note = if ($useExt4Boot) { ", ext4 boot: yes" } else { "" }
    $script:WslMountInfo = $null  # track WSL mount for cleanup
    Log-Message "Disk plan approved. Strategy: $selectedStrategy, Target disk: $targetDiskNumber, Linux size: $linuxSizeGB GB$refindNote$ext4Note"

    # Validate WSL availability if ext4 boot is selected -- auto-install if missing
    if ($useExt4Boot) {
        Log-Message "Checking WSL availability for ext4 boot partition..."
        if (-not (Test-WslAvailable)) {
            # Check if Virtual Machine Platform is enabled (always a Windows Optional Feature, reliable check)
            $vmpEnabled = $false
            try {
                $vmpFeature = Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -ErrorAction Stop
                $vmpEnabled = ($vmpFeature.State -eq "Enabled")
                Log-Message "Virtual Machine Platform state: $($vmpFeature.State)"
            } catch {
                Log-Message "Could not check VMP feature state: $_"
            }

            if ($vmpEnabled) {
                # VMP is enabled -- just need to install a distro (no reboot needed)
                Log-Message "WSL features are enabled. Installing Ubuntu distribution..."
                if (-not (Install-WslDistro)) {
                    [System.Windows.Forms.MessageBox]::Show(
                        "WSL2 could not install the Ubuntu distribution.`n`n" +
                        "This may mean hardware virtualization is not working:`n" +
                        "  - In BIOS/UEFI: enable VT-x (Intel) or AMD-V`n" +
                        "  - In a VM: enable nested virtualization and fully power off/restart`n`n" +
                        "You can retry, or uncheck 'ext4 boot partition' to use FAT32 instead.",
                        "WSL2 Not Available",
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    )
                    Set-Status "Ready to install"
                    return
                }
            } else {
                # VMP not enabled -- need to enable features, then reboot
                $installWsl = [System.Windows.Forms.MessageBox]::Show(
                    "WSL (Windows Subsystem for Linux) is required to create ext4 partitions " +
                    "but the Virtual Machine Platform feature is not enabled.`n`n" +
                    "Would you like to enable it now?`n`n" +
                    "This will:`n" +
                    "  - Enable the WSL and Virtual Machine Platform features`n" +
                    "  - A system restart will be required`n" +
                    "  - After restart, re-run ULLI and Ubuntu will be installed automatically`n`n" +
                    "Note: Virtualization must be enabled in your BIOS/UEFI settings.",
                    "Install WSL?",
                    [System.Windows.Forms.MessageBoxButtons]::YesNo,
                    [System.Windows.Forms.MessageBoxIcon]::Question
                )
                if ($installWsl -ne [System.Windows.Forms.DialogResult]::Yes) {
                    Log-Message "Installation cancelled: WSL is required for ext4 boot." -Error
                    Set-Status "Ready to install"
                    return
                }

                Log-Message "Enabling WSL and Virtual Machine Platform features..."
                Set-Status "Enabling WSL features..."
                $form.Refresh()

                try {
                    $wslInstallOutput = & wsl --install --no-distribution 2>&1
                    $wslInstallExit = $LASTEXITCODE
                    foreach ($line in $wslInstallOutput) {
                        $cleanLine = ("$line" -replace "`0", "").Trim()
                        if ($cleanLine) { Log-Message "  WSL: $cleanLine" }
                    }

                    Log-Message "WSL feature installation completed."

                    if (Test-WslAvailable) {
                        Log-Message "WSL is now available (no reboot needed)."
                    } else {
                        Log-Message "A system restart is required for WSL features to activate."
                        $rebootNow = [System.Windows.Forms.MessageBox]::Show(
                            "WSL features have been enabled but require a system restart.`n`n" +
                            "After restart, re-run ULLI and select ext4 boot again.`n" +
                            "Ubuntu will be downloaded and installed automatically.`n`n" +
                            "The computer will restart after you click OK.",
                            "Restart Required",
                            [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                            [System.Windows.Forms.MessageBoxIcon]::Information
                        )
                        if ($rebootNow -eq [System.Windows.Forms.DialogResult]::OK) {
                            Log-Message "Restarting computer for WSL installation..."
                            Restart-Computer -Force
                        }
                        Set-Status "Ready to install"
                        return
                    }
                }
                catch {
                    Log-Message "Failed to install WSL: $_" -Error
                    [System.Windows.Forms.MessageBox]::Show(
                        "Failed to install WSL automatically.`n`n" +
                        "Error: $_`n`n" +
                        "Please install WSL manually by running:`n" +
                        "  wsl --install`n`n" +
                        "Then restart your computer and re-run ULLI.",
                        "WSL Installation Failed",
                        [System.Windows.Forms.MessageBoxButtons]::OK,
                        [System.Windows.Forms.MessageBoxIcon]::Error
                    )
                    Set-Status "Ready to install"
                    return
                }
            }
        } else {
            Log-Message "WSL is available."
        }
    }

    # Now lock the UI and proceed
    $script:IsRunning = $true
    Set-UILocked $true

    try {
        # Determine ISO path
        if ($customRadio.Checked) {
            if (-not $script:CustomIsoPath -or -not (Test-Path $script:CustomIsoPath)) {
                Log-Message "Error: Please select a valid ISO file!" -Error
                return
            }
            $script:IsoPath = $script:CustomIsoPath
            Log-Message "Using custom ISO: $script:IsoPath"
            $isoInfo = Get-Item $script:IsoPath
            Log-Message "ISO file size: $([math]::Round($isoInfo.Length / 1GB, 2)) GB"
        } else {
            $script:IsoPath = Join-Path $env:TEMP $distro.IsoFilename
            Log-Message "Selected distribution: $distroName"
        }

        # Check space (only if we're shrinking C:)
        if ($selectedStrategy -eq "shrink_all") {
            if ($script:CDriveInfo.FreeGB -lt ($totalNeededGB + 10)) {
                Log-Message "Error: Not enough free space on C: to shrink!" -Error
                Log-Message "Need: $($totalNeededGB + 10) GB free on C:" -Error
                Log-Message "Have: $($script:CDriveInfo.FreeGB) GB" -Error
                return
            }
        } elseif ($selectedStrategy -eq "use_free_boot") {
            if ($script:CDriveInfo.FreeGB -lt ($linuxSizeGB + 10)) {
                Log-Message "Error: Not enough free space on C: to shrink!" -Error
                Log-Message "Need: $($linuxSizeGB + 10) GB free on C:" -Error
                Log-Message "Have: $($script:CDriveInfo.FreeGB) GB" -Error
                return
            }
        } elseif ($selectedStrategy -eq "other_drive") {
            $otherDiskFreeGB = Get-DiskUnallocatedGB -DiskNumber $targetDiskNumber
            $minNeededFreeGB = $bootPartSizeGB + $refindGB + 1
            if ($otherDiskFreeGB -lt $minNeededFreeGB) {
                Log-Message "Error: Not enough unallocated space on Disk $targetDiskNumber!" -Error
                Log-Message "Need: $minNeededFreeGB GB, Have: $otherDiskFreeGB GB" -Error
                return
            }
        } elseif ($selectedStrategy -eq "other_drive_shrink") {
            if (-not $otherDriveShrinkLetter) {
                Log-Message "Error: No partition selected to shrink on Disk $targetDiskNumber!" -Error
                return
            }
            try {
                $shrinkVol = Get-Volume -DriveLetter $otherDriveShrinkLetter -ErrorAction Stop
                $shrinkFreeGB = [math]::Round($shrinkVol.SizeRemaining / 1GB, 2)
                if ($shrinkFreeGB -lt ($otherDriveShrinkAmountGB + 5)) {
                    Log-Message "Error: Not enough free space on ${otherDriveShrinkLetter}: to shrink!" -Error
                    Log-Message "Need: $($otherDriveShrinkAmountGB + 5) GB free, Have: $shrinkFreeGB GB" -Error
                    return
                }
            } catch {
                Log-Message "Error: Cannot access volume ${otherDriveShrinkLetter}: - $_" -Error
                return
            }
        }

        # Download ISO if needed
        if (-not $customRadio.Checked) {
            if (Test-Path $script:IsoPath) {
                Log-Message "Found existing ISO at: $script:IsoPath"

                try {
                    $fileInfo = Get-Item $script:IsoPath
                    $fileSizeGB = [math]::Round($fileInfo.Length / 1GB, 2)
                    Log-Message "Existing ISO size: $fileSizeGB GB"

                    if ($fileInfo.Length -lt 2GB) {
                        Log-Message "Existing ISO appears corrupted (too small)" -Error
                        Log-Message "Deleting corrupted file..." -Error
                        Remove-Item $script:IsoPath -Force

                        Set-Status "Re-downloading $distroName ISO..."
                        if (-not (Download-LinuxISO -Destination $script:IsoPath)) {
                            Log-Message "Failed to download $distroName ISO!" -Error
                            return
                        }
                    } else {
                        if (-not (Verify-ISOChecksum -FilePath $script:IsoPath)) {
                            Log-Message "Existing ISO failed checksum verification" -Error

                            Set-Status "Re-downloading $distroName ISO..."
                            if (-not (Download-LinuxISO -Destination $script:IsoPath)) {
                                Log-Message "Failed to download $distroName ISO!" -Error
                                return
                            }
                        } else {
                            if (-not $distro.IsHybrid) {
                                try {
                                    $testMount = Get-DiskImage -ImagePath $script:IsoPath -ErrorAction Stop
                                    Log-Message "ISO mount test passed"
                                }
                                catch {
                                    Log-Message "Existing ISO appears corrupted (mount test failed)" -Error
                                    Log-Message "Error: $_" -Error

                                    $response = [System.Windows.Forms.MessageBox]::Show(
                                        "The existing ISO file appears to be corrupted. Would you like to re-download it?",
                                        "Corrupted ISO",
                                        [System.Windows.Forms.MessageBoxButtons]::YesNo,
                                        [System.Windows.Forms.MessageBoxIcon]::Warning
                                    )

                                    if ($response -eq [System.Windows.Forms.DialogResult]::Yes) {
                                        Remove-Item $script:IsoPath -Force
                                        Set-Status "Re-downloading $distroName ISO..."
                                        if (-not (Download-LinuxISO -Destination $script:IsoPath)) {
                                            Log-Message "Failed to download $distroName ISO!" -Error
                                            return
                                        }
                                    } else {
                                        Log-Message "Installation cancelled by user" -Error
                                        return
                                    }
                                }
                            } else {
                                Log-Message "ISO mount test skipped ($($distro.Keyword) hybrid ISO format)"
                            }
                        }
                    }
                }
                catch {
                    Log-Message "Error checking existing ISO: $_" -Error
                    return
                }
            } else {
                Set-Status "Downloading $distroName ISO..."
                if (-not (Download-LinuxISO -Destination $script:IsoPath)) {
                    Log-Message "Failed to download $distroName ISO!" -Error
                    return
                }
            }
        }

        # ── Wipe-disk strategy (secondary drives only) ──────────────────────
        if ($selectedStrategy -eq "wipe_disk") {
            # ── power warning dialog ─────────────────────────────────
            $powerConfirm = [System.Windows.Forms.MessageBox]::Show(
                "Keep your computer plugged in!`n`n" +
                "A partition resize is about to begin. Power loss during this process " +
                "could corrupt your partition table.`n`n" +
                "Make sure your computer is connected to AC power before continuing.",
                "Power Requirement Warning",
                [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($powerConfirm -ne [System.Windows.Forms.DialogResult]::OK) {
                return
            }

            Log-Message ""
            Log-Message "== Strategy: wipe & reformat entire disk =="
            Log-Message "Target disk: Disk $targetDiskNumber"

            if ($targetDiskNumber -eq $script:CDriveInfo.DiskNumber) {
                Log-Message "REFUSING to wipe the disk containing Windows!" -Error
                return
            }

            Set-Status "Wiping disk $targetDiskNumber..."
            Log-Message "Clearing all data from Disk $targetDiskNumber..."

            try {
                Clear-Disk -Number $targetDiskNumber -RemoveData -RemoveOEM -Confirm:$false -ErrorAction Stop
                Log-Message "Disk cleared successfully."
            }
            catch {
                Log-Message "Clear-Disk failed: $_" -Error
                Log-Message "Trying diskpart fallback..."

                $diskpartScript = @"
select disk $targetDiskNumber
clean
convert gpt
exit
"@
                $scriptPath = Join-Path $env:TEMP "wipe_disk.txt"
                $diskpartScript | Out-File -FilePath $scriptPath -Encoding ASCII
                $result = diskpart /s $scriptPath
                Remove-Item $scriptPath -Force

                $resultString = $result -join "`n"
                if ($resultString -notmatch "succeeded|successfully") {
                    Log-Message "Diskpart wipe also failed!" -Error
                    Log-Message $resultString -Error
                    return
                }
                Log-Message "Disk wiped via diskpart."
            }

            Start-Sleep -Seconds 2

            try {
                $diskStatus = Get-Disk -Number $targetDiskNumber
                if ($diskStatus.PartitionStyle -ne "GPT") {
                    Initialize-Disk -Number $targetDiskNumber -PartitionStyle GPT -ErrorAction Stop
                    Log-Message "Disk initialized as GPT."
                }
            } catch {
                Log-Message "Note: GPT initialization: $_"
            }

            Start-Sleep -Seconds 2

            # Create boot partition
            Log-Message "Creating $bootPartSizeGB GB boot partition..."
            Set-Status "Creating boot partition..."
            try {
                $bootPartition = New-Partition -DiskNumber $targetDiskNumber `
                    -Size ([int64]($bootPartSizeGB * 1GB)) `
                    -AssignDriveLetter `
                    -ErrorAction Stop

                Start-Sleep -Seconds 2
                $driveLetter = $bootPartition.DriveLetter
                $bootPartNumber = $bootPartition.PartitionNumber

                if (-not $driveLetter) {
                    $bootPartition | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 2
                    $bootPartition = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber
                    $driveLetter = $bootPartition.DriveLetter
                }

                if ($useExt4Boot) {
                    # Format as ext4 via WSL
                    if (-not (Format-PartitionExt4Wsl -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber -Label "LINUX_LIVE")) {
                        throw "Failed to format boot partition as ext4 via WSL"
                    }

                    # Mount ext4 via WSL and set NewDrive to UNC path
                    $script:WslMountInfo = Mount-Ext4PartitionWsl -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber
                    if (-not $script:WslMountInfo) {
                        throw "Failed to mount ext4 boot partition via WSL"
                    }
                    $script:NewDrive = $script:WslMountInfo.WinPath
                    $script:VolumeLabel = "LINUX_LIVE"
                    Log-Message "Boot partition created as ext4 (LINUX_LIVE), accessible at $($script:NewDrive)"
                } else {
                    if (-not $driveLetter) {
                        throw "Could not assign a drive letter to the boot partition"
                    }

                    Format-Volume -DriveLetter $driveLetter `
                        -FileSystem FAT32 `
                        -NewFileSystemLabel "LINUX_LIVE" `
                        -Confirm:$false `
                        -ErrorAction Stop

                    Log-Message "Boot partition created as ${driveLetter}: (LINUX_LIVE)"
                    $script:NewDrive = "${driveLetter}:"
                    $script:VolumeLabel = "LINUX_LIVE"
                }
            }
            catch {
                Log-Message "Failed to create boot partition: $_" -Error
                return
            }

            # Create rEFInd partition if enabled (wipe_disk)
            if ($useRefind) {
                Start-Sleep -Seconds 2
                if ($useExt4Boot) {
                    $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber
                } else {
                    $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber |
                        Where-Object { $_.DriveLetter -eq $driveLetter } | Select-Object -First 1
                }
                $refindAfterOffset = $bootPartInfo.Offset + $bootPartInfo.Size
                $script:RefindDriveLetter = New-RefindPartition -DiskNumber $targetDiskNumber -AfterOffset $refindAfterOffset
                if (-not $script:RefindDriveLetter) {
                    Log-Message "Warning: rEFInd partition creation failed. Continuing without rEFInd." -Error
                    $useRefind = $false
                }
            }

            Start-Sleep -Seconds 2
            $diskAfter = Get-Disk -Number $targetDiskNumber
            $partsAfter = Get-Partition -DiskNumber $targetDiskNumber | Sort-Object Offset
            $usedBytes = [int64]0
            foreach ($p in $partsAfter) { $usedBytes += $p.Size }
            $unallocGB = [math]::Round(($diskAfter.Size - $usedBytes) / 1GB, 1)

            Log-Message ""
            Log-Message "Disk $targetDiskNumber wiped and reformatted successfully:"
            Log-Message "  Partition 1: LINUX_LIVE ($bootPartSizeGB GB $bootPartFsType)"
            if ($useRefind -and $script:RefindDriveLetter) {
                Log-Message "  Partition 2: REFIND ($($script:RefindSizeMB) MB, $($script:RefindDriveLetter):)"
            }
            Log-Message "  Unallocated: ~$unallocGB GB (for Linux installer)"
            Log-Message ""
        }
        # ── Shrink/free-space strategies ──────────────────────────────────────
        elseif ($selectedStrategy -eq "other_drive_shrink") {
            # ── power warning dialog ────────────────────────────
            $powerConfirm = [System.Windows.Forms.MessageBox]::Show(
                "Keep your computer plugged in!`n`n" +
                "A partition resize is about to begin. Power loss during this process " +
                "could corrupt your partition table.`n`n" +
                "Make sure your computer is connected to AC power before continuing.",
                "Power Requirement Warning",
                [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($powerConfirm -ne [System.Windows.Forms.DialogResult]::OK) {
                return
            }

            Set-Status "Shrinking ${otherDriveShrinkLetter}: partition on Disk $targetDiskNumber..."
            Log-Message "Shrinking ${otherDriveShrinkLetter}: partition by $otherDriveShrinkAmountGB GB..."
            Log-Message "This will create space for Linux: $linuxSizeGB GB and boot partition: $bootPartSizeGB GB ($bootPartFsType)..."

            if (-not (Shrink-Partition -DriveLetter $otherDriveShrinkLetter -ShrinkAmountGB $otherDriveShrinkAmountGB)) {
                return
            }

            Start-Sleep -Seconds 5
        } elseif ($selectedStrategy -ne "use_free_all" -and -not $isOtherDrive) {
            # ── power warning dialog ────────────────────────────
            $powerConfirm = [System.Windows.Forms.MessageBox]::Show(
                "Keep your computer plugged in!`n`n" +
                "A partition resize is about to begin. Power loss during this process " +
                "could corrupt your partition table.`n`n" +
                "Make sure your computer is connected to AC power before continuing.",
                "Power Requirement Warning",
                [System.Windows.Forms.MessageBoxButtons]::OKCancel,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($powerConfirm -ne [System.Windows.Forms.DialogResult]::OK) {
                return
            }

            $shrinkAmountGB = if ($selectedStrategy -eq "use_free_boot") { $linuxSizeGB } else { $totalNeededGB }

            Set-Status "Shrinking C: partition..."
            Log-Message "Shrinking C: partition by $shrinkAmountGB GB..."

            if ($selectedStrategy -eq "shrink_all") {
                Log-Message "This will create space for Linux: $linuxSizeGB GB and boot partition: $bootPartSizeGB GB ($bootPartFsType)..."
            } else {
                Log-Message "This will create $linuxSizeGB GB of space for Linux installation..."
                Log-Message "The $bootPartSizeGB GB $bootPartFsType boot partition will use existing unallocated space."
            }

            if (-not (Shrink-Partition -DriveLetter 'C' -ShrinkAmountGB $shrinkAmountGB)) {
                return
            }

            Start-Sleep -Seconds 5
        } else {
            if ($isOtherDrive) {
                Log-Message "Skipping C: partition shrink - installing to a separate disk (Disk $targetDiskNumber)."
            } else {
                Log-Message "Skipping C: partition shrink - using existing unallocated space."
            }
        }

        # Create boot partition (skip for wipe_disk -- already created above)
        if ($selectedStrategy -ne "wipe_disk") {
        Set-Status "Creating boot partition..."
        Log-Message "Creating $bootPartSizeGB GB $bootPartFsType boot partition on Disk $targetDiskNumber..."

        try {
            Start-Sleep -Seconds 2
            $disk = Get-Disk -Number $targetDiskNumber
            $partitions = Get-Partition -DiskNumber $targetDiskNumber | Sort-Object Offset

            if (-not $isOtherDrive) {
                $cPartition = Get-Partition -DriveLetter C
                $cPartitionEnd = $cPartition.Offset + $cPartition.Size
                $anchorEnd = $cPartitionEnd
            } elseif ($selectedStrategy -eq "other_drive_shrink" -and $otherDriveShrinkLetter) {
                $shrunkPartition = Get-Partition -DriveLetter $otherDriveShrinkLetter
                $anchorEnd = $shrunkPartition.Offset + $shrunkPartition.Size
            } else {
                if ($partitions -and $partitions.Count -gt 0) {
                    $lastPart = $partitions | Sort-Object Offset | Select-Object -Last 1
                    $anchorEnd = $lastPart.Offset + $lastPart.Size
                } else {
                    $anchorEnd = [int64](1MB)
                }
            }

            # ── Scan ALL unallocated gaps on the disk ────────────────────────
            $gaps = @()
            $sortedParts = $partitions | Sort-Object Offset
            $prevEnd = [int64]0

            foreach ($part in $sortedParts) {
                $gapSize = $part.Offset - $prevEnd
                if ($gapSize -gt 1MB) {
                    $gaps += [PSCustomObject]@{
                        Start = $prevEnd
                        End   = $part.Offset
                        Size  = $gapSize
                    }
                }
                $prevEnd = $part.Offset + $part.Size
            }
            $trailingGap = $disk.Size - $prevEnd
            if ($trailingGap -gt 1MB) {
                $gaps += [PSCustomObject]@{
                    Start = $prevEnd
                    End   = $disk.Size
                    Size  = $trailingGap
                }
            }

            $bootPartitionSize = [int64]($bootPartSizeGB * 1GB)
            $alignmentSize = [int64](1MB)
            $refindReserve = if ($useRefind) { [int64]($script:RefindSizeMB * 1MB) } else { [int64]0 }
            $bufferSize = [int64](16MB) + $refindReserve
            $minGapRequired = $bootPartitionSize + $bufferSize + $alignmentSize

            Log-Message "Scanning disk for unallocated gaps..."
            foreach ($gap in $gaps) {
                $gapGB = [math]::Round($gap.Size / 1GB, 2)
                $gapStartGB = [math]::Round($gap.Start / 1GB, 2)
                Log-Message "  Gap at $gapStartGB GB: $gapGB GB"
            }

            $usableGaps = $gaps | Where-Object { $_.Size -ge $minGapRequired }

            if (-not $usableGaps) {
                throw "No unallocated gap large enough for the $bootPartSizeGB GB boot partition"
            }

            $anchorGap = $usableGaps | Where-Object {
                $_.Start -ge ($anchorEnd - 1MB) -and $_.Start -le ($anchorEnd + 1MB)
            } | Select-Object -First 1

            $chosenGap = if ($anchorGap) { $anchorGap }
                         else { $usableGaps | Sort-Object Size -Descending | Select-Object -First 1 }

            $chosenGapGB = [math]::Round($chosenGap.Size / 1GB, 2)
            $chosenStartGB = [math]::Round($chosenGap.Start / 1GB, 2)
            Log-Message "Selected gap for boot partition: $chosenGapGB GB starting at $chosenStartGB GB"

            $bootPartitionEndOffset = $chosenGap.End - $bufferSize
            $bootPartitionOffset = $bootPartitionEndOffset - $bootPartitionSize
            $bootPartitionOffset = [int64]([Math]::Floor($bootPartitionOffset / $alignmentSize)) * $alignmentSize

            if ($bootPartitionOffset -lt ($chosenGap.Start + $alignmentSize)) {
                throw "Selected gap ($chosenGapGB GB) is too small after alignment for the boot partition"
            }

            $linuxSpace = $bootPartitionOffset - $chosenGap.Start
            $linuxSpaceGB = [math]::Round($linuxSpace / 1GB, 2)

            Log-Message "Unallocated space starts at: $chosenStartGB GB"
            Log-Message "Boot partition will start at: $([math]::Round($bootPartitionOffset / 1GB, 2)) GB"
            Log-Message "Gap ends at: $([math]::Round($chosenGap.End / 1GB, 2)) GB"
            Log-Message "Linux will have $linuxSpaceGB GB of unallocated space"

            Log-Message "Creating boot partition..."

            $bootPartitionSize = [int64]($bootPartSizeGB * 1GB)
            $offsetMB = [int64]([Math]::Floor($bootPartitionOffset / 1MB))
            $sizeMB = [int64]($bootPartSizeGB * 1024)

            if ($offsetMB -lt 0 -or $bootPartitionOffset -gt $disk.Size) {
                throw "Invalid offset calculated: $offsetMB MB (from $bootPartitionOffset bytes)"
            }

            Log-Message "Attempting to create partition at offset: $([math]::Round($bootPartitionOffset / 1GB, 2)) GB - $offsetMB MB"

            $partitionCreated = $false
            $newPartition = $null

            try {
                Log-Message "Attempting PowerShell method with specific offset..."
                $newPartition = New-Partition -DiskNumber $targetDiskNumber `
                    -Offset $bootPartitionOffset `
                    -Size $bootPartitionSize `
                    -AssignDriveLetter `
                    -ErrorAction Stop

                $partitionCreated = $true
                $driveLetter = $newPartition.DriveLetter
                Log-Message "Success! Partition created using PowerShell method"
            }
            catch {
                Log-Message "PowerShell method failed: $_"
                Log-Message "Trying diskpart method..."

                $attempts = @(
                    @{Offset = $offsetMB; Description = "Calculated position"},
                    @{Offset = [int64]($offsetMB - 1024); Description = "1GB before calculated position"},
                    @{Offset = [int64]($offsetMB - 2048); Description = "2GB before calculated position"},
                    @{Offset = [int64]($offsetMB - 5120); Description = "5GB before calculated position"}
                )

                $attempts = $attempts | Where-Object { $_.Offset -gt 0 }

                foreach ($attempt in $attempts) {
                    Log-Message "Attempt: $($attempt.Description)"
                    Log-Message "Trying offset: $([math]::Round($attempt.Offset * 1MB / 1GB, 2)) GB"

                    $diskpartScript = @"
select disk $targetDiskNumber
create partition primary offset=$($attempt.Offset) size=$sizeMB
assign
exit
"@
                    $scriptPath = Join-Path $env:TEMP "create_boot_partition.txt"
                    $diskpartScript | Out-File -FilePath $scriptPath -Encoding ASCII

                    $result = & diskpart /s $scriptPath 2>&1
                    Remove-Item $scriptPath -Force

                    $resultString = $result -join "`n"

                    if ($resultString -match "successfully created" -or $resultString -match "DiskPart successfully created") {
                        Log-Message "Success! Boot partition created at offset $([math]::Round($attempt.Offset * 1MB / 1GB, 2)) GB"
                        $partitionCreated = $true
                        break
                    } else {
                        if ($resultString -match "not enough usable space") {
                            Log-Message "Not enough space at this offset, trying next position..."
                        } else {
                            Log-Message "Failed with error: $($resultString | Select-String -Pattern 'error' -SimpleMatch)"
                        }
                    }
                }
            }

            if (-not $partitionCreated -and -not $isOtherDrive) {
                Log-Message "Offset-based creation failed. Trying alternative approach..."

                $currentPartitions = Get-Partition -DiskNumber $targetDiskNumber | Sort-Object Offset
                $cPartition = $currentPartitions | Where-Object { $_.DriveLetter -eq 'C' }
                $cEndOffset = $cPartition.Offset + $cPartition.Size

                $recoveryPartition = $currentPartitions | Where-Object {
                    $_.Type -eq "Recovery" -or $_.GptType -match "de94bba4"
                } | Sort-Object Offset | Select-Object -First 1

                if ($recoveryPartition) {
                    $gapSize = $recoveryPartition.Offset - $cEndOffset
                    $gapSizeGB = [math]::Round($gapSize / 1GB, 2)
                    Log-Message "Gap between C: and Recovery: $gapSizeGB GB"

                    $fillerSize = [int64]($gapSize - ($bootPartSizeGB * 1GB) - (1GB))
                    $fillerSizeGB = [math]::Round($fillerSize / 1GB, 2)

                    if ($fillerSize -gt 0) {
                        Log-Message "Attempting workaround: Creating filler partition of $fillerSizeGB GB"

                        try {
                            $fillerPartition = New-Partition -DiskNumber $targetDiskNumber `
                                -Size $fillerSize `
                                -ErrorAction Stop

                            Log-Message "Filler partition created. Now creating boot partition..."

                            $bootPartition = New-Partition -DiskNumber $targetDiskNumber `
                                -Size ($bootPartSizeGB * 1GB) `
                                -AssignDriveLetter `
                                -ErrorAction Stop

                            Log-Message "Removing filler partition..."
                            Remove-Partition -DiskNumber $targetDiskNumber `
                                -PartitionNumber $fillerPartition.PartitionNumber `
                                -Confirm:$false `
                                -ErrorAction Stop

                            Log-Message "Filler partition removed. Boot partition should now be at end."
                            $partitionCreated = $true
                            $newPartition = $bootPartition
                            $driveLetter = $bootPartition.DriveLetter

                            if (-not $driveLetter) {
                                Start-Sleep -Seconds 3
                                $bootPartition = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartition.PartitionNumber
                                $driveLetter = $bootPartition.DriveLetter
                            }
                        }
                        catch {
                            Log-Message "Workaround failed: $_" -Error
                        }
                    }
                }
            }

            if (-not $partitionCreated) {
                Log-Message "All offset methods failed. Creating partition without specific offset..."
                try {
                    $newPartition = New-Partition -DiskNumber $targetDiskNumber `
                        -Size ($bootPartSizeGB * 1GB) `
                        -AssignDriveLetter `
                        -ErrorAction Stop

                    $driveLetter = $newPartition.DriveLetter
                    $partitionCreated = $true
                    Log-Message "Boot partition created using standard method"
                }
                catch {
                    throw "All partition creation methods failed: $_"
                }
            }

            if ($partitionCreated -and -not $driveLetter) {
                Start-Sleep -Seconds 3

                $targetSize = [int64]($bootPartSizeGB * 1GB)
                $tolerance = [int64](100MB)

                $newPartitions = Get-Partition -DiskNumber $targetDiskNumber |
                    Where-Object { [Math]::Abs($_.Size - $targetSize) -lt $tolerance }

                $bootPartition = $newPartitions | Sort-Object Offset -Descending | Select-Object -First 1

                if ($bootPartition) {
                    $driveLetter = $bootPartition.DriveLetter

                    if (-not $driveLetter) {
                        $bootPartition | Add-PartitionAccessPath -AssignDriveLetter
                        Start-Sleep -Seconds 2
                        $bootPartition = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartition.PartitionNumber
                        $driveLetter = $bootPartition.DriveLetter
                    }
                } else {
                    throw "Cannot find newly created boot partition"
                }
            }

            $volumeLabel = "LINUX_LIVE"

            # Get partition number for ext4 or drive letter fallback
            $bootPartNumber = if ($newPartition) { $newPartition.PartitionNumber }
                              elseif ($bootPartition) { $bootPartition.PartitionNumber }
                              else { $null }

            if ($useExt4Boot) {
                # Format as ext4 via WSL
                if (-not $bootPartNumber) {
                    throw "Cannot determine boot partition number for ext4 formatting"
                }
                if (-not (Format-PartitionExt4Wsl -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber -Label $volumeLabel)) {
                    throw "Failed to format boot partition as ext4 via WSL"
                }

                # Mount ext4 via WSL and set NewDrive to UNC path
                $script:WslMountInfo = Mount-Ext4PartitionWsl -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber
                if (-not $script:WslMountInfo) {
                    throw "Failed to mount ext4 boot partition via WSL"
                }
                $script:NewDrive = $script:WslMountInfo.WinPath
                $script:VolumeLabel = $volumeLabel
                Log-Message "Boot partition created as ext4 (LINUX_LIVE), accessible at $($script:NewDrive)"
            } else {
                if (-not $driveLetter) {
                    throw "Failed to get drive letter for boot partition"
                }

                Log-Message "Formatting boot partition as FAT32..."

                Format-Volume -DriveLetter $driveLetter `
                    -FileSystem FAT32 `
                    -NewFileSystemLabel $volumeLabel `
                    -Confirm:$false `
                    -ErrorAction Stop

                Log-Message "Boot partition created and assigned to ${driveLetter}:"
                $script:NewDrive = "${driveLetter}:"
                $script:VolumeLabel = $volumeLabel
            }

            Log-Message ""
            Log-Message "=== Final Disk Layout (Disk $targetDiskNumber) ==="
            $finalPartitions = Get-Partition -DiskNumber $targetDiskNumber | Sort-Object Offset

            $previousEnd = [int64]0
            foreach ($part in $finalPartitions) {
                $sizeGB = [math]::Round($part.Size / 1GB, 2)
                $offsetGB = [math]::Round($part.Offset / 1GB, 2)
                $endGB = [math]::Round(($part.Offset + $part.Size) / 1GB, 2)

                if ($part.Offset -gt ($previousEnd + 1MB)) {
                    $gapSize = [math]::Round(($part.Offset - $previousEnd) / 1GB, 2)
                    if ($gapSize -gt 0.1) {
                        Log-Message "[Unallocated: $gapSize GB]"
                    }
                }

                $label = if ($part.DriveLetter) { "Drive $($part.DriveLetter):" }
                        elseif ($part.Type -eq "Recovery" -or $part.GptType -match "de94bba4") { "(Recovery)" }
                        elseif ($part.IsSystem) { "(System)" }
                        else { "(No letter)" }

                Log-Message "Partition $($part.PartitionNumber): $label - Size: $sizeGB GB - Location: $offsetGB-$endGB GB"

                $previousEnd = [int64]($part.Offset + $part.Size)
            }

            if ($disk.Size -gt ($previousEnd + 1MB)) {
                $trailingGap = [math]::Round(($disk.Size - $previousEnd) / 1GB, 2)
                if ($trailingGap -gt 0.1) {
                    Log-Message "[Unallocated: $trailingGap GB]"
                }
            }

            Log-Message ""
            Log-Message "Boot partition successfully created!"

            # Create rEFInd partition if enabled (non-wipe strategies)
            if ($useRefind) {
                if ($useExt4Boot -and $bootPartNumber) {
                    $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartNumber -ErrorAction SilentlyContinue
                } else {
                    $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber |
                        Where-Object { $_.DriveLetter -eq $driveLetter } | Select-Object -First 1
                }
                if ($bootPartInfo) {
                    $refindAfterOffset = $bootPartInfo.Offset + $bootPartInfo.Size
                    $script:RefindDriveLetter = New-RefindPartition -DiskNumber $targetDiskNumber -AfterOffset $refindAfterOffset
                    if (-not $script:RefindDriveLetter) {
                        Log-Message "Warning: rEFInd partition creation failed. Continuing without rEFInd." -Error
                        $useRefind = $false
                    }
                } else {
                    Log-Message "Warning: Could not find boot partition to place rEFInd after." -Error
                    $useRefind = $false
                }
            }

            Log-Message "Linux can use the unallocated space for installation"

        }
        catch {
            Log-Message "Failed to create boot partition: $_" -Error
            return
        }
        } # end if ($selectedStrategy -ne "wipe_disk")

        # Mount ISO
        Set-Status "Mounting ISO..."
        Log-Message "Mounting ISO..."

        try {
            if (-not (Test-Path $script:IsoPath)) {
                Log-Message "ISO file not found at: $script:IsoPath" -Error
                return
            }

            $mountResult = Mount-DiskImage -ImagePath $script:IsoPath -StorageType ISO -PassThru -ErrorAction Stop
            Start-Sleep -Seconds 2

            $isoVolume = Get-Volume -DiskImage $mountResult -ErrorAction Stop | Select-Object -First 1

            if (-not $isoVolume) {
                Log-Message "Failed to get volume information from mounted ISO" -Error
                Dismount-DiskImage -ImagePath $script:IsoPath -ErrorAction SilentlyContinue
                return
            }

            $sourceDrive = "$($isoVolume.DriveLetter):"
            Log-Message "ISO mounted at $sourceDrive"

            if (-not $customRadio.Checked) {
                $validationFile = "$sourceDrive\$($distro.ValidationFile)"

                if (-not (Test-Path $validationFile)) {
                    Log-Message "Warning: ISO may not be a valid $distroName image (missing expected files)" -Error

                    $response = [System.Windows.Forms.MessageBox]::Show(
                        "The ISO doesn't appear to be a valid $distroName image. Continue anyway?",
                        "Invalid ISO",
                        [System.Windows.Forms.MessageBoxButtons]::YesNo,
                        [System.Windows.Forms.MessageBoxIcon]::Warning
                    )

                    if ($response -ne [System.Windows.Forms.DialogResult]::Yes) {
                        Dismount-DiskImage -ImagePath $script:IsoPath
                        return
                    }
                }
            } else {
                Log-Message "Custom ISO mounted. Skipping validation."
            }
        }
        catch {
            Log-Message "Failed to mount ISO: $_" -Error

            $response = [System.Windows.Forms.MessageBox]::Show(
                "Failed to mount the ISO file. It may be corrupted. Would you like to delete it and re-download?",
                "Mount Failed",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Error
            )

            if ($response -eq [System.Windows.Forms.DialogResult]::Yes -and -not $customRadio.Checked) {
                try {
                    Remove-Item $script:IsoPath -Force
                    Log-Message "Deleted corrupted ISO"

                    Set-Status "Re-downloading $distroName ISO..."
                    if (Download-LinuxISO -Destination $script:IsoPath) {
                        Start-Installation
                        return
                    }
                } catch {
                    Log-Message "Error handling corrupted ISO: $_" -Error
                }
            }
            return
        }

        # Copy files
        Set-Status "Copying files..."
        Log-Message "Copying $distroName files to $script:NewDrive..."
        Log-Message "This may take 10-20 minutes..."

        try {
            if ($useExt4Boot -and $script:WslMountInfo) {
                # Use WSL cp for ext4 (more reliable than robocopy through UNC)
                $wslMountPath = $script:WslMountInfo.WslPath
                $isoSourceLetter = $sourceDrive.TrimEnd(':').ToLower()
                Log-Message "Copying files via WSL to ext4 partition at $wslMountPath..."
                Set-Status "Copying files via WSL (this may take 10-20 minutes)..."
                $result = & wsl -u root bash -c "cp -a /mnt/$isoSourceLetter/* $wslMountPath/ 2>&1"
                if ($LASTEXITCODE -ne 0) {
                    Log-Message "WSL file copy failed: $result" -Error
                    return
                }
                Log-Message "Files copied successfully via WSL!"
            } else {
                # Standard robocopy for FAT32
                $robocopyArgs = @(
                    $sourceDrive,
                    $script:NewDrive,
                    "/E",
                    "/R:3",
                    "/W:5",
                    "/NP",
                    "/NFL",
                    "/NDL",
                    "/ETA"
                )

                $result = robocopy @robocopyArgs

                if ($LASTEXITCODE -ge 8) {
                    Log-Message "Failed to copy files! Exit code: $LASTEXITCODE" -Error
                    return
                }

                Log-Message "Files copied successfully!"

                Log-Message "Removing read-only attributes..."
                Set-Status "Removing read-only attributes..."
                try {
                    Get-ChildItem -Path $script:NewDrive -Recurse -Force -ErrorAction SilentlyContinue |
                        Where-Object { $_.Attributes -band [System.IO.FileAttributes]::ReadOnly } |
                        ForEach-Object {
                            $_.Attributes = $_.Attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)
                        }
                } catch {
                    Log-Message "Warning: Could not remove all read-only attributes: $_" -Error
                }
            }
        }
        catch {
            Log-Message "Error during file copy: $_" -Error
            return
        }
        finally {
            Dismount-DiskImage -ImagePath $script:IsoPath
        }

        # Fedora-specific: fix volume label in GRUB and isolinux configs
        if ($distro.Keyword -eq "Fedora") {
            Set-Status "Fixing Fedora boot labels..."
            Log-Message "Fixing Fedora volume label references in boot configs..."

            $fedoraLabel = $script:VolumeLabel

            $bootConfigFiles = @()
            $searchPaths = @(
                (Join-Path $script:NewDrive "EFI\BOOT\grub.cfg"),
                (Join-Path $script:NewDrive "EFI\BOOT\BOOT.conf"),
                (Join-Path $script:NewDrive "boot\grub2\grub.cfg"),
                (Join-Path $script:NewDrive "boot\grub\grub.cfg"),
                (Join-Path $script:NewDrive "isolinux\isolinux.cfg"),
                (Join-Path $script:NewDrive "isolinux\grub.conf"),
                (Join-Path $script:NewDrive "syslinux\syslinux.cfg")
            )

            foreach ($cfgPath in $searchPaths) {
                if (Test-Path $cfgPath) {
                    $bootConfigFiles += $cfgPath
                }
            }

            if ($bootConfigFiles.Count -eq 0) {
                Log-Message "Warning: No boot config files found to patch" -Error
            } else {
                $patchedCount = 0
                foreach ($cfgFile in $bootConfigFiles) {
                    try {
                        $content = Get-Content $cfgFile -Raw -ErrorAction Stop
                        $originalContent = $content

                        $content = $content -replace '(root=live:(?:CD)?LABEL=)([^\s\\]+)', "`$1$fedoraLabel"
                        $content = $content -replace '(set isolabel=)([^\s]+)', "`$1$fedoraLabel"
                        $content = $content -replace '(CDLABEL=)([^\s\\]+)', "`$1$fedoraLabel"

                        if ($content -ne $originalContent) {
                            Set-Content -Path $cfgFile -Value $content -Encoding UTF8 -Force
                            Log-Message "  Patched: $(Split-Path -Leaf $cfgFile)"
                            $patchedCount++
                        } else {
                            Log-Message "  No label references in: $(Split-Path -Leaf $cfgFile)"
                        }
                    }
                    catch {
                        Log-Message "  Warning: Could not patch $($cfgFile): $_" -Error
                    }
                }

                if ($patchedCount -gt 0) {
                    Log-Message "Patched $patchedCount boot config file(s) with label '$fedoraLabel'"
                } else {
                    Log-Message "Warning: No LABEL references found to patch. Fedora may not boot correctly." -Error
                    Log-Message "You may need to manually edit EFI\BOOT\grub.cfg and replace the LABEL= value with '$fedoraLabel'" -Error
                }
            }
        }

        # CachyOS/Arch-specific: fix archisolabel in GRUB, syslinux, and loader configs
        if ($distro.Keyword -eq "CachyOS") {
            Set-Status "Fixing CachyOS boot labels..."
            Log-Message "Fixing CachyOS volume label references in boot configs..."

            $cachyLabel = $script:VolumeLabel

            $bootConfigFiles = @()
            $searchPaths = @(
                (Join-Path $script:NewDrive "EFI\BOOT\grub.cfg"),
                (Join-Path $script:NewDrive "boot\grub\grub.cfg"),
                (Join-Path $script:NewDrive "syslinux\archiso_sys-linux.cfg"),
                (Join-Path $script:NewDrive "syslinux\archiso_pxe-linux.cfg"),
                (Join-Path $script:NewDrive "syslinux\archiso_sys.cfg"),
                (Join-Path $script:NewDrive "syslinux\archiso_pxe.cfg"),
                (Join-Path $script:NewDrive "syslinux\syslinux.cfg")
            )

            foreach ($cfgPath in $searchPaths) {
                if (Test-Path $cfgPath) {
                    $bootConfigFiles += $cfgPath
                }
            }

            # Also check systemd-boot loader entries
            $loaderDir = Join-Path $script:NewDrive "loader\entries"
            if (Test-Path $loaderDir) {
                $loaderConfFiles = Get-ChildItem -Path $loaderDir -Filter "*.conf" -ErrorAction SilentlyContinue
                foreach ($lf in $loaderConfFiles) {
                    $bootConfigFiles += $lf.FullName
                }
            }

            if ($bootConfigFiles.Count -eq 0) {
                Log-Message "Warning: No boot config files found to patch" -Error
            } else {
                $patchedCount = 0
                foreach ($cfgFile in $bootConfigFiles) {
                    try {
                        $content = Get-Content $cfgFile -Raw -ErrorAction Stop
                        $originalContent = $content

                        # Patch archisolabel= and archisosearchlabel= (kernel command line)
                        $content = $content -replace '(archiso(?:search)?label=)([^\s\\]+)', "`$1$cachyLabel"

                        # Patch archisodevice=/dev/disk/by-label/LABEL
                        $content = $content -replace '(archisodevice=/dev/disk/by-label/)([^\s\\]+)', "`$1$cachyLabel"

                        # Patch GRUB search commands with --label or --fs-label
                        $content = $content -replace "(search\s+[^\r\n]*?--(?:label|fs-label)\s+)(\S+)", "`$1$cachyLabel"

                        if ($content -ne $originalContent) {
                            Set-Content -Path $cfgFile -Value $content -Encoding UTF8 -Force
                            Log-Message "  Patched: $(Split-Path -Leaf $cfgFile)"
                            $patchedCount++
                        } else {
                            Log-Message "  No label references in: $(Split-Path -Leaf $cfgFile)"
                        }
                    }
                    catch {
                        Log-Message "  Warning: Could not patch $($cfgFile): $_" -Error
                    }
                }

                if ($patchedCount -gt 0) {
                    Log-Message "Patched $patchedCount boot config file(s) with label '$cachyLabel'"
                } else {
                    Log-Message "Warning: No archisolabel references found to patch. CachyOS may not boot correctly." -Error
                    Log-Message "You may need to manually edit the boot config files and replace archisolabel= with '$cachyLabel'" -Error
                }
            }
        }

        # Install rEFInd if enabled
        if ($useRefind -and $script:RefindDriveLetter) {
            if ($useExt4Boot) {
                $refindInstalled = Install-Refind `
                    -RefindDriveLetter $script:RefindDriveLetter `
                    -BootDrivePath $script:NewDrive `
                    -DistroLabel $distroName
            } else {
                $bootDriveLetter = $script:NewDrive.TrimEnd(':')
                $refindInstalled = Install-Refind `
                    -RefindDriveLetter $script:RefindDriveLetter `
                    -BootDriveLetter $bootDriveLetter `
                    -DistroLabel $distroName
            }
            if (-not $refindInstalled) {
                Log-Message "Warning: rEFInd installation failed. Falling back to direct boot." -Error
                $useRefind = $false
            }
        }

        # Create boot configuration
        Set-Status "Creating boot configuration..."
        Log-Message "Creating boot configuration..."

        $efiPath = $script:NewDrive + "\EFI\BOOT"
        if (-not (Test-Path $efiPath)) {
            New-Item -Path $efiPath -ItemType Directory -Force
        }

        # Install the bootloader into the Windows EFI System Partition (ESP) so
        # the firmware boots it from a real ESP. Many firmwares (e.g. Lenovo
        # IdeaPad/V-series with Insyde H2O) refuse to launch a boot entry that
        # points to an ordinary data partition such as the FAT32 live partition:
        # they skip it silently and fall through to Windows Boot Manager, even
        # though the entry is first in the boot order. Used for wipe_disk and,
        # when a boot entry will be created, for the shrink strategies too.
        # (Skipped when rEFInd handles booting.)
        $script:EspBootInstalled = $false
        $script:EspRemoveLetter = $false
        $needEspBoot = ($selectedStrategy -eq "wipe_disk") -or $autoRestartCheck.Checked
        if ($needEspBoot -and -not ($useRefind -and $script:RefindDriveLetter)) {
            try {
                Log-Message "Installing bootloader into Windows ESP..."
                Set-Status "Installing bootloader into Windows ESP..."

                $winEspPart = Get-Partition -DiskNumber $script:CDriveInfo.DiskNumber |
                    Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } |
                    Select-Object -First 1

                if (-not $winEspPart) {
                    throw "Could not find Windows EFI System Partition"
                }

                $winEspLetter = $winEspPart.DriveLetter
                if (-not $winEspLetter) {
                    $winEspPart | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction Stop
                    Start-Sleep -Seconds 2
                    $winEspPart = Get-Partition -DiskNumber $winEspPart.DiskNumber -PartitionNumber $winEspPart.PartitionNumber
                    $winEspLetter = $winEspPart.DriveLetter
                    if ($winEspLetter) {
                        # Remember to remove the letter again once boot config is done
                        $script:EspRemoveLetter = $true
                        $script:EspLetter = $winEspLetter
                        $script:EspPartition = $winEspPart
                    }
                }

                if (-not $winEspLetter) {
                    throw "Could not assign drive letter to Windows ESP"
                }

                $winEspDrive = "${winEspLetter}:"
                Log-Message "Windows ESP mounted at $winEspDrive"

                $safeName = ($distroName -replace '[^a-zA-Z0-9]', '').Trim()
                if (-not $safeName -or $safeName -in @("Microsoft", "Boot")) { $safeName = "ULLI$safeName" }
                $script:EspDistroDir = "\EFI\$safeName"
                $distroEspDir = "$winEspDrive$($script:EspDistroDir)"

                $sourceEfi = $script:NewDrive + "\EFI\BOOT"
                if (-not (Test-Path $sourceEfi)) {
                    throw "No EFI\BOOT directory found on $($script:NewDrive)"
                }
                $grubSources = @("boot\grub", "boot\grub2") |
                    ForEach-Object { Join-Path $script:NewDrive $_ } |
                    Where-Object { Test-Path $_ }

                # Remove leftovers from a previous ULLI run so stale files/configs aren't reused
                if (Test-Path $distroEspDir) {
                    Log-Message "Removing previous $($script:EspDistroDir) from ESP"
                    Remove-Item -Path $distroEspDir -Recurse -Force -ErrorAction Stop
                }

                # Make sure the ESP has room (keep headroom for Windows updates)
                $neededBytes = (Get-ChildItem -Path (@($sourceEfi) + @($grubSources)) -Recurse -File -ErrorAction SilentlyContinue |
                    Measure-Object -Property Length -Sum).Sum
                $espFree = (Get-Volume -DriveLetter $winEspLetter -ErrorAction Stop).SizeRemaining
                $headroom = 30MB
                if (($neededBytes + $headroom) -gt $espFree) {
                    throw ("Not enough free space in ESP (need {0:N1} MB + {1} MB headroom, have {2:N1} MB)" -f ($neededBytes / 1MB), ($headroom / 1MB), ($espFree / 1MB))
                }

                New-Item -Path $distroEspDir -ItemType Directory -Force | Out-Null
                robocopy $sourceEfi $distroEspDir /E /R:2 /W:2 /NP /NFL /NDL | Out-Null
                if ($LASTEXITCODE -ge 8) {
                    throw "robocopy failed copying EFI\BOOT to ESP (exit code $LASTEXITCODE)"
                }
                Log-Message "EFI\BOOT directory copied to $distroEspDir"

                # shim named BOOTx64.EFI hands off to fbx64.efi (fallback) when it
                # sits next to it; that only makes sense in \EFI\BOOT, so drop it.
                Remove-Item -Path "$distroEspDir\fbx64.efi" -Force -ErrorAction SilentlyContinue

                foreach ($srcGrub in $grubSources) {
                    $grubDir = $srcGrub.Substring($script:NewDrive.Length).TrimStart('\')
                    $dstGrub = Join-Path $distroEspDir $grubDir
                    New-Item -Path $dstGrub -ItemType Directory -Force | Out-Null
                    robocopy $srcGrub $dstGrub /E /R:2 /W:2 /NP /NFL /NDL | Out-Null
                    if ($LASTEXITCODE -ge 8) {
                        throw "robocopy failed copying $grubDir to ESP (exit code $LASTEXITCODE)"
                    }
                    Log-Message "Copied $grubDir to ESP"
                }

                $liveLabel = $script:VolumeLabel
                Log-Message "Patching boot configs in ESP to use label '$liveLabel'..."

                $cfgFiles = Get-ChildItem -Path $distroEspDir -Recurse -Include "*.cfg","*.conf" -ErrorAction SilentlyContinue
                $patchedCount = 0
                foreach ($cfgFile in $cfgFiles) {
                    try {
                        $content = Get-Content $cfgFile.FullName -Raw -ErrorAction Stop
                        $original = $content

                        $content = $content -replace "(search\s+[^`n]*(?:--label|-l)\s+')[^']+(')", "`$1$liveLabel`$2"
                        $content = $content -replace '(search\s+[^\n]*(?:--label|-l)\s+")([^"]+)(")', "`$1$liveLabel`$3"
                        $content = $content -replace "(search\s+[^`n]*(?:--label|-l)\s+)(\S+)(\s)", "`$1$liveLabel`$3"

                        $content = $content -replace '(root=live:(?:CD)?LABEL=)([^\s\\]+)', "`$1$liveLabel"
                        $content = $content -replace '(set isolabel=)([^\s]+)', "`$1$liveLabel"
                        $content = $content -replace '(CDLABEL=)([^\s\\]+)', "`$1$liveLabel"

                        $content = $content -replace '(LABEL=)([^\s\\]+)', "`$1$liveLabel"

                        if ($content -ne $original) {
                            Set-Content -Path $cfgFile.FullName -Value $content -Encoding UTF8 -Force
                            $patchedCount++
                        }
                    } catch {
                        Log-Message "  Warning: Could not patch $($cfgFile.Name): $_" -Error
                    }
                }
                Log-Message "Patched $patchedCount config file(s) in ESP"

                $script:EspEfiName = "BOOTx64.EFI"
                foreach ($candidate in @("shimx64.efi", "BOOTx64.EFI", "grubx64.efi")) {
                    if (Test-Path "$distroEspDir\$candidate") {
                        $script:EspEfiName = $candidate
                        break
                    }
                }
                Log-Message "Boot binary: $($script:EspEfiName)"

                $script:EspDrive = $winEspDrive
                $script:EspBootInstalled = $true

                Log-Message "Bootloader installed to Windows ESP at $($script:EspDistroDir)"
            } catch {
                Log-Message "Failed to install bootloader to Windows ESP: $_" -Error
                Log-Message "Falling back to booting directly from the $($script:NewDrive) partition (may not work on all firmware)" -Error
            }
        }

        if ($autoRestartCheck.Checked) {
            Log-Message "Configuring UEFI boot priority..."
            Set-Status "Configuring UEFI boot priority..."

            try {
                if ($useRefind -and $script:RefindDriveLetter) {
                    # rEFInd boot entry - point to the rEFInd partition
                    Log-Message "Creating UEFI boot entry for rEFInd..."
                    Remove-StaleBootEntries -Description "rEFInd - ULLI"
                    $refindDrive = "$($script:RefindDriveLetter):"
                    $bootCreated = New-UefiBootEntry -DistroName "rEFInd - ULLI" `
                        -DevicePartition $refindDrive -EfiPath "\EFI\BOOT\BOOTx64.EFI"

                    if ($bootCreated) {
                        Log-Message "rEFInd UEFI boot entry created and set as default!"
                    } else {
                        Log-Message "Could not create rEFInd boot entry automatically" -Error
                        Log-Message "You will need to select 'rEFInd - ULLI' manually in UEFI/BIOS boot menu" -Error
                    }
                } else {
                    # Standard boot entry (no rEFInd).
                    # Always create a fresh entry. Re-using an existing entry by
                    # keyword (or the generic "UEFI OS" entry, which usually points
                    # at \EFI\BOOT\BOOTX64.EFI on the Windows ESP = Windows itself)
                    # left Windows booting, or a stale entry from an earlier run
                    # pointing at a partition that no longer has the bootloader.
                    Remove-StaleBootEntries -Description $distroName

                    $bootCreated = $false
                    if ($script:EspBootInstalled) {
                        $espEfiPath = "$($script:EspDistroDir)\$($script:EspEfiName)"
                        Log-Message "Creating firmware boot entry on Windows ESP: $espEfiPath"
                        $bootCreated = New-UefiBootEntry -DistroName $distroName `
                            -DevicePartition $script:EspDrive -EfiPath $espEfiPath
                    }

                    if (-not $bootCreated) {
                        $bootDeviceDrive = $script:NewDrive
                        Log-Message "Creating firmware boot entry on partition: $bootDeviceDrive"
                        $bootCreated = New-UefiBootEntry -DistroName $distroName `
                            -DevicePartition $bootDeviceDrive -EfiPath "\EFI\BOOT\BOOTx64.EFI"
                    }

                    if (-not $bootCreated) {
                        Log-Message "Could not create UEFI boot entry automatically" -Error
                        Log-Message "You will need to set boot priority manually in UEFI/BIOS settings" -Error
                        Log-Message "Or use the one-time boot menu (usually F12) to select the $distroName partition" -Error
                    }
                }
            }
            catch {
                Log-Message "Error configuring UEFI boot: $_" -Error
                Log-Message "You may need to set boot priority manually in UEFI/BIOS settings" -Error
            }
        }

        # Clean up the ESP drive letter if we assigned it
        if ($script:EspRemoveLetter -and $script:EspLetter) {
            $script:EspPartition | Remove-PartitionAccessPath -AccessPath "$($script:EspLetter):\" -ErrorAction SilentlyContinue
            $script:EspRemoveLetter = $false
        }

        # Success
        Log-Message "====================================="
        Log-Message "Installation Complete!"
        Log-Message "====================================="
        Log-Message "$distroName boot partition created ($bootPartFsType) at $script:NewDrive"
        if ($customRadio.Checked) {
            Log-Message "ISO used: $(Split-Path -Leaf $script:CustomIsoPath)"
        }
        Log-Message ""
        Log-Message "*** DISK LAYOUT ***"
        $finalPartitions = Get-Partition -DiskNumber $targetDiskNumber | Sort-Object Offset
        foreach ($part in $finalPartitions) {
            $sizeGB = [math]::Round($part.Size / 1GB, 2)
            $label = if ($part.DriveLetter) { "Drive $($part.DriveLetter)" }
                    elseif ($part.Type -eq "Recovery" -or $part.GptType -match "de94bba4") { "Recovery" }
                    elseif ($part.IsSystem) { "System" }
                    else { "No letter" }
            Log-Message "- ${label}: $sizeGB GB"
        }
        Log-Message ""
        Log-Message "The unallocated space is ready for $distroName installation."
        Log-Message "The installer will automatically detect and use this space."
        Log-Message ""

        if ($useRefind -and $script:RefindDriveLetter) {
            Log-Message ""
            Log-Message "rEFInd boot manager has been installed and set as the default UEFI boot entry."
            Log-Message ""
        }

        if ($autoRestartCheck.Checked) {
            Log-Message "*** AUTOMATIC RESTART ENABLED ***"
            Log-Message "UEFI boot priority has been configured."
            Log-Message "The system will restart in 30 seconds!"
            if ($useRefind -and $script:RefindDriveLetter) {
                Log-Message "After restart, rEFInd should appear automatically and show `"$distroName`"."
            } else {
                Log-Message "After restart, the system will boot into $distroName"
            }
            Log-Message ""
        } else {
            if ($useRefind -and $script:RefindDriveLetter) {
                Log-Message "To boot ${distroName}:"
                Log-Message "1. Restart your computer"
                Log-Message "2. rEFInd should appear automatically and show `"$distroName`""
                Log-Message "3. If rEFInd doesn't appear, enter UEFI/BIOS (F2/F10/F12/DEL)"
                Log-Message "   and select `"rEFInd - ULLI`" from the boot menu"
                Log-Message "4. Disable Secure Boot if needed"
            } else {
                Log-Message "To boot $distroName, use the UEFI boot menu:"
                Log-Message "1. Restart your computer"
                Log-Message "2. Press F2, F10, F12, DEL, or ESC during startup"
                Log-Message "3. Select the $distroName entry"
                Log-Message "4. Make sure Secure Boot is disabled"
            }
            Log-Message ""
        }

        Set-Status "Installation complete!"

        # Delete ISO if requested
        if ($deleteIsoCheck.Checked -and -not $customRadio.Checked) {
            try {
                Remove-Item $script:IsoPath -Force
                Log-Message "ISO file deleted."
            }
            catch {
                Log-Message "Could not delete ISO file."
            }
        }

        # Auto-restart if enabled
        if ($autoRestartCheck.Checked) {
            Log-Message ""
            Log-Message "Preparing for automatic restart..."

            $countdownForm = New-Object System.Windows.Forms.Form
            $countdownForm.Text = "System Restart"
            $countdownForm.Size = New-Object System.Drawing.Size(420, 210)
            $countdownForm.StartPosition = "CenterScreen"
            $countdownForm.FormBorderStyle = "FixedDialog"
            $countdownForm.MaximizeBox = $false
            $countdownForm.MinimizeBox = $false

            $countdownLabel = New-Object System.Windows.Forms.Label
            $countdownLabel.Text = "System will restart in 30 seconds...`n`nUEFI boot priority has been configured.`nThe system will boot directly into $distroName."
            $countdownLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10)
            $countdownLabel.Location = New-Object System.Drawing.Point(20, 20)
            $countdownLabel.Size = New-Object System.Drawing.Size(380, 90)
            $countdownLabel.TextAlign = "MiddleCenter"
            $countdownForm.Controls.Add($countdownLabel)

            $cancelButton = New-Object System.Windows.Forms.Button
            $cancelButton.Text = "Cancel Restart"
            $cancelButton.Font = New-Object System.Drawing.Font("Segoe UI", 10)
            $cancelButton.Location = New-Object System.Drawing.Point(135, 120)
            $cancelButton.Size = New-Object System.Drawing.Size(150, 35)
            $countdownForm.Controls.Add($cancelButton)

            $script:CancelRestart = $false
            $cancelButton.Add_Click({
                $script:CancelRestart = $true
                $countdownForm.Close()
            })

            $timer = New-Object System.Windows.Forms.Timer
            $timer.Interval = 1000
            $script:CountdownSeconds = 30

            $timer.Add_Tick({
                $script:CountdownSeconds--
                $countdownLabel.Text = "System will restart in $script:CountdownSeconds seconds...`n`nUEFI boot priority has been configured.`nThe system will boot directly into $distroName."

                if ($script:CountdownSeconds -le 0) {
                    $timer.Stop()
                    $countdownForm.Close()
                }
            })

            $timer.Start()
            $countdownForm.ShowDialog()
            $timer.Stop()

            if (-not $script:CancelRestart) {
                Log-Message "Restarting system..."
                Start-Sleep -Seconds 2
                Restart-Computer -Force
            } else {
                Log-Message "Restart cancelled by user"
                Log-Message "You can restart manually when ready"
            }
        }
    }
    catch {
        Log-Message "Installation error: $_" -Error
        Set-Status "Installation failed!"
    }
    finally {
        # Clean up WSL mount if ext4 boot was used
        if ($script:WslMountInfo) {
            Dismount-Ext4PartitionWsl -PhysDrive $script:WslMountInfo.PhysDrive
            $script:WslMountInfo = $null
        }
        $script:IsRunning = $false
        Set-UILocked $false
    }
}

# Event handlers
$startButton.Add_Click({
    Start-Installation
})

$exitButton.Add_Click({
    if ($script:IsRunning) {
        $result = [System.Windows.Forms.MessageBox]::Show(
            "Installation is in progress. Are you sure you want to exit?",
            "Confirm Exit",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )

        if ($result -eq [System.Windows.Forms.DialogResult]::Yes) {
            $form.Close()
        }
    } else {
        $form.Close()
    }
})

$customRadio.Add_CheckedChanged({
    if ($customRadio.Checked) {
        $customIsoTextbox.Enabled = $true
        $browseButton.Enabled = $true
        $distroCombo.Enabled = $false
    } else {
        $customIsoTextbox.Enabled = $false
        $browseButton.Enabled = $false
        $distroCombo.Enabled = $true
    }
})

# ext4 boot checkbox interlock with rEFInd
$ext4BootCheck.Add_CheckedChanged({
    if ($ext4BootCheck.Checked) {
        # ext4 requires rEFInd (UEFI can't read ext4 natively)
        if (-not $refindCheck.Checked) {
            $refindCheck.Checked = $true
        }
    }
})

$refindCheck.Add_CheckedChanged({
    # If rEFInd is unchecked, ext4 boot must also be unchecked
    if (-not $refindCheck.Checked -and $ext4BootCheck.Checked) {
        $ext4BootCheck.Checked = $false
    }
})

$browseButton.Add_Click({
    $openFileDialog = New-Object System.Windows.Forms.OpenFileDialog
    $openFileDialog.Title = "Select Linux ISO File"
    $openFileDialog.Filter = "ISO Files (*.iso)|*.iso|All Files (*.*)|*.*"
    $openFileDialog.FilterIndex = 1
    $openFileDialog.RestoreDirectory = $true

    if ($openFileDialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:CustomIsoPath = $openFileDialog.FileName
        $customIsoTextbox.Text = $script:CustomIsoPath

        $fileInfo = Get-Item $script:CustomIsoPath
        $fileSizeGB = [math]::Round($fileInfo.Length / 1GB, 2)
        Log-Message "Selected ISO: $(Split-Path -Leaf $script:CustomIsoPath)"
        Log-Message "File size: $fileSizeGB GB"
    }
})

# Initialize
Update-DiskInfo

# Show form
$form.ShowDialog() | Out-Null
