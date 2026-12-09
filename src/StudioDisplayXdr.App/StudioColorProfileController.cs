using System.IO;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace StudioDisplayXdr.App;

internal static class StudioColorProfileController
{
    private const string ProfileFileName = "StudioDisplayXDR-DisplayP3.icm";
    private const uint ScopeCurrentUser = 0;
    private const uint CptIcc = 0;
    private const uint CpstRgbWorkingSpace = 1;

    public static ColorProfileStatus GetStatus()
    {
        var bundledPath = GetBundledProfilePath();
        var installedPath = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "spool", "drivers", "color", ProfileFileName);

        return new ColorProfileStatus(
            bundledPath,
            File.Exists(bundledPath),
            File.Exists(installedPath),
            installedPath);
    }

    public static string InstallBundledProfile()
    {
        var status = GetStatus();
        if (!status.BundledProfileExists)
        {
            return "Bundled Display P3 profile was not found.";
        }

        var target = FindStudioTarget();
        if (target is null)
        {
            return "No active Studio Display XDR target found.";
        }

        if (!InstallColorProfileW(null, status.BundledProfilePath))
        {
            throw new Win32Exception(Marshal.GetLastWin32Error(), "InstallColorProfileW failed");
        }

        var messages = new List<string>
        {
            $"Installed {ProfileFileName}."
        };

        var association = ColorProfileAddDisplayAssociation(ScopeCurrentUser, ProfileFileName, target.SourceAdapterId, target.SourceId, true, false);
        messages.Add($"Display association result: 0x{association:X8}.");

        if (!string.IsNullOrWhiteSpace(target.GdiDeviceName))
        {
            var associated = AssociateColorProfileWithDeviceW(null, ProfileFileName, target.GdiDeviceName);
            if (!associated)
            {
                messages.Add($"Legacy association result: {Marshal.GetLastWin32Error()}.");
            }

            var defaultSet = WcsSetDefaultColorProfile(ScopeCurrentUser, target.GdiDeviceName, CptIcc, CpstRgbWorkingSpace, 0, ProfileFileName);
            if (!defaultSet)
            {
                messages.Add($"Default profile result: {Marshal.GetLastWin32Error()}.");
            }
        }

        return string.Join(" ", messages);
    }

    private static string GetBundledProfilePath()
    {
        var candidates = new[]
        {
            Path.Combine(AppContext.BaseDirectory, "profiles", ProfileFileName),
            Path.Combine(AppContext.BaseDirectory, "..", "profiles", ProfileFileName),
            Path.Combine(AppContext.BaseDirectory, "..", "..", "profiles", ProfileFileName),
            Path.Combine(Environment.CurrentDirectory, "profiles", ProfileFileName)
        };

        foreach (var candidate in candidates)
        {
            var fullPath = Path.GetFullPath(candidate);
            if (File.Exists(fullPath))
            {
                return fullPath;
            }
        }

        return Path.GetFullPath(candidates[1]);
    }

    private static ColorTarget? FindStudioTarget()
    {
        // Same target the control panel's display row uses, so profile association follows the
        // ranked Studio Display XDR match (name, device path, EDID IDs, then native-size fallback).
        var status = StudioDisplayController.GetStatus();
        return status is null
            ? null
            : new ColorTarget(status.GdiDeviceName, status.SourceAdapterId, status.SourceId);
    }

    private sealed record ColorTarget(string GdiDeviceName, DisplayConfigLuid SourceAdapterId, uint SourceId);

    [DllImport("mscms.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool InstallColorProfileW(string? machineName, string profileName);

    [DllImport("mscms.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool AssociateColorProfileWithDeviceW(string? machineName, string profileName, string deviceName);

    [DllImport("mscms.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool WcsSetDefaultColorProfile(uint scope, string deviceName, uint colorProfileType, uint colorProfileSubType, uint profileId, string profileName);

    [DllImport("mscms.dll", CharSet = CharSet.Unicode)]
    private static extern int ColorProfileAddDisplayAssociation(uint scope, string profileName, DisplayConfigLuid targetAdapterId, uint sourceId, [MarshalAs(UnmanagedType.Bool)] bool setAsDefault, [MarshalAs(UnmanagedType.Bool)] bool associateAsAdvancedColor);
}

internal sealed record ColorProfileStatus(
    string BundledProfilePath,
    bool BundledProfileExists,
    bool InstalledProfileExists,
    string InstalledProfilePath);
