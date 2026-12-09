$ErrorActionPreference = "Stop"

# Every section is independent. NVIDIA drivers answer "Not supported" for some WMI monitor
# classes, and that error used to end this script early, which also emptied the
# "Display Mode And Monitor EDID" section of support reports (GitHub issue #4).

. (Join-Path $PSScriptRoot "StudioXdrEdid.ps1")

function Write-Table {
    param([Parameter(ValueFromPipeline = $true)] $InputObject)
    begin { $rows = New-Object System.Collections.Generic.List[object] }
    process { if ($null -ne $InputObject) { $rows.Add($InputObject) } }
    end {
        if ($rows.Count -eq 0) {
            Write-Host "(none)"
        }
        else {
            Write-Host ($rows | Format-Table -AutoSize -Wrap | Out-String -Width 240).TrimEnd()
        }
    }
}

Write-Host "== Active video controllers =="
try {
    Get-CimInstance -ClassName Win32_VideoController |
        Select-Object Name,VideoModeDescription,CurrentHorizontalResolution,CurrentVerticalResolution,CurrentRefreshRate,CurrentBitsPerPixel,DriverVersion |
        Write-Table
}
catch {
    Write-Host "Unavailable: $($_.Exception.Message)"
}

Write-Host ""
Write-Host "== Active Studio Display XDR DisplayConfig target =="
$colorStatusScript = Join-Path $PSScriptRoot "Get-StudioXdrColorStatus.ps1"
try {
    if (Test-Path -LiteralPath $colorStatusScript) {
        & $colorStatusScript
    }
    else {
        Write-Host "Get-StudioXdrColorStatus.ps1 not found."
    }
}
catch {
    Write-Host "Unavailable: $($_.Exception.Message)"
}

$presentMonitors = @()
Write-Host ""
Write-Host "== Present monitors =="
try {
    $presentMonitors = @(Get-PnpDevice -Class Monitor -PresentOnly -ErrorAction Stop)
    $presentMonitors | Select-Object FriendlyName,Status,InstanceId | Write-Table
}
catch {
    Write-Host "Unavailable: $($_.Exception.Message)"
}

# What each present monitor's EDID says, and whether an EDID_OVERRIDE replaces it. The tiled
# topology column matters on NVIDIA DisplayPort-to-USB-C paths: drivers before 621.47 do not
# offer 5K @ 120 Hz while that block is present (GitHub issues #5 and #6).
Write-Host ""
Write-Host "== Monitor EDIDs (registry) =="
$edidRows = foreach ($monitor in ($presentMonitors | Where-Object { $_.InstanceId -match "^DISPLAY\\" })) {
    $parameters = "HKLM:\SYSTEM\CurrentControlSet\Enum\$($monitor.InstanceId)\Device Parameters"
    try {
        $edid = (Get-ItemProperty -LiteralPath $parameters -Name EDID -ErrorAction Stop).EDID
        $summary = Get-StudioXdrEdidSummary -Edid $edid
        $override = Read-StudioXdrEdidOverride -OverridePath (Join-Path $parameters "EDID_OVERRIDE")
        $overrideSummary = if ($override) { Get-StudioXdrEdidSummary -Edid $override } else { $null }
        [pscustomobject]@{
            InstanceId = $monitor.InstanceId
            Edid = if ($summary) { "$($summary.Manufacturer)$($summary.Product) '$($summary.Name)' blocks=$($summary.Blocks) checksums=$(if ($summary.ChecksumsOk) { 'ok' } else { 'BAD' })" } else { "(none)" }
            Tiled = if ($summary) { $summary.TiledTopologyBlock } else { "" }
            Hdr = if ($summary) { $summary.HdrStaticMetadata } else { "" }
            Override = if ($overrideSummary) { "$($overrideSummary.Manufacturer)$($overrideSummary.Product) '$($overrideSummary.Name)' blocks=$($overrideSummary.Blocks) tiled=$($overrideSummary.TiledTopologyBlock) hdr=$($overrideSummary.HdrStaticMetadata)" } else { "none" }
        }
    }
    catch {
        [pscustomobject]@{
            InstanceId = $monitor.InstanceId
            Edid = "Unreadable: $($_.Exception.Message)"
            Tiled = ""
            Hdr = ""
            Override = ""
        }
    }
}
$edidRows | Write-Table

Write-Host ""
Write-Host "== Studio Display XDR USB device =="
try {
    Get-PnpDevice -PresentOnly |
        Where-Object { $_.InstanceId -match "VID_05AC&PID_1116|USB4\\VID_8087&PID_5786" -or $_.FriendlyName -match "Studio Display XDR|Studio Display" } |
        Select-Object Class,FriendlyName,Status,InstanceId |
        Write-Table
}
catch {
    Write-Host "Unavailable: $($_.Exception.Message)"
}

Write-Host ""
Write-Host "== Monitor source modes exposed through WMI =="
try {
    $sourceModes = @(Get-CimInstance -Namespace root\wmi -ClassName WmiMonitorListedSupportedSourceModes -ErrorAction Stop)
    $sourceModes |
        ForEach-Object {
            $name = $_.InstanceName
            $_.MonitorSourceModes | ForEach-Object {
                [pscustomobject]@{
                    InstanceName = $name
                    Width = $_.HorizontalActivePixels
                    Height = $_.VerticalActivePixels
                    VerticalHz = if ($_.VerticalRefreshRateDenominator) {
                        [math]::Round($_.VerticalRefreshRateNumerator / $_.VerticalRefreshRateDenominator, 3)
                    } else {
                        $null
                    }
                    PixelClockMHz = [math]::Round($_.PixelClockRate / 1000000, 3)
                }
            }
        } |
        Sort-Object InstanceName,Width,Height,VerticalHz |
        Write-Table
}
catch {
    Write-Host "Unavailable: $($_.Exception.Message.TrimEnd('.')). NVIDIA drivers often do not implement this WMI class; the DisplayConfig target above is authoritative."
}
