param(
    [switch]$RemoveEdidOverride,
    [switch]$RemoveColorProfile,
    [switch]$RemoveProfileFile,
    [switch]$RemoveLibUsbFilter,
    [switch]$RemoveInstalledApp,
    [switch]$KeepInstalledApp,
    [switch]$KeepShortcuts,
    [switch]$KeepStartup,
    [switch]$NoPrompt,
    [string]$InstallRoot = ""
)

$ErrorActionPreference = "Stop"

function Get-RepoRoot {
    Split-Path -Parent $PSScriptRoot
}

function Get-DefaultInstallRoot {
    Join-Path (Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "StudioDisplayXdr") "Support"
}

function Assert-SafeInstallRoot {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        $Path = Get-DefaultInstallRoot
    }

    $base = Join-Path ([Environment]::GetFolderPath("LocalApplicationData")) "StudioDisplayXdr"
    $trimChars = [char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $baseFull = [System.IO.Path]::GetFullPath($base).TrimEnd($trimChars)
    $targetFull = [System.IO.Path]::GetFullPath($Path).TrimEnd($trimChars)
    $prefix = "$baseFull$([System.IO.Path]::DirectorySeparatorChar)"

    if (-not $targetFull.Equals($baseFull, [System.StringComparison]::OrdinalIgnoreCase) -and
        -not $targetFull.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "InstallRoot must be under $baseFull. Refusing to use: $targetFull"
    }

    $targetFull
}

function Write-Step([string]$text) {
    Write-Host ""
    Write-Host "== $text ==" -ForegroundColor Cyan
}

function Confirm-Step([string]$question, [bool]$defaultYes = $true) {
    if ($NoPrompt) {
        return $defaultYes
    }

    $suffix = if ($defaultYes) { "[Y/n]" } else { "[y/N]" }
    $answer = Read-Host "$question $suffix"
    if ([string]::IsNullOrWhiteSpace($answer)) {
        return $defaultYes
    }

    return $answer -match "^(y|yes)$"
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Remove-AppShortcuts {
    $programs = [Environment]::GetFolderPath("Programs")
    $desktop = [Environment]::GetFolderPath("DesktopDirectory")
    $folder = Join-Path $programs "Studio Display XDR"
    $desktopShortcut = Join-Path $desktop "Studio Display XDR.lnk"

    foreach ($path in @($desktopShortcut, (Join-Path $folder "Studio Display XDR.lnk"), (Join-Path $folder "Studio Display XDR Support Report.lnk"), (Join-Path $folder "Studio Display XDR Check Status.lnk"), (Join-Path $folder "Studio Display XDR Check Ambient.lnk"), (Join-Path $folder "Studio Display XDR Check Color.lnk"))) {
        if (Test-Path -LiteralPath $path) {
            Remove-Item -LiteralPath $path -Force
            Write-Host "Removed $path"
        }
    }

    if (Test-Path -LiteralPath $folder) {
        $remaining = @(Get-ChildItem -LiteralPath $folder -Force)
        if ($remaining.Count -eq 0) {
            Remove-Item -LiteralPath $folder -Force
            Write-Host "Removed $folder"
        }
    }
}

function Remove-StartupEntry {
    $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
    if (Test-Path -LiteralPath $runKey) {
        Remove-ItemProperty -LiteralPath $runKey -Name "StudioDisplayXdr" -ErrorAction SilentlyContinue
        Write-Host "Removed HKCU startup entry StudioDisplayXdr if present."
    }
}

function Remove-InstalledAppPackage {
    param([string]$InstallRoot)

    $targetFull = Assert-SafeInstallRoot -Path $InstallRoot
    if (-not (Test-Path -LiteralPath $targetFull)) {
        Write-Host "Installed app folder not found: $targetFull"
        return
    }

    Remove-Item -LiteralPath $targetFull -Recurse -Force
    Write-Host "Removed $targetFull"
}

function Remove-GeneratedColorProfile {
    param([bool]$DeleteFile)

    $source = @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class StudioXdrColorProfileRemoval
{
    const uint QDC_ONLY_ACTIVE_PATHS = 0x00000002;
    const int ERROR_SUCCESS = 0;
    const uint ScopeCurrentUser = 0;

    enum InfoType : uint
    {
        GetSourceName = 1,
        GetTargetName = 2
    }

    [StructLayout(LayoutKind.Sequential)] public struct LUID { public uint LowPart; public int HighPart; }
    [StructLayout(LayoutKind.Sequential)] struct Rational { public uint Numerator; public uint Denominator; }
    [StructLayout(LayoutKind.Sequential)] struct PathSourceInfo { public LUID adapterId; public uint id; public uint modeInfoIdx; public uint statusFlags; }
    [StructLayout(LayoutKind.Sequential)] struct PathTargetInfo { public LUID adapterId; public uint id; public uint modeInfoIdx; public uint outputTechnology; public uint rotation; public uint scaling; public Rational refreshRate; public uint scanLineOrdering; [MarshalAs(UnmanagedType.Bool)] public bool targetAvailable; public uint statusFlags; }
    [StructLayout(LayoutKind.Sequential)] struct PathInfo { public PathSourceInfo sourceInfo; public PathTargetInfo targetInfo; public uint flags; }
    [StructLayout(LayoutKind.Sequential)] struct Region { public uint cx; public uint cy; }
    [StructLayout(LayoutKind.Sequential)] struct PointL { public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] struct SourceMode { public uint width; public uint height; public uint pixelFormat; public PointL position; }
    [StructLayout(LayoutKind.Sequential)] struct VideoSignalInfo { public ulong pixelRate; public Rational hSyncFreq; public Rational vSyncFreq; public Region activeSize; public Region totalSize; public uint videoStandard; public uint scanLineOrdering; }
    [StructLayout(LayoutKind.Sequential)] struct TargetMode { public VideoSignalInfo targetVideoSignalInfo; }
    // DISPLAYCONFIG_MODE_INFO is 64 bytes: its union holds the 48-byte DISPLAYCONFIG_VIDEO_SIGNAL_INFO.
    // The earlier 56-byte declaration let QueryDisplayConfig write past the end of the modes array.
    [StructLayout(LayoutKind.Explicit)] struct ModeUnion { [FieldOffset(0)] public TargetMode targetMode; [FieldOffset(0)] public SourceMode sourceMode; }
    [StructLayout(LayoutKind.Sequential)] struct ModeInfo { public uint infoType; public uint id; public LUID adapterId; public ModeUnion modeInfo; }
    [StructLayout(LayoutKind.Sequential)] struct Header { public InfoType type; public uint size; public LUID adapterId; public uint id; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct SourceName { public Header header; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string viewGdiDeviceName; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct TargetName { public Header header; public uint flags; public uint outputTechnology; public ushort edidManufactureId; public ushort edidProductCodeId; public uint connectorInstance; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=64)] public string monitorFriendlyDeviceName; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string monitorDevicePath; }

    public sealed class Target
    {
        public string GdiDeviceName;
        public LUID SourceAdapterId;
        public uint SourceId;
    }

    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint pathCount, out uint modeCount);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint pathCount, [Out] PathInfo[] paths, ref uint modeCount, [Out] ModeInfo[] modes, IntPtr topologyId);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref SourceName packet);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref TargetName packet);
    [DllImport("mscms.dll", CharSet=CharSet.Unicode)] static extern int ColorProfileRemoveDisplayAssociation(uint scope, string profileName, LUID targetAdapterID, uint sourceID, [MarshalAs(UnmanagedType.Bool)] bool dissociateAdvancedColor);
    [DllImport("mscms.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool DisassociateColorProfileFromDeviceW(string machineName, string profileName, string deviceName);
    [DllImport("mscms.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool UninstallColorProfileW(string machineName, string profileName, [MarshalAs(UnmanagedType.Bool)] bool deleteProfile);

    // ---- Studio Display XDR target matching -------------------------------------------------
    // Kept in step with src/StudioDisplayXdr.App/StudioDisplayIdentity.cs and the other scripts.
    // Rank 1: EDID name, monitor device path, or EDID vendor/product IDs (APP / AE42).
    // Rank 2: generic no-EDID monitor node (DISPLAY\MS_0001 or DISPLAY\Default_Monitor).
    // Rank 3: nothing matched, but exactly one active target runs at 5120 x 2880.
    // Matching on the friendly name alone missed the XDR on an NVIDIA DisplayPort-to-USB-C
    // path, where Windows labeled it "Wired Display" (GitHub issue #4).
    static int StudioMatchRank(string monitorName, string monitorPath, uint nameFlags, ushort edidManufactureId, ushort edidProductCodeId, out string reason)
    {
        string name = monitorName ?? "";
        string path = monitorPath ?? "";
        if (name.IndexOf("Studio", StringComparison.OrdinalIgnoreCase) >= 0 || name.IndexOf("XDR", StringComparison.OrdinalIgnoreCase) >= 0)
        {
            reason = "EDID name";
            return 1;
        }
        if (path.IndexOf("AE42", StringComparison.OrdinalIgnoreCase) >= 0 || path.IndexOf("#APP", StringComparison.OrdinalIgnoreCase) >= 0)
        {
            reason = "monitor device path";
            return 1;
        }
        // 0x4 = DISPLAYCONFIG_TARGET_DEVICE_NAME_FLAGS.edidIdsValid. Accept either byte order for "APP" / AE42.
        if ((nameFlags & 0x4) != 0 && (edidManufactureId == 0x0610 || edidManufactureId == 0x1006) && (edidProductCodeId == 0xAE42 || edidProductCodeId == 0x42AE))
        {
            reason = "EDID vendor/product IDs";
            return 1;
        }
        if (path.IndexOf("MS_0001", StringComparison.OrdinalIgnoreCase) >= 0 || path.IndexOf("Default_Monitor", StringComparison.OrdinalIgnoreCase) >= 0)
        {
            reason = "generic monitor without EDID";
            return 2;
        }
        reason = "";
        return 0;
    }

    static TargetName ReadTargetName(PathInfo p, out int error)
    {
        var name = new TargetName();
        name.header.type = InfoType.GetTargetName;
        name.header.size = (uint)Marshal.SizeOf(typeof(TargetName));
        name.header.adapterId = p.targetInfo.adapterId;
        name.header.id = p.targetInfo.id;
        error = DisplayConfigGetDeviceInfo(ref name);
        return name;
    }

    static bool TryGetPathSize(PathInfo p, ModeInfo[] modes, uint modeCount, out uint width, out uint height)
    {
        width = 0;
        height = 0;
        if (p.sourceInfo.modeInfoIdx != UInt32.MaxValue && p.sourceInfo.modeInfoIdx < modeCount)
        {
            var source = modes[p.sourceInfo.modeInfoIdx].modeInfo.sourceMode;
            width = source.width;
            height = source.height;
        }
        if ((width == 0 || height == 0) && p.targetInfo.modeInfoIdx != UInt32.MaxValue && p.targetInfo.modeInfoIdx < modeCount)
        {
            var active = modes[p.targetInfo.modeInfoIdx].modeInfo.targetMode.targetVideoSignalInfo.activeSize;
            width = active.cx;
            height = active.cy;
        }
        return width > 0 && height > 0;
    }

    static bool IsNativeSizePath(PathInfo p, ModeInfo[] modes, uint modeCount)
    {
        if (p.sourceInfo.modeInfoIdx != UInt32.MaxValue && p.sourceInfo.modeInfoIdx < modeCount)
        {
            var source = modes[p.sourceInfo.modeInfoIdx].modeInfo.sourceMode;
            if (source.width == 5120 && source.height == 2880) return true;
        }
        if (p.targetInfo.modeInfoIdx != UInt32.MaxValue && p.targetInfo.modeInfoIdx < modeCount)
        {
            var active = modes[p.targetInfo.modeInfoIdx].modeInfo.targetMode.targetVideoSignalInfo.activeSize;
            if (active.cx == 5120 && active.cy == 2880) return true;
        }
        return false;
    }

    // Returns the index of the Studio Display XDR path, or -1.
    static int SelectStudioPath(PathInfo[] paths, uint pathCount, ModeInfo[] modes, uint modeCount, out string reason)
    {
        int best = -1;
        int bestRank = Int32.MaxValue;
        string bestReason = "";
        int nativeIndex = -1;
        int nativeCount = 0;
        for (int i = 0; i < pathCount; i++)
        {
            int nameError;
            var name = ReadTargetName(paths[i], out nameError);
            string why = "";
            int rank = 0;
            if (nameError == ERROR_SUCCESS)
            {
                rank = StudioMatchRank(name.monitorFriendlyDeviceName, name.monitorDevicePath, name.flags, name.edidManufactureId, name.edidProductCodeId, out why);
            }
            if (rank > 0 && rank < bestRank)
            {
                best = i;
                bestRank = rank;
                bestReason = why;
            }
            if (IsNativeSizePath(paths[i], modes, modeCount))
            {
                nativeCount++;
                nativeIndex = i;
            }
        }
        if (best < 0 && nativeCount == 1)
        {
            best = nativeIndex;
            bestReason = "only active 5120 x 2880 target";
        }
        reason = bestReason;
        return best;
    }

    // One line per active target, for "no target found" diagnostics. Uses key=value pairs so
    // scripts that scrape "Field : value" lines from this output never mistake it for the XDR.
    static string DescribeTargets(PathInfo[] paths, uint pathCount, ModeInfo[] modes, uint modeCount)
    {
        var lines = new System.Text.StringBuilder();
        for (int i = 0; i < pathCount; i++)
        {
            int nameError;
            var name = ReadTargetName(paths[i], out nameError);
            uint width;
            uint height;
            TryGetPathSize(paths[i], modes, modeCount, out width, out height);
            lines.AppendLine(String.Format(
                "  target[{0}] name='{1}' path='{2}' nameError={3} outputTechnology=0x{4:X} nameFlags=0x{5:X} edidIds=0x{6:X4}/0x{7:X4} size={8}x{9}",
                i,
                name.monitorFriendlyDeviceName ?? "",
                name.monitorDevicePath ?? "",
                nameError,
                name.outputTechnology,
                name.flags,
                name.edidManufactureId,
                name.edidProductCodeId,
                width,
                height));
        }
        if (pathCount == 0) lines.AppendLine("  (no active DisplayConfig paths)");
        return lines.ToString().TrimEnd();
    }
    // ---- end Studio Display XDR target matching ---------------------------------------------

    static Target FindStudioTarget()
    {
        uint pathCount, modeCount;
        int err = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out pathCount, out modeCount);
        if (err != ERROR_SUCCESS) return null;

        var paths = new PathInfo[pathCount];
        var modes = new ModeInfo[modeCount];
        err = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
        if (err != ERROR_SUCCESS) return null;

        string matchedBy;
        int index = SelectStudioPath(paths, pathCount, modes, modeCount, out matchedBy);
        if (index < 0) return null;

        var p = paths[index];
        var source = new SourceName();
        source.header.type = InfoType.GetSourceName;
        source.header.size = (uint)Marshal.SizeOf(typeof(SourceName));
        source.header.adapterId = p.sourceInfo.adapterId;
        source.header.id = p.sourceInfo.id;
        DisplayConfigGetDeviceInfo(ref source);
        return new Target { GdiDeviceName = source.viewGdiDeviceName ?? "", SourceAdapterId = p.sourceInfo.adapterId, SourceId = p.sourceInfo.id };
    }

    public static string Remove(string profileName, bool deleteFile)
    {
        var target = FindStudioTarget();
        var messages = new System.Collections.Generic.List<string>();

        if (target != null)
        {
            int normalHr = ColorProfileRemoveDisplayAssociation(ScopeCurrentUser, profileName, target.SourceAdapterId, target.SourceId, false);
            int advancedHr = ColorProfileRemoveDisplayAssociation(ScopeCurrentUser, profileName, target.SourceAdapterId, target.SourceId, true);
            messages.Add("ColorProfileRemoveDisplayAssociation(normal)=0x" + normalHr.ToString("X8"));
            messages.Add("ColorProfileRemoveDisplayAssociation(advanced)=0x" + advancedHr.ToString("X8"));

            if (!String.IsNullOrWhiteSpace(target.GdiDeviceName))
            {
                bool disassociated = DisassociateColorProfileFromDeviceW(null, profileName, target.GdiDeviceName);
                messages.Add("DisassociateColorProfileFromDevice=" + disassociated + " LastError=" + Marshal.GetLastWin32Error());
            }
        }
        else
        {
            messages.Add("No active Studio Display XDR target found for display association cleanup.");
        }

        bool uninstalled = UninstallColorProfileW(null, profileName, deleteFile);
        messages.Add("UninstallColorProfile(deleteFile=" + deleteFile + ")=" + uninstalled + " LastError=" + Marshal.GetLastWin32Error());
        return String.Join(Environment.NewLine, messages);
    }
}
"@

    if (-not ("StudioXdrColorProfileRemoval" -as [type])) {
        Add-Type -TypeDefinition $source
    }

    [StudioXdrColorProfileRemoval]::Remove("StudioDisplayXDR-DisplayP3.icm", $DeleteFile)
}

$repoRoot = Get-RepoRoot
Write-Host "Studio Display XDR Support Uninstaller" -ForegroundColor White

if (-not $KeepStartup -and (Confirm-Step "Remove Open at login startup entry?")) {
    Write-Step "Removing startup entry"
    Remove-StartupEntry
}

if (-not $KeepShortcuts -and (Confirm-Step "Remove Start Menu and Desktop shortcuts?")) {
    Write-Step "Removing shortcuts"
    Remove-AppShortcuts
}

if ($RemoveColorProfile -or (Confirm-Step "Remove generated Display P3 profile association?" $false)) {
    Write-Step "Removing generated Display P3 profile association"
    Remove-GeneratedColorProfile -DeleteFile:$RemoveProfileFile
}

if ($RemoveLibUsbFilter -or (Confirm-Step "Remove experimental libusb-win32 MI_08 filter? This requires administrator rights." $false)) {
    if (-not (Test-Admin)) {
        Write-Warning "Skipping libusb-win32 filter removal because this PowerShell session is not elevated."
    }
    else {
        Write-Step "Removing experimental libusb-win32 MI_08 filter"
        & (Join-Path $PSScriptRoot "Uninstall-StudioXdrLibUsbFilter.ps1") -Force
    }
}

if ($RemoveEdidOverride -or (Confirm-Step "Remove Studio Display XDR EDID override? This requires administrator rights." $false)) {
    if (-not (Test-Admin)) {
        Write-Warning "Skipping EDID override removal because this PowerShell session is not elevated."
    }
    else {
        Write-Step "Removing EDID override"
        & (Join-Path $PSScriptRoot "Uninstall-StudioXdrEdidOverride.ps1")
    }
}

$resolvedInstallRoot = Assert-SafeInstallRoot -Path $InstallRoot
if (-not $KeepInstalledApp -and (Test-Path -LiteralPath $resolvedInstallRoot) -and
    ($RemoveInstalledApp -or (Confirm-Step "Remove installed app files from $resolvedInstallRoot?" $true))) {
    Write-Step "Removing installed app files"
    Remove-InstalledAppPackage -InstallRoot $resolvedInstallRoot
}

Write-Host ""
Write-Host "Uninstall cleanup complete." -ForegroundColor Green
if (-not $NoPrompt) {
    Read-Host "Press Enter to close"
}
