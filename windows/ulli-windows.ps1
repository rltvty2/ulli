# Linux Installer for Windows 11 UEFI Systems - Enhanced Edition with Auto-Restart
# PowerShell GUI Version - Fixed unit conversions for proper partition placement
# Run as Administrator: powershell -ExecutionPolicy Bypass -File linux_installer.ps1
# Installs Linux Mint 27 completely, or starts any live system from an ISO file you already have (Fedora, Ubuntu, Debian, CachyOS, ...)
# Optional rEFInd boot manager on a dedicated FAT32 partition with ext4 driver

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
$script:MinFreeLinuxGB = 1        # unallocated space that must remain next to the boot partition
$script:DirectMinLinuxGB = 20      # smallest partition for a system installed completely by ULLI
$script:MinLinuxSizeGB = 20
$script:RefindUrl = "https://sourceforge.net/projects/refind/files/0.14.2/refind-bin-0.14.2.zip/download"
$script:RefindFilename = "refind-bin-0.14.2.zip"
$script:RefindSizeMB = 100  # 100 MB FAT32 partition for rEFInd

# ─── Distro Data Table ────────────────────────────────────────────────────────
$script:Distros = [ordered]@{
    mint27 = @{
        Name          = "Linux Mint 27"
        RadioLabel    = 'Linux Mint 27 "Adrien" - full installation from ULLI (approx. 3.3 GB)'
        ExpectedSize  = "approximately 3.3 GB"
        Mirrors       = @(
            "https://mirrors.kernel.org/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso",
            "https://mirror.csclub.uwaterloo.ca/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso",
            "https://mirrors.seas.harvard.edu/linuxmint/stable/27/linuxmint-27-cinnamon-64bit.iso"
        )
        Checksum      = "ec7a7bf20016d2fcc571f3ab677a153086d190c2a956fd15d85e822f48aabbec"
        IsoFilename   = "linuxmint-27-cinnamon-64bit.iso"
        DownloadPage  = "https://linuxmint.com/download.php"
        DownloadMsg   = "Please download Linux Mint 27 Cinnamon (64-bit) and save it as:"
        Keyword       = "Mint"
        ValidationFile = "casper\vmlinuz"
        IsHybrid      = $false
        DirectInstall = $true
        ImagePartitionGB = 4
        Hostname      = "mint"
        BringInstaller = $true    # the original image: ULLI adds the unattended installer
    }
}

# No choice of its own, but installed completely when its image is chosen under "Use existing ISO file"
$script:CurcumaDistro = @{
    Name          = "CurcumaOS"
    DirectInstall = $true
    ImagePartitionGB = 3      # holds the image now, is the EFI partition later
    Hostname      = "curcuma"
}

# Erasing the Windows disk needs the installer and the image in memory
$script:MinMemoryGB = 6

# The signed boot loader (shim 15.8) in the images of Linux Mint 27 and CurcumaOS: who signed
# it, and its Authenticode SHA-256, which is what the firmware's lists of files contain
$script:StarterCA = "Microsoft Corporation UEFI CA 2011"
$script:StarterHash = "98a7fb4df6de7e9c57602d7599dc56d5c84685bf61862cdc4fbf8c58ae4367b5"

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
    $formH = [Math]::Min($scrH - 60, 645)
} else {
    $formW = 720
    $formH = 665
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
$subHeaderLabel.Text = "Linux Mint 27, or an ISO file you already have (Fedora, Ubuntu, Debian...)  |  No USB required"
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

# ─── Choice: Linux Mint 27 or an existing ISO file ────────────────────────────
$mintRadio = New-Object System.Windows.Forms.RadioButton
$mintRadio.Text = $script:Distros["mint27"].RadioLabel
$mintRadio.Font = $normalFont
$mintRadio.Location = New-Object System.Drawing.Point(10, 24)
$mintRadio.Size = New-Object System.Drawing.Size(650, 22)
$mintRadio.Checked = $true
$isoGroup.Controls.Add($mintRadio)

$customRadio = New-Object System.Windows.Forms.RadioButton
$customRadio.Text = "Use existing ISO file:"
$customRadio.Font = $normalFont
$customRadio.Location = New-Object System.Drawing.Point(10, 55)
$customRadio.Size = New-Object System.Drawing.Size(160, 22)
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

# Start button
$startButton = New-Object System.Windows.Forms.Button
$startButton.Text = "Start Installation"
$startButton.Font = $boldFont
$startButton.Location = New-Object System.Drawing.Point(390, 535)
$startButton.Size = New-Object System.Drawing.Size(140, 35)
$startButton.BackColor = [System.Drawing.Color]::FromArgb(135, 185, 74)
$startButton.ForeColor = [System.Drawing.Color]::White
$startButton.FlatStyle = "Flat"
$form.Controls.Add($startButton)

# Exit button
$exitButton = New-Object System.Windows.Forms.Button
$exitButton.Text = "Exit"
$exitButton.Font = $normalFont
$exitButton.Location = New-Object System.Drawing.Point(540, 535)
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
    return $script:Distros["mint27"]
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
                $lines += "  LINUX_LIVE (FAT32)     $BootPartSizeGB GB  <-- $DistroName live boot"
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
        $lines += "  LINUX_LIVE (FAT32)     $BootPartSizeGB GB  <-- $DistroName live boot"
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
        [string]$EfiPath,
        [switch]$Once       # only for the next start, not in the permanent order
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
            if ($Once) {
                $r4 = Start-Process "bcdedit.exe" -ArgumentList "/set", "{fwbootmgr}", "bootsequence", $newGuid -Wait -PassThru -NoNewWindow
                if ($r1.ExitCode -eq 0 -and $r2.ExitCode -eq 0 -and $r4.ExitCode -eq 0) {
                    Log-Message "UEFI boot entry created for the next start only"
                    return $true
                }
                Log-Message "Some bcdedit commands failed (exit codes: device=$($r1.ExitCode), path=$($r2.ExitCode), bootsequence=$($r4.ExitCode))" -Error
                Start-Process "bcdedit.exe" -ArgumentList "/delete", $newGuid -Wait -NoNewWindow -ErrorAction SilentlyContinue
                return $false
            }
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
    $mintRadio.Enabled = $enabled
    $browseButton.Enabled = $enabled -and $customRadio.Checked
    $refindCheck.Enabled = $enabled -and -not (Test-DirectInstall)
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

    $bootPartSizeGB = $script:MinPartitionSizeGB  # 7 GB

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
    $planForm.MinimumSize = New-Object System.Drawing.Size(720, 440)
    $planForm.MaximizeBox = $true
    $planForm.MinimizeBox = $false

    $planFont = New-Object System.Drawing.Font("Segoe UI", 9)
    $planBoldFont = New-Object System.Drawing.Font("Segoe UI", 9, [System.Drawing.FontStyle]::Bold)
    $planHeaderFont = New-Object System.Drawing.Font("Segoe UI", 12, [System.Drawing.FontStyle]::Bold)
    $planMonoFont = New-Object System.Drawing.Font("Consolas", 9)

    $yPos = 12
    $planScreen = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    # Windows enlarges the fonts with its display scaling, but not the sizes given here
    $graphics = [System.Drawing.Graphics]::FromHwnd([IntPtr]::Zero)
    $planScale = $graphics.DpiX / 96
    $graphics.Dispose()
    $smallScreen = $planScreen.Height -lt (620 * $planScale)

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
    if ($smallScreen) {
        # No room: $showPlanText puts it above the layouts instead
        $warningPanel.Visible = $false
    } else {
        $yPos += 52
    }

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

    # For the Windows disk, in the same place: other disks are erased without a restart
    $eraseProblem = Get-EraseProblem
    $radioErase = New-Object System.Windows.Forms.RadioButton
    $radioErase.Font = $planFont
    $radioErase.ForeColor = [System.Drawing.Color]::DarkRed
    $radioErase.Location = New-Object System.Drawing.Point(0, 48)
    $radioErase.Size = New-Object System.Drawing.Size(640, 32)
    $radioErase.Visible = $false
    $stratPanel.Controls.Add($radioErase)
    $yPos += 112

    # ---- CURRENT LAYOUT, PLANNED CHANGES, LAYOUT AFTER CHANGES ----
    # All in one scrollable box, so that the buttons below it stay visible on small displays.
    # $updateAll only fills in the texts, $showPlanText displays them
    $currentGroup = [PSCustomObject]@{ Text = "Current Disk Layout" }
    $currentText = [PSCustomObject]@{ Text = "" }
    $changesText = [PSCustomObject]@{ Text = "" }
    $afterText = [PSCustomObject]@{ Text = "" }

    $planText = New-Object System.Windows.Forms.RichTextBox
    $planText.ReadOnly = $true
    $planText.ScrollBars = "Vertical"
    $planText.BackColor = [System.Drawing.Color]::White
    $planText.DetectUrls = $false
    $planText.Location = New-Object System.Drawing.Point(16, $yPos)
    $planText.Size = New-Object System.Drawing.Size(670, 330)
    $planForm.Controls.Add($planText)
    $yPos += 340

    $showPlanText = {
        $sections = @(
            @($currentGroup.Text, $currentText.Text),
            @("Planned Changes", $changesText.Text),
            @("Disk Layout After Changes", $afterText.Text)
        )
        if ($smallScreen) { $sections = @(, @("Warning", $warningLabel.Text)) + $sections }
        $planText.Clear()
        foreach ($section in $sections) {
            if ($planText.TextLength -gt 0) { $planText.AppendText("`n") }
            $planText.SelectionFont = $planBoldFont
            $planText.AppendText("$($section[0])`n")
            $planText.SelectionFont = $planMonoFont
            $planText.AppendText("$($section[1])`n")
        }
        $planText.Select(0, 0)
        $planText.ScrollToCaret()
    }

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
            $radioErase.Visible = $true
            $radioErase.Enabled = -not $eraseProblem
            $radioErase.Text = if ($eraseProblem) { "Erase the entire disk, Windows included: not possible here. $eraseProblem" }
                else { [char]0x26A0 + " Erase the entire disk ($($selDisk.TotalGB) GB), Windows included, and install from memory" }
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
                if (-not $radioShrink.Checked -and -not $radioErase.Checked) { $radioShrink.Checked = $true }
            }

            $strategyGroup.Visible = $true

            $strategy = "shrink_all"
            if ($radioFreeAll.Visible -and $radioFreeAll.Checked) {
                if ($canFreeAll) { $strategy = "use_free_all" }
                elseif ($canFreeBoot) { $strategy = "use_free_boot" }
            }
            if ($radioErase.Checked) { $strategy = "erase_all" }
            $sizeNumeric.Enabled = ($strategy -ne "erase_all")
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
                "erase_all" {
                    $changeLines += "  ** THIS ERASES WINDOWS AND ALL DATA ON DISK $selDiskNum **"
                    $changeLines += "  1. Shrink C: by $bootPartSizeGB GB to hold the image, then restart"
                    $changeLines += "  2. Load $distroName completely into memory and erase disk $selDiskNum"
                    $changeLines += "  3. Install $distroName on the whole disk, then start it"
                    $afterLines += "  EFI System (FAT32)     0.5 GB"
                    $afterLines += "  $($distroName.PadRight(21))  ~$([math]::Round($selDisk.TotalGB - 0.5, 1)) GB  <-- the only system"
                }
                "shrink_all" {
                    $newCSizeGB = [math]::Round($cSizeGB - $totalNeededGB, 2)
                    $step = 1
                    $changeLines += "  $step. Shrink C: partition from $cSizeGB GB to $newCSizeGB GB  (-$totalNeededGB GB)"
                    $step++
                    $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE) with $distroName files"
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
                    $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE) in existing free space"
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
                    $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE) in existing free space"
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
                    $afterLines += "  LINUX_LIVE (FAT32)     $bootPartSizeGB GB  <-- $distroName live boot"
                    if ($useRefind) {
                        $afterLines += "  REFIND (FAT32)         0.1 GB  <-- rEFInd boot manager"
                    }
                }
            }

            if ($script:DirectInstall -and $strategy -ne "erase_all") {
                $changeLines = @($changeLines | ForEach-Object { Convert-PlanText -Text $_ })
                $afterLines = @($afterLines | ForEach-Object { Convert-PlanText -Text $_ })
            }
            $changesText.Text = ($changeLines -join "`r`n")
            $afterText.Text = ($afterLines -join "`r`n")

        } else {
            # ---- Other disk ----
            $radioErase.Visible = $false
            $radioErase.Checked = $false
            $sizeNumeric.Enabled = $true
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
            $hasFreeSpace = ($diskFreeGB -ge ($bootPartSizeGB + $refindGB + $script:MinFreeLinuxGB))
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
            $wipeMinGB = $bootPartSizeGB + $refindGB + $script:MinFreeLinuxGB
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
                $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE)"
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

                $afterLines += "  LINUX_LIVE (FAT32)     $bootPartSizeGB GB  <-- $DistroName live boot"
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
                $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE) on Disk $selDiskNum"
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
                    $changeLines += "  $step. Create $bootPartSizeGB GB FAT32 boot partition (LINUX_LIVE) on Disk $selDiskNum"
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

            if ($script:DirectInstall) {
                $changeLines = @($changeLines | ForEach-Object { Convert-PlanText -Text $_ })
                $afterLines = @($afterLines | ForEach-Object { Convert-PlanText -Text $_ })
            }
            $changesText.Text = ($changeLines -join "`r`n")
            $afterText.Text = ($afterLines -join "`r`n")
        }
    }

    # Wire events
    $diskCombo.Add_SelectedIndexChanged({
        $radioShrink.Checked = $true
        & $updateAll; & $showPlanText
    })
    $sizeNumeric.Add_ValueChanged({ & $updateAll; & $showPlanText })
    $radioShrink.Add_CheckedChanged({ & $updateAll; & $showPlanText })
    $radioFreeAll.Add_CheckedChanged({ & $updateAll; & $showPlanText })
    $radioWipe.Add_CheckedChanged({ & $updateAll; & $showPlanText })
    $radioErase.Add_CheckedChanged({ & $updateAll; & $showPlanText })

    # Initial update
    & $updateAll; & $showPlanText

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

        if ($selDisk.IsCDisk -and $script:DiskPlanStrategy -eq "erase_all") {
            if (-not (Confirm-EraseDisk -Disk $selDisk -DistroName $DistroName)) { return }
        }

        if (-not $selDisk.IsCDisk) {
            $strat = $script:DiskPlanStrategy
            if ($strat -eq "other_drive") {
                $minFreeNeeded = $bootPartSizeGB + $refindGB + $script:MinFreeLinuxGB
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

    # Everything above is laid out for the full height. Windows limits a window to the display,
    # so work out the height that fits first, and take the difference from the text box
    $planForm.MinimumSize = New-Object System.Drawing.Size(0, 0)
    if ($planScale -ne 1) {
        $planForm.Scale((New-Object System.Drawing.SizeF($planScale, $planScale)))
    }
    $fullH = [int](($yPos + 52) * $planScale)
    $clientH = [Math]::Min($fullH, $planScreen.Height - ($planForm.Height - $planForm.ClientSize.Height))
    $planForm.ClientSize = New-Object System.Drawing.Size([int](702 * $planScale), $clientH)
    $planText.Height -= $fullH - $clientH
    $confirmButton.Top -= $fullH - $clientH
    $cancelPlanButton.Top -= $fullH - $clientH
    foreach ($control in @($warningPanel, $warningLabel, $diskSelectGroup, $diskCombo, $sizeGroup, $strategyGroup, $stratPanel, $radioErase)) {
        $control.Anchor = "Top, Left, Right"
    }
    $planText.Anchor = "Top, Bottom, Left, Right"
    $confirmButton.Anchor = "Bottom, Right"
    $cancelPlanButton.Anchor = "Bottom, Right"
    $planForm.MinimumSize = New-Object System.Drawing.Size(
        [Math]::Min([int](720 * $planScale), $planScreen.Width), [Math]::Min([int](440 * $planScale), $planScreen.Height))
    $planForm.Add_Shown({
        # Centering on the main window can push a tall dialog off a small display
        $planForm.Top = [Math]::Max($planScreen.Top, [Math]::Min($planForm.Top, $planScreen.Bottom - $planForm.Height))
        $planForm.Left = [Math]::Max($planScreen.Left, [Math]::Min($planForm.Left, $planScreen.Right - $planForm.Width))
    })

    $planForm.ShowDialog($form)

    return @{
        Approved = $script:DiskPlanApproved
        Strategy = $script:DiskPlanStrategy
        TargetDiskNumber = $script:DiskPlanTargetDisk
        ShrinkDriveLetter = $script:DiskPlanShrinkLetter
        ShrinkAmountGB = $script:DiskPlanShrinkAmount
        LinuxSizeGB = [int]$sizeNumeric.Value
        UseRefind = $refindCheck.Checked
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
# ACCOUNT SETUP AND FULL INSTALLATION (CURCUMAOS, LINUX MINT 27)
# ============================================================
# Windows cannot write Linux file systems. ULLI therefore creates both partitions,
# copies the image and writes the answers next to it. After one automatic restart
# the image installs itself without asking anything, deletes the answers and restarts
# into the finished system. The CurcumaOS image contains the program for this. For the
# original Linux Mint image, ULLI adds the one below to the boot partition, and starts
# it from the boot menu. It drives the engine of Mint's own installer. It is kept in
# direct-install/mint-install.py and copied here by embed.py.

$script:MintInstaller = @'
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
'@

function Add-MintInstaller {
    # Put the unattended installer and its answers on the boot partition and start it by default
    param([string]$Drive, $Account, [switch]$FromMemory)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $menu = "$Drive\boot\grub\grub.cfg"
    $text = [System.IO.File]::ReadAllText($menu).Replace("`r", "")
    $entry = [regex]::Match($text, '(?ms)^menuentry [^\n]*\n.*?^\}')
    $kernel = [regex]::Match($entry.Value, '(?m)^\s*linux\s+(\S+)\s+(.*?)\s*--\s*$')
    if (-not $kernel.Success) { throw "The boot menu of this image is not the expected one." }
    New-Item -Path "$Drive\ulli" -ItemType Directory -Force | Out-Null
    [System.IO.File]::WriteAllText("$Drive\ulli\mint-install.py", $script:MintInstaller.Replace("`r", "") + "`n", $utf8)
    [System.IO.File]::WriteAllText("$Drive\ulli\install.json", ($Account | ConvertTo-Json), $utf8)
    $run = '"systemd.run=/usr/bin/python3 -u /cdrom/ulli/mint-install.py" systemd.run_success_action=none systemd.run_failure_action=none'
    if ($FromMemory) { $run = "toram $run" }
    $new = $entry.Value.Replace($kernel.Value.TrimEnd(), "`tlinux`t$($kernel.Groups[1].Value)  $($kernel.Groups[2].Value) $run --")
    $new = $new -replace '^menuentry "[^"]*"', 'menuentry "Install Linux Mint 27"'
    $text = $text.Insert($entry.Index, "$new`n") -replace '(?m)^set timeout=\d+', 'set timeout=3'
    [System.IO.File]::WriteAllText($menu, $text, $utf8)
}

$script:Languages = ("en_US en_GB en_AU en_CA en_IN en_IE en_NZ en_ZA ar_EG bg_BG bn_BD ca_ES cs_CZ da_DK de_DE " +
    "de_AT de_CH el_GR es_ES es_MX es_AR et_EE eu_ES fa_IR fi_FI fr_FR fr_BE fr_CA fr_CH ga_IE gl_ES he_IL hi_IN " +
    "hr_HR hu_HU id_ID is_IS it_IT it_CH ja_JP ko_KR lt_LT lv_LV nb_NO nl_NL nl_BE pl_PL pt_BR pt_PT ro_RO ru_RU " +
    "sk_SK sl_SI sr_RS sv_SE ta_IN th_TH tr_TR uk_UA vi_VN zh_CN zh_TW") -split " "

# "layout" or "layout:variant"
$script:Keyboards = [ordered]@{
    "us" = "English (US)"
    "us:intl" = "English (US, international)"
    "us:dvorak" = "English (Dvorak)"
    "us:colemak" = "English (Colemak)"
    "gb" = "English (UK)"
    "ie" = "Irish"
    "ara" = "Arabic"
    "be" = "Belgian"
    "br" = "Portuguese (Brazil)"
    "bg" = "Bulgarian"
    "ca" = "French (Canada)"
    "ch" = "German (Switzerland)"
    "ch:fr" = "French (Switzerland)"
    "cz" = "Czech"
    "de" = "German"
    "de:nodeadkeys" = "German (no dead keys)"
    "at" = "German (Austria)"
    "dk" = "Danish"
    "ee" = "Estonian"
    "es" = "Spanish"
    "latam" = "Spanish (Latin America)"
    "fi" = "Finnish"
    "fr" = "French"
    "fr:bepo" = "French (Bepo)"
    "gr" = "Greek"
    "hr" = "Croatian"
    "hu" = "Hungarian"
    "il" = "Hebrew"
    "in" = "Indian"
    "ir" = "Persian"
    "is" = "Icelandic"
    "it" = "Italian"
    "jp" = "Japanese"
    "kr" = "Korean"
    "lt" = "Lithuanian"
    "lv" = "Latvian"
    "nl" = "Dutch"
    "no" = "Norwegian"
    "pl" = "Polish"
    "pt" = "Portuguese"
    "ro" = "Romanian"
    "rs" = "Serbian"
    "ru" = "Russian"
    "se" = "Swedish"
    "si" = "Slovenian"
    "sk" = "Slovak"
    "tr" = "Turkish"
    "ua" = "Ukrainian"
    "vn" = "Vietnamese"
}

$script:TimeZones = (@"
Africa/Abidjan Africa/Algiers Africa/Bissau Africa/Cairo Africa/Casablanca Africa/Ceuta
Africa/El_Aaiun Africa/Johannesburg Africa/Juba Africa/Khartoum Africa/Lagos Africa/Maputo
Africa/Monrovia Africa/Nairobi Africa/Ndjamena Africa/Sao_Tome Africa/Tripoli Africa/Tunis
Africa/Windhoek America/Adak America/Anchorage America/Araguaina America/Argentina/Buenos_Aires
America/Argentina/Catamarca America/Argentina/Cordoba America/Argentina/Jujuy
America/Argentina/La_Rioja America/Argentina/Mendoza America/Argentina/Rio_Gallegos
America/Argentina/Salta America/Argentina/San_Juan America/Argentina/San_Luis
America/Argentina/Tucuman America/Argentina/Ushuaia America/Asuncion America/Bahia
America/Bahia_Banderas America/Barbados America/Belem America/Belize America/Boa_Vista
America/Bogota America/Boise America/Cambridge_Bay America/Campo_Grande America/Cancun
America/Caracas America/Cayenne America/Chicago America/Chihuahua America/Ciudad_Juarez
America/Costa_Rica America/Coyhaique America/Cuiaba America/Danmarkshavn America/Dawson
America/Dawson_Creek America/Denver America/Detroit America/Edmonton America/Eirunepe
America/El_Salvador America/Fort_Nelson America/Fortaleza America/Glace_Bay America/Goose_Bay
America/Grand_Turk America/Guatemala America/Guayaquil America/Guyana America/Halifax America/Havana
America/Hermosillo America/Indiana/Indianapolis America/Indiana/Knox America/Indiana/Marengo
America/Indiana/Petersburg America/Indiana/Tell_City America/Indiana/Vevay America/Indiana/Vincennes
America/Indiana/Winamac America/Inuvik America/Iqaluit America/Jamaica America/Juneau
America/Kentucky/Louisville America/Kentucky/Monticello America/La_Paz America/Lima
America/Los_Angeles America/Maceio America/Managua America/Manaus America/Martinique
America/Matamoros America/Mazatlan America/Menominee America/Merida America/Metlakatla
America/Mexico_City America/Miquelon America/Moncton America/Monterrey America/Montevideo
America/New_York America/Nome America/Noronha America/North_Dakota/Beulah
America/North_Dakota/Center America/North_Dakota/New_Salem America/Nuuk America/Ojinaga
America/Panama America/Paramaribo America/Phoenix America/Port-au-Prince America/Porto_Velho
America/Puerto_Rico America/Punta_Arenas America/Rankin_Inlet America/Recife America/Regina
America/Resolute America/Rio_Branco America/Santarem America/Santiago America/Santo_Domingo
America/Sao_Paulo America/Scoresbysund America/Sitka America/St_Johns America/Swift_Current
America/Tegucigalpa America/Thule America/Tijuana America/Toronto America/Vancouver
America/Whitehorse America/Winnipeg America/Yakutat Antarctica/Casey Antarctica/Davis
Antarctica/Macquarie Antarctica/Mawson Antarctica/Palmer Antarctica/Rothera Antarctica/Troll
Antarctica/Vostok Asia/Almaty Asia/Amman Asia/Anadyr Asia/Aqtau Asia/Aqtobe Asia/Ashgabat
Asia/Atyrau Asia/Baghdad Asia/Baku Asia/Bangkok Asia/Barnaul Asia/Beirut Asia/Bishkek Asia/Chita
Asia/Colombo Asia/Damascus Asia/Dhaka Asia/Dili Asia/Dubai Asia/Dushanbe Asia/Famagusta Asia/Gaza
Asia/Hebron Asia/Ho_Chi_Minh Asia/Hong_Kong Asia/Hovd Asia/Irkutsk Asia/Jakarta Asia/Jayapura
Asia/Jerusalem Asia/Kabul Asia/Kamchatka Asia/Karachi Asia/Kathmandu Asia/Khandyga Asia/Kolkata
Asia/Krasnoyarsk Asia/Kuching Asia/Macau Asia/Magadan Asia/Makassar Asia/Manila Asia/Nicosia
Asia/Novokuznetsk Asia/Novosibirsk Asia/Omsk Asia/Oral Asia/Pontianak Asia/Pyongyang Asia/Qatar
Asia/Qostanay Asia/Qyzylorda Asia/Riyadh Asia/Sakhalin Asia/Samarkand Asia/Seoul Asia/Shanghai
Asia/Singapore Asia/Srednekolymsk Asia/Taipei Asia/Tashkent Asia/Tbilisi Asia/Tehran Asia/Thimphu
Asia/Tokyo Asia/Tomsk Asia/Ulaanbaatar Asia/Urumqi Asia/Ust-Nera Asia/Vladivostok Asia/Yakutsk
Asia/Yangon Asia/Yekaterinburg Asia/Yerevan Atlantic/Azores Atlantic/Bermuda Atlantic/Canary
Atlantic/Cape_Verde Atlantic/Faroe Atlantic/Madeira Atlantic/South_Georgia Atlantic/Stanley
Australia/Adelaide Australia/Brisbane Australia/Broken_Hill Australia/Darwin Australia/Eucla
Australia/Hobart Australia/Lindeman Australia/Lord_Howe Australia/Melbourne Australia/Perth
Australia/Sydney Europe/Andorra Europe/Astrakhan Europe/Athens Europe/Belgrade Europe/Berlin
Europe/Brussels Europe/Bucharest Europe/Budapest Europe/Chisinau Europe/Dublin Europe/Gibraltar
Europe/Helsinki Europe/Istanbul Europe/Kaliningrad Europe/Kirov Europe/Kyiv Europe/Lisbon
Europe/London Europe/Madrid Europe/Malta Europe/Minsk Europe/Moscow Europe/Paris Europe/Prague
Europe/Riga Europe/Rome Europe/Samara Europe/Saratov Europe/Simferopol Europe/Sofia Europe/Tallinn
Europe/Tirane Europe/Ulyanovsk Europe/Vienna Europe/Vilnius Europe/Volgograd Europe/Warsaw
Europe/Zurich Indian/Chagos Indian/Maldives Indian/Mauritius Pacific/Apia Pacific/Auckland
Pacific/Bougainville Pacific/Chatham Pacific/Easter Pacific/Efate Pacific/Fakaofo Pacific/Fiji
Pacific/Galapagos Pacific/Gambier Pacific/Guadalcanal Pacific/Guam Pacific/Honolulu Pacific/Kanton
Pacific/Kiritimati Pacific/Kosrae Pacific/Kwajalein Pacific/Marquesas Pacific/Nauru Pacific/Niue
Pacific/Norfolk Pacific/Noumea Pacific/Pago_Pago Pacific/Palau Pacific/Pitcairn Pacific/Port_Moresby
Pacific/Rarotonga Pacific/Tahiti Pacific/Tarawa Pacific/Tongatapu UTC
"@ -split "\s+")

# Windows time zone names and what the rest of the world calls them
$script:WindowsTimeZones = @{}
@"
AUS Central Standard Time=Australia/Darwin
AUS Eastern Standard Time=Australia/Sydney
Afghanistan Standard Time=Asia/Kabul
Alaskan Standard Time=America/Anchorage
Aleutian Standard Time=America/Adak
Altai Standard Time=Asia/Barnaul
Arab Standard Time=Asia/Riyadh
Arabian Standard Time=Asia/Dubai
Arabic Standard Time=Asia/Baghdad
Argentina Standard Time=America/Argentina/Buenos_Aires
Astrakhan Standard Time=Europe/Astrakhan
Atlantic Standard Time=America/Halifax
Aus Central W. Standard Time=Australia/Eucla
Azerbaijan Standard Time=Asia/Baku
Azores Standard Time=Atlantic/Azores
Bahia Standard Time=America/Bahia
Bangladesh Standard Time=Asia/Dhaka
Belarus Standard Time=Europe/Minsk
Bougainville Standard Time=Pacific/Bougainville
Canada Central Standard Time=America/Regina
Cape Verde Standard Time=Atlantic/Cape_Verde
Caucasus Standard Time=Asia/Yerevan
Cen. Australia Standard Time=Australia/Adelaide
Central America Standard Time=America/Guatemala
Central Asia Standard Time=Asia/Bishkek
Central Brazilian Standard Time=America/Cuiaba
Central Europe Standard Time=Europe/Budapest
Central European Standard Time=Europe/Warsaw
Central Pacific Standard Time=Pacific/Guadalcanal
Central Standard Time=America/Chicago
Central Standard Time (Mexico)=America/Mexico_City
Chatham Islands Standard Time=Pacific/Chatham
China Standard Time=Asia/Shanghai
Cuba Standard Time=America/Havana
E. Africa Standard Time=Africa/Nairobi
E. Australia Standard Time=Australia/Brisbane
E. Europe Standard Time=Europe/Chisinau
E. South America Standard Time=America/Sao_Paulo
Easter Island Standard Time=Pacific/Easter
Eastern Standard Time=America/New_York
Eastern Standard Time (Mexico)=America/Cancun
Egypt Standard Time=Africa/Cairo
Ekaterinburg Standard Time=Asia/Yekaterinburg
FLE Standard Time=Europe/Kyiv
Fiji Standard Time=Pacific/Fiji
GMT Standard Time=Europe/London
GTB Standard Time=Europe/Bucharest
Georgian Standard Time=Asia/Tbilisi
Greenland Standard Time=America/Nuuk
Greenwich Standard Time=UTC
Haiti Standard Time=America/Port-au-Prince
Hawaiian Standard Time=Pacific/Honolulu
India Standard Time=Asia/Kolkata
Iran Standard Time=Asia/Tehran
Israel Standard Time=Asia/Jerusalem
Jordan Standard Time=Asia/Amman
Kaliningrad Standard Time=Europe/Kaliningrad
Korea Standard Time=Asia/Seoul
Libya Standard Time=Africa/Tripoli
Line Islands Standard Time=Pacific/Kiritimati
Lord Howe Standard Time=Australia/Lord_Howe
Magadan Standard Time=Asia/Magadan
Magallanes Standard Time=America/Punta_Arenas
Marquesas Standard Time=Pacific/Marquesas
Mauritius Standard Time=Indian/Mauritius
Middle East Standard Time=Asia/Beirut
Montevideo Standard Time=America/Montevideo
Morocco Standard Time=Africa/Casablanca
Mountain Standard Time=America/Denver
Mountain Standard Time (Mexico)=America/Mazatlan
Myanmar Standard Time=Asia/Yangon
N. Central Asia Standard Time=Asia/Novosibirsk
Namibia Standard Time=Africa/Windhoek
Nepal Standard Time=Asia/Kathmandu
New Zealand Standard Time=Pacific/Auckland
Newfoundland Standard Time=America/St_Johns
Norfolk Standard Time=Pacific/Norfolk
North Asia East Standard Time=Asia/Irkutsk
North Asia Standard Time=Asia/Krasnoyarsk
North Korea Standard Time=Asia/Pyongyang
Omsk Standard Time=Asia/Omsk
Pacific SA Standard Time=America/Santiago
Pacific Standard Time=America/Los_Angeles
Pacific Standard Time (Mexico)=America/Tijuana
Pakistan Standard Time=Asia/Karachi
Paraguay Standard Time=America/Asuncion
Qyzylorda Standard Time=Asia/Qyzylorda
Romance Standard Time=Europe/Paris
Russia Time Zone 10=Asia/Srednekolymsk
Russia Time Zone 11=Asia/Kamchatka
Russia Time Zone 3=Europe/Samara
Russian Standard Time=Europe/Moscow
SA Eastern Standard Time=America/Cayenne
SA Pacific Standard Time=America/Bogota
SA Western Standard Time=America/La_Paz
SE Asia Standard Time=Asia/Bangkok
Saint Pierre Standard Time=America/Miquelon
Sakhalin Standard Time=Asia/Sakhalin
Samoa Standard Time=Pacific/Apia
Sao Tome Standard Time=Africa/Sao_Tome
Saratov Standard Time=Europe/Saratov
Singapore Standard Time=Asia/Singapore
South Africa Standard Time=Africa/Johannesburg
South Sudan Standard Time=Africa/Juba
Sri Lanka Standard Time=Asia/Colombo
Sudan Standard Time=Africa/Khartoum
Syria Standard Time=Asia/Damascus
Taipei Standard Time=Asia/Taipei
Tasmania Standard Time=Australia/Hobart
Tocantins Standard Time=America/Araguaina
Tokyo Standard Time=Asia/Tokyo
Tomsk Standard Time=Asia/Tomsk
Tonga Standard Time=Pacific/Tongatapu
Transbaikal Standard Time=Asia/Chita
Turkey Standard Time=Europe/Istanbul
Turks And Caicos Standard Time=America/Grand_Turk
US Eastern Standard Time=America/Indiana/Indianapolis
US Mountain Standard Time=America/Phoenix
UTC=UTC
Ulaanbaatar Standard Time=Asia/Ulaanbaatar
Venezuela Standard Time=America/Caracas
Vladivostok Standard Time=Asia/Vladivostok
Volgograd Standard Time=Europe/Volgograd
W. Australia Standard Time=Australia/Perth
W. Central Africa Standard Time=Africa/Lagos
W. Europe Standard Time=Europe/Berlin
W. Mongolia Standard Time=Asia/Hovd
West Asia Standard Time=Asia/Tashkent
West Bank Standard Time=Asia/Hebron
West Pacific Standard Time=Pacific/Port_Moresby
Yakutsk Standard Time=Asia/Yakutsk
Yukon Standard Time=America/Whitehorse
"@ -split "\r?\n" | ForEach-Object {
    $name, $zone = $_ -split "=", 2
    $script:WindowsTimeZones[$name] = $zone
}

$script:ReservedUsers = ("adm audio avahi backup bin bluetooth cdrom colord crontab daemon dialout dip disk fax floppy fuse" +
    " games geoclue input irc kmem kvm lightdm list lp lpadmin mail man messagebus netdev news nm-openvpn" +
    " nobody nogroup operator plugdev proxy pulse render root rtkit sambashare saned sasl scanner sgx" +
    " shadow src ssl-cert staff sudo sys syslog systemd-network tape tty users utmp uucp video voice" +
    " www-data") -split " "

function Test-CurcumaIso {
    # Recognize a CurcumaOS image by its volume name, whatever the file is called
    param([string]$Path)
    if (-not $Path -or -not (Test-Path $Path)) { return $false }
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $buffer = New-Object byte[] 9
            $stream.Seek(32808, [System.IO.SeekOrigin]::Begin) | Out-Null
            $stream.Read($buffer, 0, 9) | Out-Null
            return ([System.Text.Encoding]::ASCII.GetString($buffer) -eq "CurcumaOS")
        } finally {
            $stream.Close()
        }
    } catch {
        return $false
    }
}

function Get-LiveImageFamily {
    # Fedora and Arch images look for their volume name, which is not the one of the new partition.
    # Returns the keyword of the family whose boot menu has to be adapted, or an empty text.
    param([string]$Drive)
    $files = @("EFI\BOOT\grub.cfg", "EFI\BOOT\BOOT.conf", "boot\grub2\grub.cfg", "boot\grub\grub.cfg", "isolinux\isolinux.cfg") |
        ForEach-Object { "$Drive\$_" }
    $files += @(Get-ChildItem -Path "$Drive\loader\entries" -Filter "*.conf" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
    foreach ($file in $files) {
        if (-not (Test-Path $file)) { continue }
        $text = [System.IO.File]::ReadAllText($file)
        if ($text -match 'root=live:(CD)?LABEL=|set isolabel=') { return "Fedora" }
        if ($text -match 'archiso(search)?label=|archisodevice=/dev/disk/by-label/') { return "CachyOS" }
    }
    return ""
}

function Get-SecureBootProblem {
    # Why the firmware would refuse the boot loader of a directly installed system, or $null
    param([string]$DistroName)
    try {
        if (-not (Confirm-SecureBootUEFI -ErrorAction Stop)) { return $null }
        $allowed = (Get-SecureBootUEFI -Name db -ErrorAction Stop).Bytes
    } catch {
        return $null
    }
    $revoked = try { (Get-SecureBootUEFI -Name dbx -ErrorAction Stop).Bytes } catch { $null }
    if ($revoked -and [BitConverter]::ToString($revoked).Replace("-", "").Contains($script:StarterHash.ToUpper())) {
        return "Secure Boot on this computer blocks the boot loader of ${DistroName}: it is on the firmware's list of revoked files. Nothing was changed.`n`n" +
            "It can only start with Secure Boot turned off in the firmware settings (BIOS).`n`n" +
            "If your drive is encrypted, save the BitLocker recovery key first: Windows may ask for it after this change."
    }
    if (-not $allowed -or
        [Text.Encoding]::ASCII.GetString($allowed).Contains($script:StarterCA) -or
        [BitConverter]::ToString($allowed).Replace("-", "").Contains($script:StarterHash.ToUpper())) {
        return $null
    }
    return "Secure Boot on this computer does not accept the boot loader of ${DistroName}: the firmware does not trust the certificate '$($script:StarterCA)'. Nothing was changed.`n`n" +
        "Open the firmware settings (BIOS; F2 at startup on many computers) and look in the Security or Boot section for a setting like 'Microsoft 3rd Party UEFI CA'. " +
        "Turn it on, then start ULLI again. If there is no such setting, turn Secure Boot off.`n`n" +
        "If your drive is encrypted, save the BitLocker recovery key first: Windows may ask for it after this change."
}

function Test-DirectInstall {
    # Whether the selected image is installed completely by ULLI
    return [bool](Get-DirectDistro)
}

function Get-DirectDistro {
    # The entry of the selected image if ULLI installs it completely, or $null
    if ($customRadio.Checked) {
        if (Test-CurcumaIso -Path $script:CustomIsoPath) { return $script:CurcumaDistro }
        return $null
    }
    $selected = Get-SelectedDistro
    if ($selected.DirectInstall) { return $selected }
    return $null
}

function Find-LocalIso {
    param([string]$Filename)
    $folders = @($env:TEMP)
    if ($PSScriptRoot) {
        $folders += $PSScriptRoot
        $folders += Split-Path -Parent $PSScriptRoot
        if ($folders[-1]) { $folders += Split-Path -Parent $folders[-1] }
    }
    $folders += Join-Path $env:USERPROFILE "Downloads"
    foreach ($folder in $folders) {
        if ($folder -and (Test-Path (Join-Path $folder $Filename))) { return (Join-Path $folder $Filename) }
    }
    return $null
}

function Get-Sha512Crypt {
    # Hash a password for Linux ("$6$..."), so that the password itself is never stored
    param([string]$Password, [string]$Salt)
    $alphabet = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    if (-not $Salt) {
        $random = New-Object byte[] 16
        $generator = [System.Security.Cryptography.RandomNumberGenerator]::Create()
        $generator.GetBytes($random)
        $generator.Dispose()
        $Salt = -join ($random | ForEach-Object { $alphabet[$_ -band 63] })
    }
    $sha = [System.Security.Cryptography.SHA512]::Create()
    [byte[]]$p = [System.Text.Encoding]::UTF8.GetBytes($Password)
    [byte[]]$s = [System.Text.Encoding]::UTF8.GetBytes($Salt)
    $repeat = {
        param([byte[]]$Block, [int]$Length)
        $out = New-Object byte[] $Length
        for ($n = 0; $n -lt $Length; $n++) { $out[$n] = $Block[$n % 64] }
        , $out
    }
    [byte[]]$b = $sha.ComputeHash([byte[]]($p + $s + $p))
    [byte[]]$data = $p + $s + (& $repeat $b $p.Length)
    for ($n = $p.Length; $n -gt 0; $n = $n -shr 1) {
        if ($n -band 1) { $data += $b } else { $data += $p }
    }
    [byte[]]$a = $sha.ComputeHash($data)

    $stream = New-Object System.IO.MemoryStream
    for ($n = 0; $n -lt $p.Length; $n++) { $stream.Write($p, 0, $p.Length) }
    [byte[]]$ps = & $repeat $sha.ComputeHash($stream.ToArray()) $p.Length
    $stream.SetLength(0)
    for ($n = 0; $n -lt 16 + $a[0]; $n++) { $stream.Write($s, 0, $s.Length) }
    [byte[]]$ss = & $repeat $sha.ComputeHash($stream.ToArray()) $s.Length

    for ($i = 0; $i -lt 5000; $i++) {
        $stream.SetLength(0)
        if ($i -band 1) { $stream.Write($ps, 0, $ps.Length) } else { $stream.Write($a, 0, 64) }
        if ($i % 3) { $stream.Write($ss, 0, $ss.Length) }
        if ($i % 7) { $stream.Write($ps, 0, $ps.Length) }
        if ($i -band 1) { $stream.Write($a, 0, 64) } else { $stream.Write($ps, 0, $ps.Length) }
        $a = $sha.ComputeHash($stream.ToArray())
    }
    $stream.Dispose()
    $sha.Dispose()

    $text = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt 21; $i++) {
        $v = ([int]$a[($i * 22) % 63] -shl 16) -bor ([int]$a[($i * 22 + 21) % 63] -shl 8) -bor [int]$a[($i * 22 + 42) % 63]
        foreach ($shift in 0, 6, 12, 18) { [void]$text.Append($alphabet[($v -shr $shift) -band 63]) }
    }
    [void]$text.Append($alphabet[$a[63] -band 63])
    [void]$text.Append($alphabet[$a[63] -shr 6])
    return '$6$' + $Salt + '$' + $text.ToString()
}

function Show-AccountDialog {
    # Ask for everything the unattended installer needs. Returns a dictionary or $null.
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = "Set Up $($script:DirectDistro.Name)"
    $dialog.ClientSize = New-Object System.Drawing.Size(500, 440)
    $dialog.StartPosition = "CenterParent"
    $dialog.FormBorderStyle = "FixedDialog"
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Font = $normalFont

    $fields = @{}
    $y = 14
    foreach ($row in @(
            @("RealName", "Your name", "text"), @("Username", "User name", "text"),
            @("Hostname", "Computer's name", "text"), @("Password", "Password", "password"),
            @("Confirm", "Repeat the password", "password"), @("Autologin", "", "check"),
            @("Language", "Language", "list"), @("TimeZone", "Time zone", "list"),
            @("Keyboard", "Keyboard", "list"), @("FileSystem", "File system", "list"))) {
        $label = New-Object System.Windows.Forms.Label
        $label.Text = $row[1]
        $label.Location = New-Object System.Drawing.Point(12, ($y + 3))
        $label.Size = New-Object System.Drawing.Size(150, 20)
        $label.TextAlign = "MiddleRight"
        $dialog.Controls.Add($label)
        switch ($row[2]) {
            "check" { $control = New-Object System.Windows.Forms.CheckBox; $control.Text = "Log in automatically" }
            "list"  { $control = New-Object System.Windows.Forms.ComboBox; $control.DropDownStyle = "DropDownList" }
            default {
                $control = New-Object System.Windows.Forms.TextBox
                if ($row[2] -eq "password") { $control.UseSystemPasswordChar = $true }
            }
        }
        $control.Location = New-Object System.Drawing.Point(170, $y)
        $control.Size = New-Object System.Drawing.Size(310, 24)
        $dialog.Controls.Add($control)
        $fields[$row[0]] = $control
        $y += 32
    }

    # Start with what Windows uses
    $culture = [System.Globalization.CultureInfo]::CurrentUICulture.Name -replace "-", "_"
    if ($script:Languages -notcontains $culture) {
        $culture = @($script:Languages | Where-Object { $_.Substring(0, 2) -eq $culture.Substring(0, 2) }) + "en_US" |
            Select-Object -First 1
    }
    foreach ($code in $script:Languages) {
        $name = try { [System.Globalization.CultureInfo]::GetCultureInfo(($code -replace "_", "-")).NativeName } catch { $code }
        [void]$fields.Language.Items.Add($name)
    }
    $fields.Language.SelectedIndex = [array]::IndexOf($script:Languages, $culture)

    $zone = $script:WindowsTimeZones[[System.TimeZoneInfo]::Local.Id]
    if (-not $zone) { $zone = "UTC" }
    foreach ($name in $script:TimeZones) { [void]$fields.TimeZone.Items.Add($name) }
    $fields.TimeZone.SelectedIndex = [Math]::Max(0, [array]::IndexOf($script:TimeZones, $zone))

    $keyboardCodes = @($script:Keyboards.Keys)
    foreach ($code in $keyboardCodes) { [void]$fields.Keyboard.Items.Add($script:Keyboards[$code]) }
    $inputName = [System.Windows.Forms.InputLanguage]::CurrentInputLanguage.Culture.Name
    $region = ($inputName -split "-")[-1].ToLower()
    $keyboard = switch -Regex ($inputName) {
        "^fr-CH$" { "ch:fr"; break }
        "^fr-CA$" { "ca"; break }
        "^es-(?!ES)" { "latam"; break }
        "^ar" { "ara"; break }
        "^en-(?!GB|IE)" { "us"; break }
        default { $region }
    }
    $fields.Keyboard.SelectedIndex = [Math]::Max(0, [array]::IndexOf($keyboardCodes, $keyboard))

    [void]$fields.FileSystem.Items.Add("btrfs - recommended, supports snapshots")
    [void]$fields.FileSystem.Items.Add("ext4")
    $fields.FileSystem.SelectedIndex = 0

    $fields.RealName.MaxLength = 80
    $fields.Username.MaxLength = 32
    $fields.Hostname.MaxLength = 63
    $fields.Hostname.Text = $script:DirectDistro.Hostname
    $suggest = { param($Name) (($Name.Trim().ToLower() -split "\s+")[0] -replace "[^a-z0-9_-]", "") -replace "^[-0-9]+", "" }
    $fields.RealName.Text = $env:USERNAME -replace "[:,=]", ""
    $fields.Username.Text = & $suggest $fields.RealName.Text
    $script:SuggestedUser = $fields.Username.Text

    $problem = New-Object System.Windows.Forms.Label
    $problem.Location = New-Object System.Drawing.Point(16, ($y + 2))
    $problem.Size = New-Object System.Drawing.Size(464, 36)
    $problem.ForeColor = [System.Drawing.Color]::DarkRed
    $dialog.Controls.Add($problem)

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "Continue"
    $okButton.Location = New-Object System.Drawing.Point(254, 396)
    $okButton.Size = New-Object System.Drawing.Size(110, 32)
    $okButton.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $dialog.Controls.Add($okButton)
    $dialog.AcceptButton = $okButton
    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Cancel"
    $cancelButton.Location = New-Object System.Drawing.Point(370, 396)
    $cancelButton.Size = New-Object System.Drawing.Size(110, 32)
    $cancelButton.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $dialog.Controls.Add($cancelButton)
    $dialog.CancelButton = $cancelButton

    $check = {
        $text = ""
        if ($fields.RealName.Text -match "[:,=]") {
            $text = "Your name cannot contain  :  ,  or  ="
        } elseif ($fields.Username.Text -cnotmatch "^[a-z_][a-z0-9_-]{0,31}$") {
            $text = "The user name needs lower-case letters, digits, - or _, and starts with a letter."
        } elseif ($script:ReservedUsers -contains $fields.Username.Text) {
            $text = "This user name is reserved by the system."
        } elseif ($fields.Hostname.Text -notmatch "^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$") {
            $text = "The computer's name can have letters, digits and hyphens."
        } elseif (-not $fields.Password.Text) {
            $text = "Choose a password."
        } elseif ($fields.Password.Text -cne $fields.Confirm.Text) {
            $text = "The passwords do not match."
        }
        $problem.Text = $text
        $okButton.Enabled = (-not $text)
    }
    $fields.RealName.Add_TextChanged({
        if ($fields.Username.Text -eq $script:SuggestedUser) {
            $script:SuggestedUser = & $suggest $fields.RealName.Text
            $fields.Username.Text = $script:SuggestedUser
        }
        & $check
    })
    foreach ($key in "Username", "Hostname", "Password", "Confirm") { $fields[$key].Add_TextChanged({ & $check }) }
    & $check

    $answer = $dialog.ShowDialog($form)
    $account = $null
    if ($answer -eq [System.Windows.Forms.DialogResult]::OK) {
        # A known result proves that the hash works in this version of PowerShell
        if ((Get-Sha512Crypt -Password "Hello world!" -Salt "saltstring") -cne
                '$6$saltstring$svn8UoSVapNtMuq1ukKS4tPQd8iKwSMHWjl/O817G3uBnIFNjnQJuesI68u4OTLiBFdcbYEdFCoEOfaS35inz1') {
            throw "The password could not be prepared. Nothing was changed."
        }
        $layout, $variant = $keyboardCodes[$fields.Keyboard.SelectedIndex] -split ":", 2
        $realName = $fields.RealName.Text.Trim()
        $account = [ordered]@{
            version          = 1
            real_name        = if ($realName) { $realName } else { $fields.Username.Text }
            username         = $fields.Username.Text
            password_hash    = Get-Sha512Crypt -Password $fields.Password.Text
            hostname         = $fields.Hostname.Text
            autologin        = $fields.Autologin.Checked
            language         = $script:Languages[$fields.Language.SelectedIndex]
            timezone         = $script:TimeZones[$fields.TimeZone.SelectedIndex]
            keyboard_layout  = $layout
            keyboard_variant = "$variant"
            filesystem       = @("btrfs", "ext4")[$fields.FileSystem.SelectedIndex]
        }
    }
    $dialog.Dispose()
    return $account
}

function Disable-StartPartitionEncryption {
    # Windows 11 encrypts new partitions by itself ("Device Encryption"). Boot loaders cannot
    # read an encrypted partition: GRUB then shows only its prompt. This decrypts the partition
    # that ULLI created, and no other, and returns only when Windows reports it as decrypted.
    param([string]$DriveLetter)
    $drive = $DriveLetter.TrimEnd(':', '\') + ":"
    $namespace = "root/CIMV2/Security/MicrosoftVolumeEncryption"
    $query = @{ Namespace = $namespace; ClassName = "Win32_EncryptableVolume"; Filter = "DriveLetter='$drive'" }
    try {
        $volume = Get-CimInstance @query -ErrorAction Stop
    } catch {
        Log-Message "This Windows has no BitLocker: nothing to decrypt on $drive"
        return
    }
    if (-not $volume) { return }

    $deadline = (Get-Date).AddMinutes(30)
    $asked = $false
    while ($true) {
        # 0 = not encrypted, 3 = being decrypted
        $state = Invoke-CimMethod -InputObject $volume -MethodName GetConversionStatus -ErrorAction Stop
        if ($state.ReturnValue -ne 0) { throw ("Windows did not report the encryption state of $drive (0x{0:X8})." -f $state.ReturnValue) }
        if ($state.ConversionStatus -eq 0) { break }
        if ((Get-Date) -gt $deadline) { throw "Windows did not finish decrypting $drive in time." }
        if ($state.ConversionStatus -ne 3) {
            if (-not $asked) { Log-Message "Windows encrypted $drive automatically. Decrypting it, so that the computer can start from it..." }
            $asked = $true
            $result = Invoke-CimMethod -InputObject $volume -MethodName Decrypt -ErrorAction Stop
            if ($result.ReturnValue -ne 0) { throw ("Windows could not decrypt $drive (0x{0:X8})." -f $result.ReturnValue) }
        }
        Set-Status "Decrypting the boot partition ($($state.EncryptionPercentage)% left)..."
        [System.Windows.Forms.Application]::DoEvents()
        Start-Sleep -Seconds 1
    }
    Log-Message "[PASS] $drive is not encrypted"
}

function New-LinuxRootPartition {
    # Create the partition for the system in the free space next to the boot partition
    param([int]$DiskNumber, [string]$BootDriveLetter)
    $disk = Get-Disk -Number $DiskNumber
    if ($disk.PartitionStyle -ne "GPT") { throw "Disk $DiskNumber does not use GPT." }
    $boot = Get-Partition -DriveLetter $BootDriveLetter -ErrorAction Stop
    $gaps = @()
    $previousEnd = [int64](1MB)
    foreach ($part in (Get-Partition -DiskNumber $DiskNumber | Sort-Object Offset)) {
        $gaps += [PSCustomObject]@{ Start = $previousEnd; End = [int64]$part.Offset }
        $previousEnd = [int64]($part.Offset + $part.Size)
    }
    $gaps += [PSCustomObject]@{ Start = $previousEnd; End = [int64]($disk.Size - 2MB) }

    $minimum = [int64](($script:DirectMinLinuxGB - 1) * 1GB)
    $gaps = @($gaps | Where-Object { ($_.End - $_.Start) -ge $minimum })
    $near = @($gaps | Where-Object {
        [Math]::Abs($_.End - $boot.Offset) -le 32MB -or [Math]::Abs($_.Start - ($boot.Offset + $boot.Size)) -le 32MB
    })
    if ($near.Count -gt 0) { $gaps = $near }
    $gap = $gaps | Sort-Object { $_.End - $_.Start } -Descending | Select-Object -First 1
    if (-not $gap) { throw "There is no free space of $($script:DirectMinLinuxGB) GB on disk $DiskNumber." }

    $start = [int64]([Math]::Ceiling($gap.Start / 1MB)) * 1MB
    $size = [int64]([Math]::Floor(($gap.End - $start) / 1MB)) * 1MB
    Log-Message "Creating the $($script:DirectDistro.Name) partition: $([math]::Round($size / 1GB, 2)) GB"
    return (New-Partition -DiskNumber $DiskNumber -Offset $start -Size $size `
        -GptType "{0fc63daf-8483-4772-8e79-3d69d8477de4}" -ErrorAction Stop)
}

function Get-EraseProblem {
    # Why the Windows disk cannot be erased by an installer in memory, or an empty text
    if (-not $script:DirectInstall -or -not $script:DirectDistro.BringInstaller) {
        return "Only available for the choice Linux Mint 27."
    }
    # Windows sees less than what is installed: accept 5.4 GB and more as 6
    $memoryGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 1)
    if ($memoryGB -lt $script:MinMemoryGB * 0.9) {
        return "It needs $($script:MinMemoryGB) GB of memory, this computer has $memoryGB GB."
    }
    $disk = Get-Disk -Number $script:CDriveInfo.DiskNumber
    if ($disk.PartitionStyle -ne "GPT") { return "The disk does not use GPT." }
    if ($disk.Size -lt $script:DirectMinLinuxGB * 1GB) { return "The disk is too small." }
    return ""
}

function Confirm-EraseDisk {
    # Name the disk and what is on it, and ask for an explicit yes
    param($Disk, [string]$DistroName)
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = "Erase the entire disk?"
    $dialog.ClientSize = New-Object System.Drawing.Size(600, 400)
    $dialog.StartPosition = "CenterParent"
    $dialog.FormBorderStyle = "FixedDialog"
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Font = New-Object System.Drawing.Font("Segoe UI", 9)

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Erase " + ($Disk.Label -replace " - Free: .*$", "") + "?"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 11, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::DarkRed
    $title.Location = New-Object System.Drawing.Point(16, 12)
    $title.Size = New-Object System.Drawing.Size(568, 44)
    $dialog.Controls.Add($title)

    $text = New-Object System.Windows.Forms.Label
    $text.Text = "Windows, all programs and all files on this disk will be deleted:"
    $text.Location = New-Object System.Drawing.Point(16, 60)
    $text.Size = New-Object System.Drawing.Size(568, 20)
    $dialog.Controls.Add($text)

    $layout = New-Object System.Windows.Forms.TextBox
    $layout.Multiline = $true
    $layout.ReadOnly = $true
    $layout.TabStop = $false
    $layout.ScrollBars = "Vertical"
    $layout.Font = New-Object System.Drawing.Font("Consolas", 9)
    $layout.Text = (Get-DiskLayoutText -DiskNumber $Disk.Number) -join "`r`n"
    $layout.Location = New-Object System.Drawing.Point(16, 84)
    $layout.Size = New-Object System.Drawing.Size(568, 150)
    $dialog.Controls.Add($layout)

    $after = New-Object System.Windows.Forms.Label
    $after.Text = "$DistroName will be the only system on it. This cannot be undone.`n`n" +
        "Copy your files to another disk first, and keep the computer plugged in."
    $after.Location = New-Object System.Drawing.Point(16, 244)
    $after.Size = New-Object System.Drawing.Size(568, 54)
    $dialog.Controls.Add($after)

    $check = New-Object System.Windows.Forms.CheckBox
    $check.Text = "Yes, delete Windows and everything else on disk $($Disk.Number)"
    $check.Location = New-Object System.Drawing.Point(16, 304)
    $check.Size = New-Object System.Drawing.Size(568, 24)
    $dialog.Controls.Add($check)

    $erase = New-Object System.Windows.Forms.Button
    $erase.Text = "Erase disk and install"
    $erase.Enabled = $false
    $erase.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $erase.Location = New-Object System.Drawing.Point(284, 350)
    $erase.Size = New-Object System.Drawing.Size(170, 34)
    $dialog.Controls.Add($erase)
    $check.Add_CheckedChanged({ $erase.Enabled = $check.Checked }.GetNewClosure())

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "Cancel"
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cancel.Location = New-Object System.Drawing.Point(464, 350)
    $cancel.Size = New-Object System.Drawing.Size(120, 34)
    $dialog.Controls.Add($cancel)
    $dialog.CancelButton = $cancel
    $dialog.ActiveControl = $cancel

    $answer = $dialog.ShowDialog()
    $dialog.Dispose()
    return ($answer -eq [System.Windows.Forms.DialogResult]::OK)
}

function Undo-EraseStart {
    # Take back a prepared restart that would erase the disk: the next start is Windows again
    param([string]$DistroName)
    Remove-Item "$($script:NewDrive)\ulli\install.json" -Force -ErrorAction SilentlyContinue
    if (Test-Path "$($script:NewDrive)\ulli\install.json") {
        Log-Message "The answers on $($script:NewDrive) could not be deleted. Do not start the computer from that partition." -Error
    }
    & bcdedit.exe /deletevalue "{fwbootmgr}" bootsequence 2>&1 | Out-Null
    Remove-StaleBootEntries -Description $DistroName
    try {
        # Give C: the space of the image partition back
        Remove-Partition -DriveLetter $script:NewDrive.TrimEnd(':') -Confirm:$false -ErrorAction Stop
        $largest = (Get-PartitionSupportedSize -DriveLetter C -ErrorAction Stop).SizeMax
        Resize-Partition -DriveLetter C -Size $largest -ErrorAction Stop
        Log-Message "The partition for the image was removed and C: has its space back."
    } catch {
        Log-Message "C: could not be enlarged again: $_" -Error
    }
}

function Convert-PlanText {
    # Describe the plan for a system that ULLI installs itself
    param([string]$Text)
    $name = $script:DirectDistro.Name
    $Text = $Text -replace "FAT32 boot partition \(LINUX_LIVE\)", "partition for the image, later the EFI partition,"
    $Text = $Text -replace "LINUX_LIVE \(FAT32\)    ", "$name image + EFI"
    $Text = $Text -replace "\[Unallocated - Linux\]", $name.PadRight(21)
    $Text = $Text -replace "<-- for Linux installer", "<-- the new system"
    $Text = $Text -replace "<-- (.*) live boot", "<-- starts the installation"
    $Text = $Text -replace "Leave (.*?) unallocated for Linux( installation)?", "Create a partition of `$1 for $name"
    $Text = $Text -replace "Remaining (.*?) stays unallocated for Linux", "Create a partition for $name in the remaining `$1"
    $Text = $Text -replace "Remaining unallocated space (on Disk \d+) available for Linux", "Create a partition for $name in the remaining space `$1"
    return $Text -replace "Configure UEFI boot entry for .*", "Restart: $name installs itself without questions, then starts"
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
        [string]$BootDriveLetter,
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
    $bootDrive = "${BootDriveLetter}:"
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

    if ($customRadio.Checked -and (-not $script:CustomIsoPath -or -not (Test-Path -LiteralPath $script:CustomIsoPath))) {
        Log-Message "Select an ISO file first, with 'Browse...'." -Error
        Set-Status "Select an ISO file"
        return
    }

    $distro = Get-SelectedDistro
    $distroName = $distro.Name

    # Some systems are installed completely from here: find the image, then ask for the account
    $script:DirectDistro = Get-DirectDistro
    $script:DirectInstall = [bool]$script:DirectDistro
    $script:MinPartitionSizeGB = 7
    $script:MinFreeLinuxGB = 1
    $account = $null
    $localIso = $null
    if ($script:DirectInstall) {
        $distroName = $script:DirectDistro.Name
        $script:MinPartitionSizeGB = $script:DirectDistro.ImagePartitionGB
        $script:MinFreeLinuxGB = $script:DirectMinLinuxGB
        $refindCheck.Checked = $false
        if (-not $customRadio.Checked) {
            $localIso = Find-LocalIso -Filename $distro.IsoFilename
            if (-not $localIso -and $distro.Mirrors.Count -eq 0) {
                Log-Message "$($distro.IsoFilename) was not found." -Error
                Log-Message "Put it next to ULLI or in Downloads, or choose 'Use existing ISO file' and select it." -Error
                return
            }
        }
        $problem = Get-SecureBootProblem -DistroName $distroName
        if ($problem) {
            Log-Message ($problem -replace "`n`n", " ") -Error
            Set-Status "Secure Boot does not accept this system"
            [System.Windows.Forms.MessageBox]::Show($problem, "Secure Boot would stop this installation",
                [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
            return
        }
        try {
            $account = Show-AccountDialog
        } catch {
            Log-Message "$_" -Error
            return
        }
        if (-not $account) {
            Log-Message "Installation cancelled by user."
            Set-Status "Ready to install"
            return
        }
    }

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
    # Erasing the Windows disk starts like an installation next to Windows, but only needs space for the image
    $eraseAll = ($selectedStrategy -eq "erase_all")
    if ($eraseAll) {
        $selectedStrategy = "shrink_all"
        $linuxSizeGB = 0.1
    }
    $marginGB = if ($eraseAll) { 1 } else { 10 }
    $useRefind = $planResult.UseRefind
    $refindGB = if ($useRefind) { 0.1 } else { 0 }
    $totalNeededGB = $linuxSizeGB + $script:MinPartitionSizeGB + $refindGB
    $refindNote = if ($useRefind) { ", rEFInd: yes" } else { "" }
    Log-Message "Disk plan approved. Strategy: $selectedStrategy, Target disk: $targetDiskNumber, Linux size: $linuxSizeGB GB$refindNote"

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
            $script:IsoPath = if ($localIso) { $localIso } else { Join-Path $env:TEMP $distro.IsoFilename }
            Log-Message "Selected distribution: $distroName"
        }

        if ($selectedStrategy -eq "wipe_disk" -and (Test-Path $script:IsoPath)) {
            $isoLetter = (Get-Item $script:IsoPath).PSDrive.Name
            $isoPartition = Get-Partition -DriveLetter $isoLetter -ErrorAction SilentlyContinue
            if ($isoPartition -and $isoPartition.DiskNumber -eq $targetDiskNumber) {
                Log-Message "The ISO file is on the disk that would be erased. Move it to another disk first." -Error
                return
            }
        }

        # Check space (only if we're shrinking C:)
        if ($selectedStrategy -eq "shrink_all") {
            if ($script:CDriveInfo.FreeGB -lt ($totalNeededGB + $marginGB)) {
                Log-Message "Error: Not enough free space on C: to shrink!" -Error
                Log-Message "Need: $($totalNeededGB + $marginGB) GB free on C:" -Error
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
            $minNeededFreeGB = $script:MinPartitionSizeGB + $refindGB + $script:MinFreeLinuxGB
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
        if ($localIso) {
            Log-Message "Found $localIso"
            Set-Status "Verifying ISO integrity..."
            if ((Get-FileHash -Path $localIso -Algorithm SHA256).Hash -ne $distro.Checksum) {
                Log-Message "The file is damaged or a different version. Nothing was changed." -Error
                Log-Message "Choose 'Use existing ISO file' to install it anyway." -Error
                return
            }
            Log-Message "[PASS] Checksum verification PASSED"
        } elseif (-not $customRadio.Checked) {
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

            # Create boot partition (7 GB)
            Log-Message "Creating $($script:MinPartitionSizeGB) GB boot partition..."
            Set-Status "Creating boot partition..."
            try {
                $bootPartition = New-Partition -DiskNumber $targetDiskNumber `
                    -Size ([int64]($script:MinPartitionSizeGB * 1GB)) `
                    -AssignDriveLetter `
                    -ErrorAction Stop

                Start-Sleep -Seconds 2
                $driveLetter = $bootPartition.DriveLetter

                if (-not $driveLetter) {
                    $bootPartition | Add-PartitionAccessPath -AssignDriveLetter -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 2
                    $bootPartition = Get-Partition -DiskNumber $targetDiskNumber -PartitionNumber $bootPartition.PartitionNumber
                    $driveLetter = $bootPartition.DriveLetter
                }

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
            catch {
                Log-Message "Failed to create boot partition: $_" -Error
                return
            }

            # Create rEFInd partition if enabled (wipe_disk)
            if ($useRefind) {
                Start-Sleep -Seconds 2
                $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber |
                    Where-Object { $_.DriveLetter -eq $driveLetter } | Select-Object -First 1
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
            Log-Message "  Partition 1: LINUX_LIVE ($($script:MinPartitionSizeGB) GB, ${driveLetter}:)"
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
            Log-Message "This will create space for Linux: $linuxSizeGB GB and boot partition: $($script:MinPartitionSizeGB) GB..."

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
                $bootSizeGB = $script:MinPartitionSizeGB
                Log-Message $(if ($eraseAll) { "This will create space for the image: $bootSizeGB GB..." }
                    else { "This will create space for Linux: $linuxSizeGB GB and boot partition: $bootSizeGB GB..." })
            } else {
                Log-Message "This will create $linuxSizeGB GB of space for Linux installation..."
                Log-Message "The $script:MinPartitionSizeGB GB boot partition will use existing unallocated space."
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
        Log-Message "Creating $script:MinPartitionSizeGB GB boot partition on Disk $targetDiskNumber..."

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

            $bootPartitionSize = [int64]($script:MinPartitionSizeGB * 1GB)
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
                throw "No unallocated gap large enough for the $script:MinPartitionSizeGB GB boot partition"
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

            $bootPartitionSize = [int64]($script:MinPartitionSizeGB * 1GB)
            $offsetMB = [int64]([Math]::Floor($bootPartitionOffset / 1MB))
            $sizeMB = [int64]($script:MinPartitionSizeGB * 1024)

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

                    $fillerSize = [int64]($gapSize - ($script:MinPartitionSizeGB * 1GB) - (1GB))
                    $fillerSizeGB = [math]::Round($fillerSize / 1GB, 2)

                    if ($fillerSize -gt 0) {
                        Log-Message "Attempting workaround: Creating filler partition of $fillerSizeGB GB"

                        try {
                            $fillerPartition = New-Partition -DiskNumber $targetDiskNumber `
                                -Size $fillerSize `
                                -ErrorAction Stop

                            Log-Message "Filler partition created. Now creating boot partition..."

                            $bootPartition = New-Partition -DiskNumber $targetDiskNumber `
                                -Size ($script:MinPartitionSizeGB * 1GB) `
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
                        -Size ($script:MinPartitionSizeGB * 1GB) `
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

                $targetSize = [int64]($script:MinPartitionSizeGB * 1GB)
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

            if (-not $driveLetter) {
                throw "Failed to get drive letter for boot partition"
            }

            Log-Message "Formatting boot partition as FAT32..."

            $volumeLabel = "LINUX_LIVE"

            Format-Volume -DriveLetter $driveLetter `
                -FileSystem FAT32 `
                -NewFileSystemLabel $volumeLabel `
                -Confirm:$false `
                -ErrorAction Stop

            Log-Message "Boot partition created and assigned to ${driveLetter}:"
            $script:NewDrive = "${driveLetter}:"
            $script:VolumeLabel = $volumeLabel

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
                $bootPartInfo = Get-Partition -DiskNumber $targetDiskNumber |
                    Where-Object { $_.DriveLetter -eq $driveLetter } | Select-Object -First 1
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

        # Windows starts to encrypt the partition right after formatting: stop that before copying
        try {
            Start-Sleep -Seconds 3
            Disable-StartPartitionEncryption -DriveLetter $script:NewDrive
        } catch {
            Log-Message "$_" -Error
            Log-Message "The computer could not start from the new partition. The start-up settings were not changed." -Error
            return
        }

        # The rest of the space becomes the partition of the new system
        if ($script:DirectInstall) {
            try {
                $bootLetter = $script:NewDrive.TrimEnd(':')
                $bootGuid = "$((Get-Partition -DriveLetter $bootLetter).Guid)".Trim("{}").ToLower()
                if ($eraseAll) {
                    # The installer erases this disk and no other: its identifier, one partition as a second proof, its size
                    $disk = Get-Disk -Number $script:CDriveInfo.DiskNumber
                    $account.erase_disk = @{
                        id        = "$($disk.Guid)".Trim("{}").ToLower()
                        partition = "$((Get-Partition -DriveLetter C).Guid)".Trim("{}").ToLower()
                        size      = [int64]$disk.Size
                        medium    = $bootGuid
                    }
                    if ($account.erase_disk.id.Length -ne 36 -or $account.erase_disk.partition.Length -ne 36 -or $bootGuid.Length -ne 36) {
                        throw "Windows did not return the identifiers of the disk."
                    }
                } else {
                $rootPartition = New-LinuxRootPartition -DiskNumber $targetDiskNumber -BootDriveLetter $bootLetter
                $account.root_partuuid = "$($rootPartition.Guid)".Trim("{}").ToLower()
                $account.efi_partuuid = $bootGuid
                }
                if (-not $eraseAll -and ($account.root_partuuid.Length -ne 36 -or $account.efi_partuuid.Length -ne 36)) {
                    throw "Windows did not return the identifiers of the new partitions."
                }
            } catch {
                Log-Message "Failed to create the $distroName partition: $_" -Error
                return
            }
        }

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
        catch {
            Log-Message "Error during file copy: $_" -Error
            return
        }
        finally {
            Dismount-DiskImage -ImagePath $script:IsoPath
        }

        # The image finds these answers after the restart and installs itself
        if ($script:DirectInstall) {
            try {
                $windowsEsp = Get-Partition -DiskNumber $script:CDriveInfo.DiskNumber |
                    Where-Object { $_.GptType -eq '{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}' } | Select-Object -First 1
                if ($windowsEsp) { $account.starter_partuuid = "$($windowsEsp.Guid)".Trim("{}").ToLower() }
                if ($script:DirectDistro.BringInstaller) {
                    Add-MintInstaller -Drive $script:NewDrive -Account $account -FromMemory:$eraseAll
                } else {
                    [System.IO.File]::WriteAllText("$($script:NewDrive)\curcumaos-install.json",
                        ($account | ConvertTo-Json), (New-Object System.Text.UTF8Encoding($false)))
                }
                Log-Message "Account and settings saved for the installation."
            } catch {
                Log-Message "Could not save the settings: $_" -Error
                return
            }
        }

        # An image from "Use existing ISO file": its boot menu tells which family it belongs to
        if ($customRadio.Checked -and -not $script:DirectInstall) {
            $distro.Keyword = Get-LiveImageFamily -Drive $script:NewDrive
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
            $bootDriveLetter = $script:NewDrive.TrimEnd(':')
            $refindInstalled = Install-Refind `
                -RefindDriveLetter $script:RefindDriveLetter `
                -BootDriveLetter $bootDriveLetter `
                -DistroLabel $distroName
            if (-not $refindInstalled) {
                Log-Message "Warning: rEFInd installation failed. Falling back to direct boot." -Error
                $useRefind = $false
            }
        }

        # Check again before the start-up settings change: nothing may start from an encrypted partition
        try {
            Disable-StartPartitionEncryption -DriveLetter $script:NewDrive
            if ($useRefind -and $script:RefindDriveLetter) {
                Disable-StartPartitionEncryption -DriveLetter $script:RefindDriveLetter
            }
        } catch {
            Log-Message "$_" -Error
            Log-Message "The computer could not start from the new partition. The start-up settings were not changed." -Error
            return
        }

        # An earlier attempt may have left a boot partition with the same files. The boot loader
        # takes the first one it finds, so make the old one unrecognizable
        if ($script:DirectInstall) {
            foreach ($volume in (Get-Volume | Where-Object { $_.DriveLetter -and $_.FileSystemLabel -eq "LINUX_LIVE" })) {
                $oldDrive = "$($volume.DriveLetter):"
                if ($oldDrive -eq $script:NewDrive -or -not (Test-Path "$oldDrive\.disk\info")) { continue }
                if ((Get-Content "$oldDrive\.disk\info" -Raw) -notmatch "CurcumaOS" -and -not (Test-Path "$oldDrive\ulli")) {
                    # A live system in use: leave it alone
                    Log-Message "$oldDrive holds another live system. The computer could start that one instead." -Error
                    Log-Message "Delete that partition, then start again. The start-up settings were not changed." -Error
                    return
                }
                try {
                    Remove-Item "$oldDrive\curcumaos-install.json", "$oldDrive\ulli\install.json" -Force -ErrorAction SilentlyContinue
                    Rename-Item -LiteralPath "$oldDrive\.disk" -NewName ".disk-old" -Force -ErrorAction Stop
                    Log-Message "$oldDrive is left over from an earlier attempt. It is not used any more and can be deleted."
                } catch {
                    Log-Message "$oldDrive is left over from an earlier attempt and could not be deactivated: $_" -Error
                    Log-Message "Delete that partition, then start again. The start-up settings were not changed." -Error
                    return
                }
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
        $needEspBoot = ($selectedStrategy -eq "wipe_disk") -or $autoRestartCheck.Checked -or $script:DirectInstall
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

        if ($autoRestartCheck.Checked -or $script:DirectInstall) {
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
                            -DevicePartition $script:EspDrive -EfiPath $espEfiPath -Once:$eraseAll
                    }

                    if (-not $bootCreated) {
                        $bootDeviceDrive = $script:NewDrive
                        Log-Message "Creating firmware boot entry on partition: $bootDeviceDrive"
                        $bootCreated = New-UefiBootEntry -DistroName $distroName `
                            -DevicePartition $bootDeviceDrive -EfiPath "\EFI\BOOT\BOOTx64.EFI" -Once:$eraseAll
                    }

                    if (-not $bootCreated -and $eraseAll) {
                        Log-Message "The firmware did not accept the entry for the next start. Nothing was erased." -Error
                        Undo-EraseStart -DistroName $distroName
                        return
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
        Log-Message $(if ($eraseAll) { "Ready: the restart erases disk $targetDiskNumber and installs $distroName" } elseif ($script:DirectInstall) { "Ready: a restart begins the unattended installation" } else { "Installation Complete!" })
        Log-Message "====================================="
        Log-Message "$distroName boot partition created at drive $script:NewDrive"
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
        if ($script:DirectInstall) {
            Log-Message "After the restart $distroName installs itself without questions, then starts."
            Log-Message "Keep the computer plugged in until you see the login screen."
        } else {
            Log-Message "The unallocated space is ready for $distroName installation."
            Log-Message "The installer will automatically detect and use this space."
        }
        Log-Message ""

        if ($useRefind -and $script:RefindDriveLetter) {
            Log-Message ""
            Log-Message "rEFInd boot manager has been installed and set as the default UEFI boot entry."
            Log-Message ""
        }

        if ($autoRestartCheck.Checked -or $eraseAll) {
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

        Set-Status $(if ($script:DirectInstall) { "Restart to finish the installation" } else { "Installation complete!" })

        # Delete ISO if requested
        if ($deleteIsoCheck.Checked -and -not $customRadio.Checked -and
                (Split-Path -Parent $script:IsoPath) -eq $env:TEMP.TrimEnd('\')) {
            try {
                Remove-Item $script:IsoPath -Force
                Log-Message "ISO file deleted."
            }
            catch {
                Log-Message "Could not delete ISO file."
            }
        }

        # Auto-restart if enabled
        if ($autoRestartCheck.Checked -or $eraseAll) {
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
            $countdownNote = if ($eraseAll) { "Then disk $targetDiskNumber is ERASED, Windows included,`nand $distroName is installed." }
                else { "UEFI boot priority has been configured.`nThe system will boot directly into $distroName." }
            $countdownLabel.Text = "System will restart in 30 seconds...`n`n$countdownNote"
            $countdownLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10)
            $countdownLabel.Location = New-Object System.Drawing.Point(20, 20)
            $countdownLabel.Size = New-Object System.Drawing.Size(380, 90)
            $countdownLabel.TextAlign = "MiddleCenter"
            $countdownForm.Controls.Add($countdownLabel)

            $cancelButton = New-Object System.Windows.Forms.Button
            $cancelButton.Text = if ($eraseAll) { "Cancel, erase nothing" } else { "Cancel Restart" }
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
                $countdownLabel.Text = "System will restart in $script:CountdownSeconds seconds...`n`n$countdownNote"

                if ($script:CountdownSeconds -le 0) {
                    $timer.Stop()
                    $countdownForm.Close()
                }
            })

            $timer.Start()
            $countdownForm.ShowDialog()
            $timer.Stop()
            # Closing the window in another way must not erase a disk either
            if ($eraseAll -and $script:CountdownSeconds -gt 0) { $script:CancelRestart = $true }

            if (-not $script:CancelRestart) {
                Log-Message "Restarting system..."
                Start-Sleep -Seconds 2
                Restart-Computer -Force
            } else {
                Log-Message "Restart cancelled by user"
                if ($eraseAll) {
                    Undo-EraseStart -DistroName $distroName
                    Log-Message "Nothing was erased. The next start is Windows, as usual."
                    Set-Status "Cancelled"
                } else {
                Log-Message "You can restart manually when ready"
                }
            }
        }
    }
    catch {
        Log-Message "Installation error: $_" -Error
        Set-Status "Installation failed!"
    }
    finally {
        $script:IsRunning = $false
        Set-UILocked $false
    }
}

# Event handlers
function Update-RefindOption {
    # rEFInd starts live systems, which a direct installation does not need
    $direct = Test-DirectInstall
    if ($direct) { $refindCheck.Checked = $false }
    $refindCheck.Enabled = -not $direct
}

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
    } else {
        $customIsoTextbox.Enabled = $false
        $browseButton.Enabled = $false
    }
    Update-RefindOption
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
        Update-RefindOption
    }
})

# Initialize
Update-DiskInfo
Update-RefindOption

# Show form
$form.ShowDialog() | Out-Null
