namespace StudioDisplayXdr.App;

/// <summary>
/// Decides which active DisplayConfig target is the Studio Display XDR.
/// </summary>
/// <remarks>
/// The scripts under <c>scripts/</c> carry a C# 5 copy of these rules (search for
/// <c>StudioMatchRank</c>); keep both in step.
///
/// Matching only on the EDID friendly name breaks on some GPU paths. On an NVIDIA
/// DisplayPort-to-USB-C cable, Windows Settings labeled the XDR "Wired Display" and the
/// control panel reported no Studio Display XDR at all, so HDR could not be turned on
/// (GitHub issue #4). The ranks below fall back to the EDID vendor/product IDs and, last,
/// to the only active 5120 x 2880 target.
/// </remarks>
internal static class StudioDisplayIdentity
{
    public const uint NativeWidth = 5120;
    public const uint NativeHeight = 2880;

    /// <summary>DISPLAYCONFIG_TARGET_DEVICE_NAME_FLAGS.edidIdsValid.</summary>
    private const uint EdidIdsValidFlag = 0x4;

    /// <summary>EDID bytes 8-9 for "APP", in either byte order Windows may report.</summary>
    private const ushort AppleManufacturerId = 0x0610;
    private const ushort AppleManufacturerIdSwapped = 0x1006;
    private const ushort XdrProductCode = 0xAE42;
    private const ushort XdrProductCodeSwapped = 0x42AE;

    /// <summary>Rank 1: EDID name, monitor device path, or EDID vendor/product IDs.</summary>
    public const int RankIdentity = 1;

    /// <summary>Rank 2: a generic no-EDID monitor node, the state the EDID override fixes.</summary>
    public const int RankGenericMonitor = 2;

    /// <summary>Rank 3: nothing identified the display, but exactly one active target is 5120 x 2880.</summary>
    public const int RankOnlyNativeTarget = 3;

    public static (int Rank, string Reason) Match(
        string? monitorName,
        string? monitorPath,
        uint nameFlags,
        ushort edidManufactureId,
        ushort edidProductCodeId)
    {
        var name = monitorName ?? string.Empty;
        var path = monitorPath ?? string.Empty;

        if (name.Contains("Studio", StringComparison.OrdinalIgnoreCase)
            || name.Contains("XDR", StringComparison.OrdinalIgnoreCase))
        {
            return (RankIdentity, "EDID name");
        }

        if (path.Contains("AE42", StringComparison.OrdinalIgnoreCase)
            || path.Contains("#APP", StringComparison.OrdinalIgnoreCase))
        {
            return (RankIdentity, "monitor device path");
        }

        if ((nameFlags & EdidIdsValidFlag) != 0 && IsXdrEdidIds(edidManufactureId, edidProductCodeId))
        {
            return (RankIdentity, "EDID vendor/product IDs");
        }

        if (path.Contains("MS_0001", StringComparison.OrdinalIgnoreCase)
            || path.Contains("Default_Monitor", StringComparison.OrdinalIgnoreCase))
        {
            return (RankGenericMonitor, "generic monitor without EDID");
        }

        return (0, string.Empty);
    }

    public static bool IsXdrEdidIds(ushort edidManufactureId, ushort edidProductCodeId)
    {
        return (edidManufactureId == AppleManufacturerId || edidManufactureId == AppleManufacturerIdSwapped)
            && (edidProductCodeId == XdrProductCode || edidProductCodeId == XdrProductCodeSwapped);
    }

    public static bool IsNativeSize(uint width, uint height)
    {
        return width == NativeWidth && height == NativeHeight;
    }
}
