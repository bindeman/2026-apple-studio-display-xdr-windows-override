# DisplayPort to USB-C / Thunderbolt Adapters

Studio Display XDR is primarily a Thunderbolt 5 display. The original known-good Windows path is:

```text
PC Thunderbolt / USB4 port with display output
  -> Thunderbolt cable
  -> Studio Display XDR upstream Thunderbolt port
```

A second path is now reported working: an NVIDIA GPU's DisplayPort output into the XDR through a DisplayPort-to-USB-C cable. See [NVIDIA DisplayPort to USB-C](#nvidia-displayport-to-usb-c) below.

## NVIDIA DisplayPort to USB-C

Reported in GitHub issues [#5](https://github.com/bindeman/2026-apple-studio-display-xdr-windows-override/issues/5) and [#6](https://github.com/bindeman/2026-apple-studio-display-xdr-windows-override/issues/6):

```text
NVIDIA GeForce RTX 40-series DisplayPort 1.4a output
  -> NEXHYPE DisplayPort to USB-C cable (Amazon B0F9XTY49Y)
  -> Studio Display XDR Thunderbolt port
```

**Update the NVIDIA driver first.** With NVIDIA driver **621.47** (clean install), Windows runs `5120 x 2880 @ 120.04 Hz` from the display's own EDID. No EDID override is needed. In that state Windows lists the monitor as `DISPLAY\APPAE42\...`, and the guided installer no longer suggests the override by default.

| NVIDIA driver | Behaviour on this path | What to do |
| --- | --- | --- |
| 621.47 or newer | 5K @ 120 Hz with the stock EDID. | Nothing. Do not install an override. |
| 621.14, 621.40 | Not tested. The fix landed somewhere between 621.01 and 621.47. | Update to 621.47 or newer. |
| 621.01 | EDID is read, but only 5K @ 60 Hz or 4K @ 120 Hz is offered. With the tiles-removed override 5K @ 120 Hz is listed, but it reverts at once, or goes black if forced. | Update to 621.47 or newer. |
| 610.88 | EDID is not read. The XDR appears as `DISPLAY\Default_Monitor` at 640 x 480. The tiles-removed override gives 5K @ 120 Hz, but games crashed often on this driver. | Update. If you must stay on it, use the tiles-removed override. |

### Why older drivers stop at 5K @ 60 Hz

The XDR's EDID carries 5K @ 120 Hz as a DisplayID 1.2 Type I timing (1903.24 MHz pixel clock, 5200 x 3049 total) in extension block 3. Extension block 2 also carries a DisplayID **Tiled Display Topology** block (tag `0x12`) that describes the panel as `2 x 1` tiles of `2560 x 2880`. NVIDIA drivers before 621.47 do not offer 5K @ 120 Hz while that block is present. Adding the timing again as a CTA-861 DisplayID Type VII block did not help; removing the tile block did.

### Tiles-removed EDID for older NVIDIA drivers

`edid/studio-display-xdr-ae42-no-tiles.bin` is the bundled EDID with the Tiled Display Topology block removed: the later DisplayID data blocks shift up, the section is zero-padded to its original length, and the DisplayID section and EDID block checksums are recomputed. Everything else is byte-identical, including the HDR static metadata.

Install it from an elevated prompt:

```text
Install-StudioXdr.cmd -NoTiles
```

The installer picks the first present monitor in this order: `DISPLAY\MS_0001`, `DISPLAY\Default_Monitor`, `DISPLAY\APPAE42`. Then reboot, or restart the GPU:

```powershell
pnputil /enum-devices /class Display
pnputil /restart-device "<the GPU's instance ID>"
```

Some driver versions move the XDR between `DISPLAY\APPAE42` and `DISPLAY\Default_Monitor` across reboots. To write the override to both monitor nodes, pass both instance IDs, separated by a comma. An instance that is not currently present is accepted when its registry key exists:

```text
Install-StudioXdr.cmd -NoTiles -MonitorInstanceId "DISPLAY\APPAE42\<instance>,DISPLAY\Default_Monitor\<instance>"
```

`Get-PnpDevice -Class Monitor` lists the present instance IDs, and `regedit` shows past ones under `HKLM\SYSTEM\CurrentControlSet\Enum\DISPLAY`. `Uninstall-Override.cmd -All` removes every override this project wrote, on either node.

### HDR on this path

GitHub issue [#4](https://github.com/bindeman/2026-apple-studio-display-xdr-windows-override/issues/4) reports 5K @ 120 Hz working on an RTX 4090 with this cable type, but no HDR. Windows Settings labeled the XDR "Wired Display", and package `v0.1.0` did not recognize the display at all, so neither the control panel's HDR toggle nor `Enable-HDR.cmd` could reach it. Newer packages also match the display by its EDID vendor/product IDs and, failing that, by being the only active `5120 x 2880` target. If HDR still does not turn on, run `Support-Report.cmd`: the `All active DisplayConfig targets` list shows what Windows reports for every display.

## Black Screen With DP-to-Thunderbolt

If a DisplayPort-to-USB-C/Thunderbolt cable or adapter gives a black screen, this project cannot fix that in software unless Windows can at least see a monitor device.

Check:

```powershell
Get-PnpDevice -Class Monitor -PresentOnly
```

If no new `DISPLAY\...` monitor appears, Windows did not receive a usable EDID from the display. The EDID override installer has nothing to bind to.

## Direction Matters

Most USB-C-to-DisplayPort cables are one-way:

```text
USB-C / Thunderbolt host -> DisplayPort monitor
```

That is the opposite of what is needed here.

For an Apple display, the needed direction is:

```text
DisplayPort source -> USB-C display input
```

The cable/adapter must explicitly support that direction. A cable described only as "USB-C to DisplayPort" usually will not work in reverse.

## Thunderbolt Is Not Just A Connector

A USB-C connector does not guarantee Thunderbolt or USB4 tunneling.

There are several different paths:

```text
Thunderbolt / USB4 tunneling
DisplayPort Alt Mode over USB-C
Active DisplayPort source to USB-C display conversion
Passive cable with the wrong direction
```

Studio Display XDR's full feature set depends on the Thunderbolt/USB4 path. A DisplayPort-to-USB-C video path may lose some of:

- camera
- speakers / microphone
- USB hub features
- Apple HID brightness control
- HDR / Adaptive Sync behavior

Some DisplayPort-to-USB-C cables also carry a USB connection. The issue #4 support report shows the XDR's brightness HID, camera and audio working over such a cable.

## Expected Limits

DisplayPort 1.4 carries 5K @ 120 Hz only with DSC, and support depends on the GPU driver and the cable.

Practical expectations:

- `5K @ 120 Hz`: reported working on NVIDIA RTX 40-series with driver 621.47 or newer and a DisplayPort-source-to-USB-C-display cable (see above). Other GPUs and cables are untested.
- `5K @ 60 Hz`: plausible with the right active DP-source-to-USB-C-display cable.
- USB features and brightness: only if the cable also carries a working USB data path.

## What This Repo Can Support

This repo can help when Windows sees the display but exposes bad modes, for example:

```text
DISPLAY\MS_0001           (Thunderbolt / USB4 fallback)
DISPLAY\Default_Monitor   (older NVIDIA drivers over DisplayPort)
1920x1080 only, or 640x480
```

In that case, the EDID override may expose the correct native modes.

This repo cannot make a black-screen adapter path work when the GPU, adapter, and display never complete link training or EDID discovery.

## Recommended Troubleshooting

1. Use the included Apple Thunderbolt cable through a PC Thunderbolt/USB4 port first.
2. Confirm the display works at `5120x2880 @ 120 Hz`.
3. Only then test DP adapters.
4. For DP adapter tests, use a cable explicitly described as `DisplayPort source to USB-C display`.
5. On NVIDIA, update to driver 621.47 or newer before anything else.
6. After connecting the adapter, check whether Windows sees a new monitor with `Get-PnpDevice -Class Monitor -PresentOnly`.
7. If it appears as a fallback monitor (`MS_0001` or `Default_Monitor`), try the EDID override; on an NVIDIA driver older than 621.47, use `-NoTiles`.
8. If the screen is black and no monitor appears, treat it as a hardware/adapter incompatibility.
