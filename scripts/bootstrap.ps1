#Requires -RunAsAdministrator
$ErrorActionPreference = "Stop"
$ConfirmPreference = "None"
$ProgressPreference = "SilentlyContinue"

$StatusPath = "C:\bootstrap-status.json"
$LockPath = "C:\bootstrap.lock"
$LogPath = "C:\bootstrap.log"

if (Test-Path $LockPath) {
    throw "Bootstrap lock already exists at $LockPath. Another instance may be running."
}

$status = [ordered]@{
    state                                 = "running"
    started_at                            = (Get-Date).ToUniversalTime().ToString("o")
    finished_at                           = $null
    needs_reboot                          = $false
    autologon_limited_to_one              = $true
    initial_password_active_until_rotated = $true
    error                                 = $null
    phases                                = [ordered]@{}
}

function Save-Status {
    $status | ConvertTo-Json -Depth 4 | Set-Content -Path $StatusPath -Encoding UTF8
}

function Invoke-Installer {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string]$ArgumentList = "",
        [int[]]$SuccessCodes = @(0, 3010)
    )
    $proc = Start-Process -FilePath $FilePath -ArgumentList $ArgumentList -Wait -PassThru -NoNewWindow
    if ($SuccessCodes -notcontains $proc.ExitCode) {
        throw "Installer '$FilePath' exited with code $($proc.ExitCode)."
    }
    if ($proc.ExitCode -eq 3010) {
        $script:status.needs_reboot = $true
    }
    return $proc.ExitCode
}

New-Item -ItemType File -Path $LockPath -Force | Out-Null
Save-Status
Start-Transcript -Path $LogPath -Append

try {
    Write-Host "==> Starting Windows 11 Dev VM bootstrap..."

    # Load non-secret bootstrap config from UNATTEND volume if present
    $cfg = [PSCustomObject]@{
        vm_user                = $env:USERNAME
        enable_ssh             = $true
        enable_rdp             = $true
        allowed_subnet         = "192.168.122.0/24"
        run_windows_update     = $true
        reboot_after_bootstrap = $true
    }
    $unattendDrive = Get-Volume | Where-Object { $_.FileSystemLabel -eq "UNATTEND" } | Select-Object -First 1
    if ($unattendDrive -and $unattendDrive.DriveLetter) {
        $cfgPath = Join-Path ($unattendDrive.DriveLetter + ":\") "bootstrap-config.json"
        if (Test-Path $cfgPath) {
            $loaded = Get-Content -Path $cfgPath -Raw | ConvertFrom-Json
            foreach ($prop in $loaded.PSObject.Properties) {
                $cfg | Add-Member -NotePropertyName $prop.Name -NotePropertyValue $prop.Value -Force
            }
        }
    }

    # 1. VirtIO guest tools & QEMU Guest Agent
    $virtioDrive = Get-Volume | Where-Object { $_.FileSystemLabel -like "virtio-win*" } | Select-Object -First 1
    if (-not $virtioDrive -or -not $virtioDrive.DriveLetter) {
        throw "VirtIO driver ISO (virtio-win*) is not attached or has no drive letter."
    }
    $virtioRoot = $virtioDrive.DriveLetter + ":\"
    $guestTools = Join-Path $virtioRoot "virtio-win-guest-tools.exe"
    $gtMsi = Join-Path $virtioRoot "virtio-win-gt-x64.msi"
    $gaMsi = Join-Path $virtioRoot "guest-agent\qemu-ga-x86_64.msi"

    if (Test-Path $guestTools) {
        Write-Host "==> Installing virtio-win-guest-tools.exe..."
        Invoke-Installer -FilePath $guestTools -ArgumentList "/install /quiet /norestart" | Out-Null
    } elseif (Test-Path $gtMsi) {
        Write-Host "==> Installing virtio-win-gt-x64.msi..."
        Invoke-Installer -FilePath "msiexec.exe" -ArgumentList "/i `"$gtMsi`" /qn /norestart" | Out-Null
        if (-not (Get-Service -Name "QEMU-GA" -ErrorAction SilentlyContinue) -and (Test-Path $gaMsi)) {
            Write-Host "==> Installing qemu-ga-x86_64.msi..."
            Invoke-Installer -FilePath "msiexec.exe" -ArgumentList "/i `"$gaMsi`" /qn /norestart" | Out-Null
        }
    } else {
        throw "No VirtIO guest installer found on $virtioRoot."
    }

    $gaSvc = Get-Service -Name "QEMU-GA" -ErrorAction SilentlyContinue
    if (-not $gaSvc) {
        throw "QEMU-GA service was not installed."
    }
    if ($gaSvc.Status -ne "Running") {
        Start-Service -Name "QEMU-GA"
    }
    $status.phases["virtio"] = "ok"
    Save-Status

    # 2. Remote access: SSH (configurable + subnet-scoped)
    if ($cfg.enable_ssh) {
        Write-Host "==> Configuring OpenSSH Server (allowed subnet: $($cfg.allowed_subnet))..."
        $cap = Get-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
        if ($cap.State -ne "Installed") {
            $res = Add-WindowsCapability -Online -Name "OpenSSH.Server~~~~0.0.1.0"
            if ($res.RestartNeeded) { $status.needs_reboot = $true }
        }
        Set-Service -Name sshd -StartupType Automatic
        Start-Service -Name sshd

        $sshRuleName = "win11-dev-vm-OpenSSH-In"
        $existingSshRule = Get-NetFirewallRule -Name $sshRuleName -ErrorAction SilentlyContinue
        if ($existingSshRule) {
            Set-NetFirewallRule -Name $sshRuleName -Enabled True -RemoteAddress $cfg.allowed_subnet | Out-Null
        } else {
            New-NetFirewallRule -Name $sshRuleName -DisplayName "OpenSSH Server (Scoped)" `
                -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 22 `
                -RemoteAddress $cfg.allowed_subnet | Out-Null
        }

        $hasAuthorizedKey = $false
        if ($unattendDrive -and $unattendDrive.DriveLetter) {
            $pubKeySrc = Join-Path ($unattendDrive.DriveLetter + ":\") "authorized_keys"
            if (Test-Path $pubKeySrc) {
                $adminKeys = "C:\ProgramData\ssh\administrators_authorized_keys"
                Copy-Item $pubKeySrc $adminKeys -Force
                icacls.exe $adminKeys /inheritance:r /grant "Administrators:F" /grant "SYSTEM:F" | Out-Null

                $userSshDir = "C:\Users\$($cfg.vm_user)\.ssh"
                New-Item -ItemType Directory -Path $userSshDir -Force | Out-Null
                $userKeys = Join-Path $userSshDir "authorized_keys"
                Copy-Item $pubKeySrc $userKeys -Force
                icacls.exe $userKeys /inheritance:r /grant "$($cfg.vm_user):F" /grant "SYSTEM:F" | Out-Null
                $hasAuthorizedKey = $true
            }
        }
        if ($hasAuthorizedKey) {
            $status.phases["ssh"] = "enabled ($($cfg.allowed_subnet), key-installed)"
        } else {
            Write-Warning "No authorized_keys file found on UNATTEND ISO; OpenSSH remains password-authenticated within $($cfg.allowed_subnet)."
            $status.phases["ssh"] = "warn (password-only; no authorized_keys provided)"
        }
    } else {
        Write-Host "==> OpenSSH Server disabled by bootstrap-config.json."
        $status.phases["ssh"] = "disabled"
    }
    Save-Status

    # 3. Remote access: RDP (configurable + subnet-scoped)
    $rdpRuleName = "win11-dev-vm-RDP-In"
    if ($cfg.enable_rdp) {
        Write-Host "==> Configuring RDP firewall rule (allowed subnet: $($cfg.allowed_subnet))..."
        Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" -Name "fDenyTSConnections" -Value 0
        $existingRdpRule = Get-NetFirewallRule -Name $rdpRuleName -ErrorAction SilentlyContinue
        if ($existingRdpRule) {
            Set-NetFirewallRule -Name $rdpRuleName -Enabled True -RemoteAddress $cfg.allowed_subnet | Out-Null
        } else {
            New-NetFirewallRule -Name $rdpRuleName -DisplayName "Remote Desktop (Scoped)" `
                -Enabled True -Direction Inbound -Protocol TCP -Action Allow -LocalPort 3389 `
                -RemoteAddress $cfg.allowed_subnet | Out-Null
        }
        $status.phases["rdp"] = "enabled ($($cfg.allowed_subnet))"
    } else {
        Write-Host "==> Disabling RDP..."
        Set-ItemProperty -Path "HKLM:\System\CurrentControlSet\Control\Terminal Server" -Name "fDenyTSConnections" -Value 1
        if (Get-NetFirewallRule -Name $rdpRuleName -ErrorAction SilentlyContinue) {
            Disable-NetFirewallRule -Name $rdpRuleName | Out-Null
        }
        $status.phases["rdp"] = "disabled"
    }
    Save-Status

    # 4. WSL2 & Virtual Machine Platform
    Write-Host "==> Ensuring WSL2 and VirtualMachinePlatform features are enabled..."
    foreach ($feat in @("Microsoft-Windows-Subsystem-Linux", "VirtualMachinePlatform")) {
        $fState = (Get-WindowsOptionalFeature -Online -FeatureName $feat).State
        if ($fState -ne "Enabled") {
            $fRes = Enable-WindowsOptionalFeature -Online -FeatureName $feat -NoRestart
            if ($fRes.RestartNeeded) { $status.needs_reboot = $true }
        }
    }
    $status.phases["wsl2"] = "ok"
    Save-Status

    # 4b. VirtIO-FS service check (requires WinFsp on guest to auto-mount)
    $vfsSvc = Get-Service -Name "VirtioFsSvc" -ErrorAction SilentlyContinue
    if ($vfsSvc) {
        if ($vfsSvc.Status -ne "Running") {
            try { Start-Service -Name "VirtioFsSvc" } catch { Write-Warning "VirtioFsSvc start failed (WinFsp may be missing): $_" }
        }
        $vfsSvc = Get-Service -Name "VirtioFsSvc" -ErrorAction SilentlyContinue
        $status.phases["virtiofs"] = $vfsSvc.Status.ToString()
    } else {
        $status.phases["virtiofs"] = "not_installed (install WinFsp to mount 'winbearable')"
    }
    Save-Status

    # 5. Developer tooling (uv, Git)
    New-Item -ItemType Directory -Path "C:\dev" -Force | Out-Null
    $uvBin = "C:\Users\$($cfg.vm_user)\.local\bin\uv.exe"
    if (-not (Get-Command uv -ErrorAction SilentlyContinue) -and -not (Test-Path $uvBin)) {
        Write-Host "==> Installing uv..."
        irm https://astral.sh/uv/install.ps1 | iex
    }
    if (Get-Command uv -ErrorAction SilentlyContinue) {
        $status.phases["uv"] = "ok ($((uv --version) | Out-String).Trim())"
    } elseif (Test-Path $uvBin) {
        $status.phases["uv"] = "ok ($((& $uvBin --version) | Out-String).Trim())"
    } else {
        throw "uv installation failed."
    }

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        if (Get-Command winget -ErrorAction SilentlyContinue) {
            Write-Host "==> Installing Git via winget..."
            $proc = Start-Process -FilePath "winget" -ArgumentList "install --id Git.Git -e --accept-package-agreements --accept-source-agreements --silent" -Wait -PassThru -NoNewWindow
            if ($proc.ExitCode -ne 0) {
                Write-Warning "winget Git install exited with $($proc.ExitCode)."
                $status.phases["git"] = "warn (exit $($proc.ExitCode))"
            } else {
                $status.phases["git"] = "ok"
            }
        } else {
            $status.phases["git"] = "skipped (winget unavailable)"
        }
    } else {
        $status.phases["git"] = "ok"
    }
    Save-Status

    # 6. Windows Update (deterministic status tracking)
    if ($cfg.run_windows_update) {
        Write-Host "==> Running Windows Update..."
        $psGalleryOriginal = $null
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -ForceBootstrap -Confirm:$false | Out-Null
            $repo = Get-PSRepository -Name PSGallery -ErrorAction SilentlyContinue
            if ($repo) { $psGalleryOriginal = $repo.InstallationPolicy }
            Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue
            if (-not (Get-Module -ListAvailable -Name PSWindowsUpdate)) {
                Install-Module -Name PSWindowsUpdate -RequiredVersion "2.2.1.5" -Force -Confirm:$false
            }
            Import-Module PSWindowsUpdate
            $updates = Get-WindowsUpdate -AcceptAll -Install -IgnoreReboot
            $installedCount = @($updates).Count
            if (Get-WURebootStatus -Silent) { $status.needs_reboot = $true }
            $status.phases["windows_update"] = "ok ($installedCount items)"
        } catch {
            Write-Warning "PSWindowsUpdate failed: $_"
            if (Get-Command UsoClient.exe -ErrorAction SilentlyContinue) {
                Start-Process UsoClient.exe -ArgumentList "StartScan" -Wait
                Start-Process UsoClient.exe -ArgumentList "StartDownload" -Wait
                Start-Process UsoClient.exe -ArgumentList "StartInstall" -Wait
                $status.phases["windows_update"] = "fallback (UsoClient triggered; verify in Settings)"
            } else {
                $status.phases["windows_update"] = "failed ($($_.Exception.Message))"
            }
        } finally {
            if ($psGalleryOriginal) {
                Set-PSRepository -Name PSGallery -InstallationPolicy $psGalleryOriginal -ErrorAction SilentlyContinue
            }
        }
    } else {
        $status.phases["windows_update"] = "skipped"
    }

    $status.state = "completed"
    $status.finished_at = (Get-Date).ToUniversalTime().ToString("o")
    Save-Status
    Write-Host "==> Bootstrap completed (needs_reboot=$($status.needs_reboot))."
} catch {
    $status.state = "failed"
    $status.finished_at = (Get-Date).ToUniversalTime().ToString("o")
    $status.error = $_.Exception.Message
    Save-Status
    Write-Error $_
    exit 1
} finally {
    Remove-Item -Path $LockPath -Force -ErrorAction SilentlyContinue
    try { Stop-Transcript | Out-Null } catch {}
}

if ($status.needs_reboot -and $cfg.reboot_after_bootstrap) {
    Write-Host "==> Rebooting VM to finalize updates/features..."
    Restart-Computer -Force
}
