#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"

Start-Transcript -Path "C:\bootstrap.log" -Append
Write-Host "==> Starting Windows 11 Dev VM bootstrap for winbearable..."

# 1. Install VirtIO guest tools & QEMU Guest Agent from virtio-win ISO if attached
$virtioDrive = Get-Volume | Where-Object { $_.FileSystemLabel -like "virtio-win*" } | Select-Object -First 1
if ($virtioDrive) {
    $guestTools = Join-Path ($virtioDrive.DriveLetter + ":\") "virtio-win-guest-tools.exe"
    $msi = Join-Path ($virtioDrive.DriveLetter + ":\") "virtio-win-gt-x64.msi"
    if (Test-Path $guestTools) {
        Write-Host "==> Installing virtio-win-guest-tools.exe (includes SPICE vdagent & VirtIO drivers)..."
        Start-Process $guestTools -ArgumentList "/install /quiet /norestart" -Wait
    } elseif (Test-Path $msi) {
        Write-Host "==> Installing virtio-win-gt-x64.msi..."
        Start-Process msiexec.exe -ArgumentList "/i `"$msi`" /qn /norestart" -Wait
    }
    $ga = Join-Path ($virtioDrive.DriveLetter + ":\guest-agent") "qemu-ga-x86_64.msi"
    if (Test-Path $ga) {
        Write-Host "==> Installing qemu-ga-x86_64.msi..."
        Start-Process msiexec.exe -ArgumentList "/i `"$ga`" /qn /norestart" -Wait
    }
}

# 2. Enable OpenSSH Server for easy remote testing from Fedora host
Write-Host "==> Enabling OpenSSH Server..."
Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0 | Out-Null
Set-Service -Name sshd -StartupType Automatic
Start-Service sshd
if (-not (Get-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name "OpenSSH-Server-In-TCP" -DisplayName "OpenSSH Server (sshd)" -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 | Out-Null
}

# Install authorized_keys if provided on UNATTEND ISO
$unattendDrive = Get-Volume | Where-Object { $_.FileSystemLabel -eq "UNATTEND" } | Select-Object -First 1
if ($unattendDrive) {
    $pubKeySrc = Join-Path ($unattendDrive.DriveLetter + ":\") "authorized_keys"
    if (Test-Path $pubKeySrc) {
        $adminKeys = "C:\ProgramData\ssh\administrators_authorized_keys"
        Copy-Item $pubKeySrc $adminKeys -Force
        icacls.exe $adminKeys /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null
    }
}

# 3. Enable WSL2 & Virtual Machine Platform (needed to test winbearable WSL2/Hyper-V features)
Write-Host "==> Enabling WSL2 and VirtualMachinePlatform..."
Enable-WindowsOptionalFeature -Online -FeatureName Microsoft-Windows-Subsystem-Linux -NoRestart | Out-Null
Enable-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -NoRestart | Out-Null

# 4. Install uv and Git via winget if available, otherwise install uv directly
Write-Host "==> Installing uv..."
try {
    irm https://astral.sh/uv/install.ps1 | iex
} catch {
    Write-Warning "uv install failed (check network): $_"
}

Write-Host "==> Installing Git via winget (if available)..."
if (Get-Command winget -ErrorAction SilentlyContinue) {
    winget install --id Git.Git -e --accept-package-agreements --accept-source-agreements --silent
}

# 5. Prepare C:\dev workspace
New-Item -ItemType Directory -Path "C:\dev" -Force | Out-Null

# 6. Force Windows Update on first boot and reboot
Write-Host "==> Running Windows Update (PSWindowsUpdate)..."
$updateRebooted = $false
try {
    $ConfirmPreference = 'None'
    $ProgressPreference = 'SilentlyContinue'
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ForceBootstrap -Confirm:$false | Out-Null
    Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue
    if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
        Install-Module -Name PSWindowsUpdate -Force -Confirm:$false
    }
    Import-Module PSWindowsUpdate
    Get-WindowsUpdate -AcceptAll -Install -IgnoreReboot
    $updateRebooted = $true
} catch {
    Write-Warning "PSWindowsUpdate failed ($_), falling back to UsoClient..."
    if (Get-Command UsoClient.exe -ErrorAction SilentlyContinue) {
        Start-Process UsoClient.exe -ArgumentList "StartScan" -Wait
        Start-Process UsoClient.exe -ArgumentList "StartDownload" -Wait
        Start-Process UsoClient.exe -ArgumentList "StartInstall" -Wait
    }
}

Write-Host "==> Bootstrap complete! Rebooting VM to apply updates, WSL2, and VirtIO drivers..."
Stop-Transcript
Restart-Computer -Force
