param(
    [string]$EdidPath = "",
    # One or more monitor instance IDs (comma-separated from a .cmd launcher). An instance that
    # is not currently present is accepted when its registry key exists: some NVIDIA drivers
    # switch the XDR between DISPLAY\APPAE42 and DISPLAY\Default_Monitor (GitHub issue #5).
    [string[]]$MonitorInstanceId = @(),
    # Use edid\studio-display-xdr-ae42-no-tiles.bin, the XDR EDID without its DisplayID tiled
    # topology block. Only for NVIDIA DisplayPort-to-USB-C paths on drivers older than 621.47;
    # 621.47 and newer run 5K @ 120 Hz from the display's own EDID (GitHub issues #5 and #6).
    [switch]$NoTiles,
    [switch]$Force
)

$ErrorActionPreference = "Stop"

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw "Run this script from an elevated PowerShell session."
    }
}

function Get-RepoRoot {
    Split-Path -Parent $PSScriptRoot
}

function Get-DisplayRegistryPath([string]$instanceId) {
    $parts = $instanceId -split "\\", 3
    if ($parts.Count -lt 3 -or $parts[0] -ne "DISPLAY") {
        throw "Unexpected monitor instance ID: $instanceId"
    }

    "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY\$($parts[1])\$($parts[2])\Device Parameters"
}

function Backup-MonitorEdids([string]$backupDir) {
    New-Item -ItemType Directory -Force -Path $backupDir | Out-Null
    $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $outFile = Join-Path $backupDir "monitor-edids-$timestamp.json"

    $items = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Enum\DISPLAY" -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -eq "Device Parameters" } |
        ForEach-Object {
            $props = Get-ItemProperty -Path $_.PSPath -ErrorAction SilentlyContinue
            if ($props.EDID) {
                [pscustomobject]@{
                    RegistryPath = $_.Name
                    Length = $props.EDID.Length
                    Product = "{0:X2}{1:X2}" -f $props.EDID[11], $props.EDID[10]
                    Name = ([Text.Encoding]::ASCII.GetString($props.EDID) -replace "[^ -~]", ".")
                    EdidHex = ($props.EDID | ForEach-Object { $_.ToString("X2") }) -join ""
                }
            }
        }

    $items | ConvertTo-Json -Depth 4 | Set-Content -Path $outFile -Encoding ASCII
    $outFile
}

function Find-StudioMonitors {
    $present = @(Get-PnpDevice -Class Monitor -PresentOnly | Where-Object { $_.InstanceId -match "^DISPLAY\\" })

    $requested = @($MonitorInstanceId | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    if ($requested.Count -gt 0) {
        foreach ($id in $requested) {
            $match = $present | Where-Object { $_.InstanceId -ieq $id } | Select-Object -First 1
            if ($match) {
                $match
                continue
            }

            $null = Get-DisplayRegistryPath $id
            if (-not (Test-Path -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\$id")) {
                throw "Requested monitor instance was not found in the registry: $id"
            }

            Write-Warning "$id is not currently present. Writing the override to its registry key anyway."
            [pscustomobject]@{ FriendlyName = "(not present)"; InstanceId = $id }
        }
        return
    }

    if ($present.Count -eq 0) {
        throw "No active monitor devices found."
    }

    # Fallback nodes Windows creates when it cannot read the XDR's EDID come first:
    # DISPLAY\MS_0001 on Thunderbolt/USB4, DISPLAY\Default_Monitor on older NVIDIA drivers over
    # DisplayPort (GitHub issue #5). Then the XDR's own node, for the -NoTiles variant.
    foreach ($pattern in @("^DISPLAY\\MS_0001\\", "^DISPLAY\\Default_Monitor\\", "^DISPLAY\\APPAE42\\")) {
        $match = $present | Where-Object { $_.InstanceId -match $pattern } | Select-Object -First 1
        if ($match) {
            return $match
        }
    }

    if ($present.Count -eq 1) {
        return $present[0]
    }

    if (-not $Force) {
        Write-Host "Multiple monitors are present:"
        $present | Select-Object FriendlyName,InstanceId | Format-Table -AutoSize
        throw "Disconnect other displays or pass -MonitorInstanceId with the Studio Display XDR monitor instance."
    }

    return $present[0]
}

function Install-Override([string]$deviceParametersPath, [byte[]]$edid) {
    if ($edid.Length % 128 -ne 0) {
        throw "EDID length must be a multiple of 128 bytes. Actual length: $($edid.Length)"
    }

    $overridePath = Join-Path $deviceParametersPath "EDID_OVERRIDE"
    New-Item -Path $overridePath -Force | Out-Null

    $blockCount = [int]($edid.Length / 128)
    for ($i = 0; $i -lt $blockCount; $i++) {
        $block = New-Object byte[] 128
        [Array]::Copy($edid, $i * 128, $block, 0, 128)
        New-ItemProperty -Path $overridePath -Name ([string]$i) -PropertyType Binary -Value $block -Force | Out-Null
    }

    $nameBytes = [byte[]](1) + [Text.Encoding]::ASCII.GetBytes("Studio XDR")
    New-ItemProperty -Path $overridePath -Name "CRU_Name" -PropertyType Binary -Value $nameBytes -Force | Out-Null
    New-ItemProperty -Path $overridePath -Name "CRU_Serial_Number" -PropertyType Binary -Value ([byte[]](0)) -Force | Out-Null
    New-ItemProperty -Path $overridePath -Name "CRU_Extensions" -PropertyType Binary -Value ([byte[]](0)) -Force | Out-Null

    # Remove stale numbered block values left over from a previous, longer override.
    # This uses RegistryKey.GetValueNames() instead of "Select-Object -ExpandProperty PSObject",
    # which fails under Windows PowerShell 5.1 with: Property "PSObject" cannot be found (GitHub issue #3).
    # Cleanup failure is not fatal: every override value above has already been written.
    try {
        $key = Get-Item -LiteralPath $overridePath
        $staleNames = @($key.GetValueNames() | Where-Object { $_ -match "^\d+$" -and [int]$_ -ge $blockCount })
        foreach ($name in $staleNames) {
            Remove-ItemProperty -Path $overridePath -Name $name -ErrorAction SilentlyContinue
        }
    }
    catch {
        Write-Warning "The EDID override was written, but stale block cleanup failed: $($_.Exception.Message)"
    }
}

Assert-Admin

$repoRoot = Get-RepoRoot
if ($NoTiles -and $EdidPath) {
    throw "Pass either -NoTiles or -EdidPath, not both."
}
if (-not $EdidPath) {
    $edidFile = if ($NoTiles) { "studio-display-xdr-ae42-no-tiles.bin" } else { "studio-display-xdr-ae42.bin" }
    $EdidPath = Join-Path $repoRoot "edid\$edidFile"
}

if (-not (Test-Path -LiteralPath $EdidPath)) {
    throw "EDID file not found: $EdidPath"
}

$edid = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $EdidPath))
$monitors = @(Find-StudioMonitors)

Write-Host "Selected monitor(s):"
foreach ($monitor in $monitors) {
    Write-Host "  $($monitor.FriendlyName)  $($monitor.InstanceId)"
}
Write-Host "EDID file:"
Write-Host "  $EdidPath"
Write-Host ""

if (-not $NoTiles -and @($monitors | Where-Object { $_.InstanceId -match "^DISPLAY\\APPAE42\\" }).Count -gt 0) {
    Write-Host "Windows already reads this display's own EDID (DISPLAY\APPAE42)." -ForegroundColor Yellow
    Write-Host "On an NVIDIA DisplayPort-to-USB-C cable, update to NVIDIA driver 621.47 or newer before using an override."
    Write-Host "On an older NVIDIA driver, run Install-StudioXdr.cmd -NoTiles instead. See docs\displayport-adapters.md."
    Write-Host ""
}

$backupFile = Backup-MonitorEdids (Join-Path $repoRoot "backups")
Write-Host "Backed up current EDIDs:"
Write-Host "  $backupFile"
Write-Host ""

foreach ($monitor in $monitors) {
    $deviceParametersPath = Get-DisplayRegistryPath $monitor.InstanceId
    Install-Override $deviceParametersPath $edid
    Write-Host "Installed Studio Display XDR EDID override." -ForegroundColor Green
    Write-Host "  Registry key: $deviceParametersPath\EDID_OVERRIDE"
}
Write-Host "  EDID blocks:  $([int]($edid.Length / 128)) ($($edid.Length) bytes)"
Write-Host "  PowerShell:   $($PSVersionTable.PSVersion)"
Write-Host ""
Write-Host "The override takes effect only after a reboot or graphics driver restart."
Write-Host ""
Write-Host "Next steps:"
Write-Host "1. Reboot Windows, or restart the graphics driver."
Write-Host "2. Set display resolution to 5120 x 2880."
Write-Host "3. Set refresh rate to 120 Hz."
Write-Host "4. Run scripts\Enable-StudioXdrHdr.ps1 if HDR is not visible in Settings."
Write-Host ""
Write-Host "If the display stays black after the reboot, see docs\recovery.md for Safe Mode and offline registry recovery."
