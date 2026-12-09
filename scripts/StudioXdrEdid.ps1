# EDID helpers shared by the status script and the package tests. Dot-source this file.
# Windows PowerShell 5.1 compatible.

function Get-StudioXdrDisplayIdBlocks {
    # Lists the data blocks of one DisplayID extension block (EDID extension tag 0x70).
    param(
        [byte[]]$Edid,
        [int]$BlockIndex
    )

    $base = $BlockIndex * 128
    if ($Edid.Length -lt $base + 128 -or $Edid[$base] -ne 0x70) {
        return @()
    }

    # Byte 1 is the DisplayID version, byte 2 the section length; data blocks start at byte 5.
    $sectionLength = [int]$Edid[$base + 2]
    $offset = 5
    $end = [math]::Min(5 + $sectionLength, 126)
    $blocks = @()
    while ($offset + 3 -le $end) {
        $tag = [int]$Edid[$base + $offset]
        $revision = [int]$Edid[$base + $offset + 1]
        $length = [int]$Edid[$base + $offset + 2]
        if ($tag -eq 0 -and $revision -eq 0 -and $length -eq 0) {
            break
        }

        $blocks += [pscustomobject]@{
            Tag = $tag
            Offset = $offset
            Length = $length
        }
        $offset += 3 + $length
    }

    $blocks
}

function Get-StudioXdrEdidSummary {
    # Identity, checksum state, and the blocks that matter for this display:
    # the DisplayID Tiled Display Topology block (tag 0x12, or 0x28 in DisplayID 2.0) that
    # older NVIDIA drivers mishandle over DisplayPort, and the CTA-861 HDR static metadata block.
    param([byte[]]$Edid)

    if (-not $Edid -or $Edid.Length -lt 128) {
        return $null
    }

    $manufacturerWord = ([int]$Edid[8] -shl 8) -bor [int]$Edid[9]
    $manufacturer = -join @(10, 5, 0 | ForEach-Object { [char]((($manufacturerWord -shr $_) -band 0x1F) + 64) })
    $product = "{0:X2}{1:X2}" -f $Edid[11], $Edid[10]

    $name = ""
    for ($descriptor = 0; $descriptor -lt 4; $descriptor++) {
        $offset = 54 + 18 * $descriptor
        if ($Edid[$offset] -eq 0 -and $Edid[$offset + 1] -eq 0 -and $Edid[$offset + 3] -eq 0xFC) {
            $name = ([Text.Encoding]::ASCII.GetString($Edid, $offset + 5, 13) -split "`n")[0].Trim()
        }
    }

    $blockCount = [int][math]::Floor($Edid.Length / 128)
    $checksumsOk = $true
    $tiledTopology = $false
    $hdrStaticMetadata = $false
    for ($block = 0; $block -lt $blockCount; $block++) {
        $base = $block * 128
        $sum = 0
        for ($i = 0; $i -lt 128; $i++) {
            $sum += $Edid[$base + $i]
        }
        if ($sum % 256 -ne 0) {
            $checksumsOk = $false
        }

        if ($block -gt 0 -and $Edid[$base] -eq 0x70) {
            if (@(Get-StudioXdrDisplayIdBlocks -Edid $Edid -BlockIndex $block | Where-Object { $_.Tag -eq 0x12 -or $_.Tag -eq 0x28 }).Count -gt 0) {
                $tiledTopology = $true
            }
        }

        if ($block -gt 0 -and $Edid[$base] -eq 0x02) {
            # CTA-861 data block collection runs from byte 4 to the DTD offset in byte 2.
            $dtdOffset = [int]$Edid[$base + 2]
            $offset = 4
            while ($offset -lt $dtdOffset -and $offset -lt 127) {
                $tagCode = [int]$Edid[$base + $offset] -shr 5
                $length = [int]$Edid[$base + $offset] -band 0x1F
                if ($tagCode -eq 7 -and $length -ge 1 -and $Edid[$base + $offset + 1] -eq 6) {
                    $hdrStaticMetadata = $true
                }
                $offset += 1 + $length
            }
        }
    }

    [pscustomobject]@{
        Manufacturer = $manufacturer
        Product = $product
        Name = $name
        Blocks = $blockCount
        ChecksumsOk = $checksumsOk
        TiledTopologyBlock = $tiledTopology
        HdrStaticMetadata = $hdrStaticMetadata
    }
}

function Read-StudioXdrEdidOverride {
    # Reassembles an EDID_OVERRIDE key's numbered 128-byte values ("0", "1", ...) into one EDID.
    param([string]$OverridePath)

    if (-not (Test-Path -LiteralPath $OverridePath)) {
        return $null
    }

    $key = Get-Item -LiteralPath $OverridePath
    $bytes = New-Object System.Collections.Generic.List[byte]
    for ($i = 0; $i -lt 256; $i++) {
        $value = $key.GetValue([string]$i)
        if (-not ($value -is [byte[]])) {
            break
        }
        $bytes.AddRange([byte[]]$value)
    }

    if ($bytes.Count -eq 0) {
        return $null
    }

    , $bytes.ToArray()
}
