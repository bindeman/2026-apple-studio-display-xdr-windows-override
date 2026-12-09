param(
    [Parameter(Mandatory=$true)]
    [string]$ProfilePath,

    [switch]$AdvancedColor,
    [switch]$SystemWide
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path -LiteralPath $ProfilePath)) {
    throw "Profile not found: $ProfilePath"
}

$resolvedProfile = (Resolve-Path -LiteralPath $ProfilePath).Path
$profileName = Split-Path -Leaf $resolvedProfile

$source = @"
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class StudioXdrColorProfileInstaller
{
    const uint QDC_ONLY_ACTIVE_PATHS = 0x00000002;
    const int ERROR_SUCCESS = 0;
    const uint ScopeCurrentUser = 0;
    const uint ScopeSystemWide = 1;
    const uint CptIcc = 0;
    const uint CpstRgbWorkingSpace = 1;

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
        public string MonitorName;
        public string MonitorPath;
        public string GdiDeviceName;
        public LUID SourceAdapterId;
        public uint SourceId;
    }

    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint pathCount, out uint modeCount);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint pathCount, [Out] PathInfo[] paths, ref uint modeCount, [Out] ModeInfo[] modes, IntPtr topologyId);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref SourceName packet);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref TargetName packet);
    [DllImport("mscms.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool InstallColorProfileW(string machineName, string profileName);
    [DllImport("mscms.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool AssociateColorProfileWithDeviceW(string machineName, string profileName, string deviceName);
    [DllImport("mscms.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern bool WcsSetDefaultColorProfile(uint scope, string deviceName, uint colorProfileType, uint colorProfileSubType, uint profileId, string profileName);
    [DllImport("mscms.dll", CharSet=CharSet.Unicode)] static extern int ColorProfileAddDisplayAssociation(uint scope, string profileName, LUID targetAdapterID, uint sourceID, [MarshalAs(UnmanagedType.Bool)] bool setAsDefault, [MarshalAs(UnmanagedType.Bool)] bool associateAsAdvancedColor);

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

    public static Target FindStudioTarget()
    {
        uint pathCount, modeCount;
        int err = GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, out pathCount, out modeCount);
        if (err != ERROR_SUCCESS) throw new InvalidOperationException("GetDisplayConfigBufferSizes failed: " + err);

        var paths = new PathInfo[pathCount];
        var modes = new ModeInfo[modeCount];
        err = QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ref pathCount, paths, ref modeCount, modes, IntPtr.Zero);
        if (err != ERROR_SUCCESS) throw new InvalidOperationException("QueryDisplayConfig failed: " + err);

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

        int nameError;
        var name = ReadTargetName(p, out nameError);
        string monitorName = name.monitorFriendlyDeviceName ?? "";
        string monitorPath = name.monitorDevicePath ?? "";
        return new Target {
            MonitorName = monitorName,
            MonitorPath = monitorPath,
            GdiDeviceName = source.viewGdiDeviceName ?? "",
            SourceAdapterId = p.sourceInfo.adapterId,
            SourceId = p.sourceInfo.id
        };
    }

    public static string InstallAndAssociate(string sourceProfilePath, string installedProfileName, bool advancedColor, bool systemWide)
    {
        var target = FindStudioTarget();
        if (target == null) return "No active Studio Display XDR target found.";

        if (!InstallColorProfileW(null, sourceProfilePath))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "InstallColorProfileW failed");
        }

        var messages = new List<string>();
        uint scope = systemWide ? ScopeSystemWide : ScopeCurrentUser;

        int hr = ColorProfileAddDisplayAssociation(scope, installedProfileName, target.SourceAdapterId, target.SourceId, true, advancedColor);
        messages.Add("ColorProfileAddDisplayAssociation HRESULT=0x" + hr.ToString("X8"));

        if (!String.IsNullOrWhiteSpace(target.GdiDeviceName))
        {
            bool assoc = AssociateColorProfileWithDeviceW(null, installedProfileName, target.GdiDeviceName);
            messages.Add("AssociateColorProfileWithDevice(" + target.GdiDeviceName + ")=" + assoc + " LastError=" + Marshal.GetLastWin32Error());

            bool setDefault = WcsSetDefaultColorProfile(scope, target.GdiDeviceName, CptIcc, CpstRgbWorkingSpace, 0, installedProfileName);
            messages.Add("WcsSetDefaultColorProfile(" + target.GdiDeviceName + ")=" + setDefault + " LastError=" + Marshal.GetLastWin32Error());
        }

        messages.Insert(0, "Display=" + target.MonitorName + " GDI=" + target.GdiDeviceName + " Profile=" + installedProfileName + " AdvancedColor=" + advancedColor);
        return String.Join(Environment.NewLine, messages);
    }
}
"@

if (-not ("StudioXdrColorProfileInstaller" -as [type])) {
    Add-Type -TypeDefinition $source
}

[StudioXdrColorProfileInstaller]::InstallAndAssociate($resolvedProfile, $profileName, $AdvancedColor.IsPresent, $SystemWide.IsPresent)
