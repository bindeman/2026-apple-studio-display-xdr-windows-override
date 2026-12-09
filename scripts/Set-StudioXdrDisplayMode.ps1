param(
    [int]$Width = 5120,
    [int]$Height = 2880,

    [ValidateSet(60,120)]
    [int]$RefreshRate = 120,

    [switch]$TestOnly
)

$ErrorActionPreference = "Stop"

$source = @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class StudioXdrDisplayMode
{
    const uint QDC_ONLY_ACTIVE_PATHS = 0x00000002;
    const int ERROR_SUCCESS = 0;
    const int ENUM_CURRENT_SETTINGS = -1;
    const int DISP_CHANGE_SUCCESSFUL = 0;
    const uint CDS_UPDATEREGISTRY = 0x00000001;
    const uint CDS_TEST = 0x00000002;
    const uint DM_PELSWIDTH = 0x00080000;
    const uint DM_PELSHEIGHT = 0x00100000;
    const uint DM_DISPLAYFREQUENCY = 0x00400000;

    enum InfoType : uint
    {
        GetSourceName = 1,
        GetTargetName = 2
    }

    [StructLayout(LayoutKind.Sequential)] struct LUID { public uint LowPart; public int HighPart; }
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

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE
    {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public ushort dmSpecVersion;
        public ushort dmDriverVersion;
        public ushort dmSize;
        public ushort dmDriverExtra;
        public uint dmFields;
        public int dmPositionX;
        public int dmPositionY;
        public uint dmDisplayOrientation;
        public uint dmDisplayFixedOutput;
        public short dmColor;
        public short dmDuplex;
        public short dmYResolution;
        public short dmTTOption;
        public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public ushort dmLogPixels;
        public uint dmBitsPerPel;
        public uint dmPelsWidth;
        public uint dmPelsHeight;
        public uint dmDisplayFlags;
        public uint dmDisplayFrequency;
        public uint dmICMMethod;
        public uint dmICMIntent;
        public uint dmMediaType;
        public uint dmDitherType;
        public uint dmReserved1;
        public uint dmReserved2;
        public uint dmPanningWidth;
        public uint dmPanningHeight;
    }

    [DllImport("user32.dll")] static extern int GetDisplayConfigBufferSizes(uint flags, out uint pathCount, out uint modeCount);
    [DllImport("user32.dll")] static extern int QueryDisplayConfig(uint flags, ref uint pathCount, [Out] PathInfo[] paths, ref uint modeCount, [Out] ModeInfo[] modes, IntPtr topologyId);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref SourceName packet);
    [DllImport("user32.dll")] static extern int DisplayConfigGetDeviceInfo(ref TargetName packet);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern bool EnumDisplaySettings(string deviceName, int modeNum, ref DEVMODE devMode);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string deviceName, ref DEVMODE devMode, IntPtr hwnd, uint flags, IntPtr lParam);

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

    public static string Set(int width, int height, int refreshRate, bool testOnly)
    {
        string display = FindStudioGdiDisplayName();
        if (String.IsNullOrWhiteSpace(display)) return "No active Studio Display XDR GDI display target found.";

        var mode = new DEVMODE();
        mode.dmSize = (ushort)Marshal.SizeOf(typeof(DEVMODE));
        if (!EnumDisplaySettings(display, ENUM_CURRENT_SETTINGS, ref mode))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "EnumDisplaySettings failed for " + display);
        }

        string before = String.Format("{0} current {1}x{2}@{3}Hz {4}bpp", display, mode.dmPelsWidth, mode.dmPelsHeight, mode.dmDisplayFrequency, mode.dmBitsPerPel);

        mode.dmFields = DM_PELSWIDTH | DM_PELSHEIGHT | DM_DISPLAYFREQUENCY;
        mode.dmPelsWidth = (uint)width;
        mode.dmPelsHeight = (uint)height;
        mode.dmDisplayFrequency = (uint)refreshRate;

        uint flags = testOnly ? CDS_TEST : CDS_UPDATEREGISTRY;
        int result = ChangeDisplaySettingsEx(display, ref mode, IntPtr.Zero, flags, IntPtr.Zero);
        string action = testOnly ? "test" : "apply";
        string status = result == DISP_CHANGE_SUCCESSFUL ? "success" : "failed";
        return String.Format("{0}; requested {1}x{2}@{3}Hz; {4} {5}; result={6}", before, width, height, refreshRate, action, status, result);
    }

    static string FindStudioGdiDisplayName()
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
        return source.viewGdiDeviceName;
    }
}
"@

if (-not ("StudioXdrDisplayMode" -as [type])) {
    Add-Type -TypeDefinition $source
}

[StudioXdrDisplayMode]::Set($Width, $Height, $RefreshRate, $TestOnly.IsPresent)
