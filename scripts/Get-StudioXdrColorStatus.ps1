$ErrorActionPreference = "Stop"

$source = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class StudioXdrColorStatus
{
    const uint QDC_ONLY_ACTIVE_PATHS = 0x00000002;
    const int ERROR_SUCCESS = 0;

    enum InfoType : uint
    {
        GetSourceName = 1,
        GetTargetName = 2,
        GetAdvancedColorInfo = 9
    }

    [StructLayout(LayoutKind.Sequential)] struct LUID { public uint LowPart; public int HighPart; public override string ToString() { return HighPart.ToString("X8") + ":" + LowPart.ToString("X8"); } }
    [StructLayout(LayoutKind.Sequential)] struct Rational { public uint Numerator; public uint Denominator; }
    [StructLayout(LayoutKind.Sequential)] struct Region { public uint cx; public uint cy; }
    [StructLayout(LayoutKind.Sequential)] struct PointL { public int x; public int y; }
    [StructLayout(LayoutKind.Sequential)] struct PathSourceInfo { public LUID adapterId; public uint id; public uint modeInfoIdx; public uint statusFlags; }
    [StructLayout(LayoutKind.Sequential)] struct PathTargetInfo { public LUID adapterId; public uint id; public uint modeInfoIdx; public uint outputTechnology; public uint rotation; public uint scaling; public Rational refreshRate; public uint scanLineOrdering; [MarshalAs(UnmanagedType.Bool)] public bool targetAvailable; public uint statusFlags; }
    [StructLayout(LayoutKind.Sequential)] struct PathInfo { public PathSourceInfo sourceInfo; public PathTargetInfo targetInfo; public uint flags; }
    [StructLayout(LayoutKind.Sequential)] struct SourceMode { public uint width; public uint height; public uint pixelFormat; public PointL position; }
    [StructLayout(LayoutKind.Sequential)] struct VideoSignalInfo { public ulong pixelRate; public Rational hSyncFreq; public Rational vSyncFreq; public Region activeSize; public Region totalSize; public uint videoStandard; public uint scanLineOrdering; }
    [StructLayout(LayoutKind.Sequential)] struct TargetMode { public VideoSignalInfo targetVideoSignalInfo; }
    [StructLayout(LayoutKind.Explicit)] struct ModeUnion { [FieldOffset(0)] public TargetMode targetMode; [FieldOffset(0)] public SourceMode sourceMode; }
    [StructLayout(LayoutKind.Sequential)] struct ModeInfo { public uint infoType; public uint id; public LUID adapterId; public ModeUnion modeInfo; }
    [StructLayout(LayoutKind.Sequential)] struct Header { public InfoType type; public uint size; public LUID adapterId; public uint id; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct SourceName { public Header header; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=32)] public string viewGdiDeviceName; }
    [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)] struct TargetName { public Header header; public uint flags; public uint outputTechnology; public ushort edidManufactureId; public ushort edidProductCodeId; public uint connectorInstance; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=64)] public string monitorFriendlyDeviceName; [MarshalAs(UnmanagedType.ByValTStr, SizeConst=128)] public string monitorDevicePath; }
    [StructLayout(LayoutKind.Sequential)] struct AdvancedColorInfo { public Header header; public uint value; public uint colorEncoding; public uint bitsPerColorChannel; }

    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint pathCount, out uint modeCount);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint pathCount, [Out] PathInfo[] paths, ref uint modeCount, [Out] ModeInfo[] modes, IntPtr topologyId);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref SourceName packet);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref TargetName packet);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref AdvancedColorInfo packet);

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

    public sealed class DisplayTarget
    {
        public string MatchedBy;
        public string MonitorName;
        public string MonitorPath;
        public string GdiDeviceName;
        public string SourceAdapterLuid;
        public uint SourceId;
        public string TargetAdapterLuid;
        public uint TargetId;
        public uint AdvancedColorRaw;
        public bool AdvancedColorSupported;
        public bool AdvancedColorEnabled;
        public uint BitsPerColorChannel;
        public uint ColorEncoding;
        public uint SourceWidth;
        public uint SourceHeight;
        public uint TargetActiveWidth;
        public uint TargetActiveHeight;
        public double TargetRefreshHz;
        public double PixelClockMHz;
        public uint OutputTechnology;
        public uint NameFlags;
        public string EdidIds;
    }

    public static DisplayTarget[] GetTargets()
    {
        uint pathCount, modeCount;
        int err = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out pathCount, out modeCount);
        if (err != ERROR_SUCCESS) throw new InvalidOperationException("GetDisplayConfigBufferSizes failed: " + err);

        var paths = new PathInfo[pathCount];
        var modes = new ModeInfo[modeCount];
        err = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
        if (err != ERROR_SUCCESS) throw new InvalidOperationException("QueryDisplayConfig failed: " + err);

        string matchedBy;
        int studioIndex = SelectStudioPath(paths, pathCount, modes, modeCount, out matchedBy);

        var targets = new List<DisplayTarget>();
        for (int i = 0; i < pathCount; i++)
        {
            var p = paths[i];

            var source = new SourceName();
            source.header.type = InfoType.GetSourceName;
            source.header.size = (uint)Marshal.SizeOf(typeof(SourceName));
            source.header.adapterId = p.sourceInfo.adapterId;
            source.header.id = p.sourceInfo.id;
            DisplayConfigGetDeviceInfo(ref source);

            var name = new TargetName();
            name.header.type = InfoType.GetTargetName;
            name.header.size = (uint)Marshal.SizeOf(typeof(TargetName));
            name.header.adapterId = p.targetInfo.adapterId;
            name.header.id = p.targetInfo.id;
            DisplayConfigGetDeviceInfo(ref name);

            var info = new AdvancedColorInfo();
            info.header.type = InfoType.GetAdvancedColorInfo;
            info.header.size = (uint)Marshal.SizeOf(typeof(AdvancedColorInfo));
            info.header.adapterId = p.targetInfo.adapterId;
            info.header.id = p.targetInfo.id;
            DisplayConfigGetDeviceInfo(ref info);

            uint sourceWidth = 0;
            uint sourceHeight = 0;
            uint targetActiveWidth = 0;
            uint targetActiveHeight = 0;
            double targetRefresh = 0;
            double pixelClock = 0;

            if (p.sourceInfo.modeInfoIdx != UInt32.MaxValue && p.sourceInfo.modeInfoIdx < modeCount)
            {
                var sourceMode = modes[p.sourceInfo.modeInfoIdx].modeInfo.sourceMode;
                sourceWidth = sourceMode.width;
                sourceHeight = sourceMode.height;
            }

            if (p.targetInfo.modeInfoIdx != UInt32.MaxValue && p.targetInfo.modeInfoIdx < modeCount)
            {
                var signal = modes[p.targetInfo.modeInfoIdx].modeInfo.targetMode.targetVideoSignalInfo;
                targetActiveWidth = signal.activeSize.cx;
                targetActiveHeight = signal.activeSize.cy;
                targetRefresh = Ratio(signal.vSyncFreq);
                pixelClock = Math.Round(signal.pixelRate / 1000000.0, 3);
            }

            targets.Add(new DisplayTarget {
                MatchedBy = i == studioIndex ? matchedBy : "",
                MonitorName = name.monitorFriendlyDeviceName ?? "",
                MonitorPath = name.monitorDevicePath ?? "",
                GdiDeviceName = source.viewGdiDeviceName ?? "",
                SourceAdapterLuid = p.sourceInfo.adapterId.ToString(),
                SourceId = p.sourceInfo.id,
                TargetAdapterLuid = p.targetInfo.adapterId.ToString(),
                TargetId = p.targetInfo.id,
                AdvancedColorRaw = info.value,
                AdvancedColorSupported = (info.value & 0x1) != 0,
                AdvancedColorEnabled = (info.value & 0x2) != 0,
                BitsPerColorChannel = info.bitsPerColorChannel,
                ColorEncoding = info.colorEncoding,
                SourceWidth = sourceWidth,
                SourceHeight = sourceHeight,
                TargetActiveWidth = targetActiveWidth,
                TargetActiveHeight = targetActiveHeight,
                TargetRefreshHz = targetRefresh,
                PixelClockMHz = pixelClock,
                OutputTechnology = name.outputTechnology,
                NameFlags = name.flags,
                EdidIds = String.Format("0x{0:X4}/0x{1:X4}", name.edidManufactureId, name.edidProductCodeId)
            });
        }

        return targets.ToArray();
    }

    static double Ratio(Rational rational)
    {
        if (rational.Denominator == 0) return 0;
        return Math.Round((double)rational.Numerator / rational.Denominator, 3);
    }
}
"@

if (-not ("StudioXdrColorStatus" -as [type])) {
    Add-Type -TypeDefinition $source
}

Write-Host "== Active Studio Display XDR DisplayConfig targets =="
$allTargets = @([StudioXdrColorStatus]::GetTargets())
$targets = @($allTargets | Where-Object { $_.MatchedBy })

if (-not $targets) {
    Write-Host "No active Studio Display XDR target found."
}
else {
    $targets | Format-List MatchedBy,MonitorName,MonitorPath,GdiDeviceName,SourceAdapterLuid,SourceId,SourceWidth,SourceHeight,TargetAdapterLuid,TargetId,TargetActiveWidth,TargetActiveHeight,TargetRefreshHz,PixelClockMHz,AdvancedColorSupported,AdvancedColorEnabled,BitsPerColorChannel,ColorEncoding,AdvancedColorRaw,OutputTechnology,NameFlags,EdidIds
}

# Every active target on one line each, so a support report shows what Windows calls the XDR
# even when nothing matched. key=value on purpose: Test-StudioXdrReadiness.ps1 and
# Get-StudioXdrGamingStatus.ps1 scrape "Field : value" lines from this output.
Write-Host ""
Write-Host "== All active DisplayConfig targets =="
if ($allTargets.Count -eq 0) {
    Write-Host "  (no active DisplayConfig paths)"
}
foreach ($t in $allTargets) {
    $width = if ($t.SourceWidth -gt 0) { $t.SourceWidth } else { $t.TargetActiveWidth }
    $height = if ($t.SourceHeight -gt 0) { $t.SourceHeight } else { $t.TargetActiveHeight }
    $marker = if ($t.MatchedBy) { "XDR" } else { "   " }
    Write-Host ("  {0} name='{1}' path='{2}' outputTechnology=0x{3:X} nameFlags=0x{4:X} edidIds={5} size={6}x{7} refresh={8} advancedColorRaw={9}" -f `
        $marker, $t.MonitorName, $t.MonitorPath, $t.OutputTechnology, $t.NameFlags, $t.EdidIds, $width, $height, $t.TargetRefreshHz, $t.AdvancedColorRaw)
}

Write-Host ""
Write-Host "== Installed Apple / Studio / P3 / XDR color profiles =="
$colorDir = Join-Path $env:WINDIR "System32\spool\drivers\color"
Get-ChildItem -LiteralPath $colorDir -File |
    Where-Object { $_.Name -match "Apple|Studio|Display|XDR|P3|Adobe|BT2020|HDR" } |
    Select-Object Name,Length,LastWriteTime |
    Sort-Object Name |
    Format-Table -AutoSize
