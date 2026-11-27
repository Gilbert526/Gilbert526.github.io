# Resize photos dropped into ./gallery into web-ready copies, record their
# camera metadata, and look up their GPS position once per location.
#
# Location lookup uses the Overpass API (is_in query), which returns every
# administrative boundary containing the point together with its real
# admin_level, so no per-country rules are needed. Levels 2..8 are stored.
#
#   gallery/<name>.jpg  -> assets/images/gallery/<slug>.jpg          (max 1600px wide)
#                       -> assets/images/gallery/thumbs/<slug>.jpg   (max 600px wide)
#                       -> _data/gallery_generated.json              (manifest, date desc)
#                       -> _data/places.json                         (location cache)
#
# The manifest stores only year-month (taken_at) plus camera info and a place
# map; raw GPS coordinates are never written anywhere. An output is rebuilt
# when the source file changed (mtime/size) or when its manifest entry is from an
# older schema. Pass -Force to rebuild everything, -NoGeocode to skip lookups,
# -RefreshPlaces to re-query locations (e.g. after changing the endpoint).
#
# EXIF orientation is applied; other metadata is dropped from the image itself.
# Output is always JPEG (transparency is flattened onto white).

[CmdletBinding()]
param(
    [string]$SourceDir,
    [string]$OutputDir,
    [string]$ManifestPath,
    [string]$PlaceCachePath,
    [int]$FullWidth = 1600,
    [int]$ThumbWidth = 600,
    [int]$FullQuality = 82,
    [int]$ThumbQuality = 78,
    [string]$UserAgent = 'mikanmikan-blog-gallery/1.0 (+https://www.mikanmikan.cc)',
    [string[]]$OverpassUrl = @(
        'https://overpass-api.de/api/interpreter',
        'https://z.overpass-api.de/api/interpreter',
        'https://overpass.kumi.systems/api/interpreter',
        'https://overpass.private.coffee/api/interpreter',
        'https://overpass.osm.ch/api/interpreter',
        'https://overpass.osm.jp/api/interpreter',
        'https://overpass.openstreetmap.ru/api/interpreter',
        'https://maps.mail.ru/osm/tools/overpass/api/interpreter'
    ),
    [string]$Proxy,
    [int]$TimeoutSec = 20,
    [switch]$Force,
    [switch]$NoGeocode,
    [switch]$RetryPlaces,
    [switch]$RefreshPlaces,
    [switch]$ForcePlaces
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
try {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
} catch { }

$siteRoot = Split-Path $PSScriptRoot -Parent
if (-not $SourceDir) { $SourceDir = Join-Path $siteRoot 'gallery' }
if (-not $OutputDir) { $OutputDir = Join-Path $siteRoot 'assets\images\gallery' }
if (-not $ManifestPath) { $ManifestPath = Join-Path $siteRoot '_data\gallery_generated.json' }
if (-not $PlaceCachePath) { $PlaceCachePath = Join-Path $siteRoot '_data\places.json' }
$thumbDir = Join-Path $OutputDir 'thumbs'

New-Item -ItemType Directory -Force -Path $SourceDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null
New-Item -ItemType Directory -Force -Path $thumbDir | Out-Null
New-Item -ItemType Directory -Force -Path (Split-Path $ManifestPath -Parent) | Out-Null

$jpegCodec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() |
    Where-Object { $_.MimeType -eq 'image/jpeg' } |
    Select-Object -First 1

# ---------------------------------------------------------------- image helpers

function Get-Slug([string]$fileName) {
    $base = [System.IO.Path]::GetFileNameWithoutExtension($fileName).ToLowerInvariant()
    $slug = [regex]::Replace($base, '[^a-z0-9]+', '-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) {
        $sha = [System.Security.Cryptography.SHA1]::Create()
        try {
            $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($fileName))
        } finally { $sha.Dispose() }
        $slug = 'img-' + ([System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant().Substring(0, 10))
    }
    return $slug
}

function Open-Oriented([string]$path) {
    $image = [System.Drawing.Image]::FromFile($path)
    try {
        if ($image.PropertyIdList -contains 0x0112) {
            $orientation = [System.BitConverter]::ToUInt16($image.GetPropertyItem(0x0112).Value, 0)
            switch ($orientation) {
                3 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate180FlipNone) }
                6 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate90FlipNone) }
                8 { $image.RotateFlip([System.Drawing.RotateFlipType]::Rotate270FlipNone) }
            }
        }
    } catch {
        # Corrupt EXIF is not fatal; just use the pixels as-is.
    }
    return $image
}

function Save-Resized($image, [int]$maxWidth, [int]$quality, [string]$path) {
    $ratio = [Math]::Min(1.0, $maxWidth / $image.Width)
    $width = [int][Math]::Max(1, [Math]::Round($image.Width * $ratio))
    $height = [int][Math]::Max(1, [Math]::Round($image.Height * $ratio))

    $bitmap = New-Object -TypeName System.Drawing.Bitmap -ArgumentList $width, $height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
        $graphics.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
        $graphics.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
        $graphics.Clear([System.Drawing.Color]::White)
        $graphics.DrawImage($image, 0, 0, $width, $height)
    } finally {
        $graphics.Dispose()
    }

    $encoderParams = New-Object -TypeName System.Drawing.Imaging.EncoderParameters -ArgumentList 1
    try {
        $encoderParams.Param[0] = New-Object -TypeName System.Drawing.Imaging.EncoderParameter -ArgumentList ([System.Drawing.Imaging.Encoder]::Quality), ([long]$quality)
        $bitmap.Save($path, $jpegCodec, $encoderParams)
    } finally {
        $encoderParams.Dispose()
        $bitmap.Dispose()
    }

    return @{ Width = $width; Height = $height }
}

# ----------------------------------------------------------------- exif helpers

function Get-ExifBytes($image, [int]$id) {
    try {
        if ($image.PropertyIdList -contains $id) { return $image.GetPropertyItem($id).Value }
    } catch { }
    return $null
}

function Get-ExifText($image, [int]$id) {
    $bytes = Get-ExifBytes $image $id
    if (-not $bytes) { return $null }
    $text = [System.Text.Encoding]::ASCII.GetString($bytes).Trim([char]0, [char]32)
    if ([string]::IsNullOrWhiteSpace($text)) { return $null }
    return $text
}

function Get-ExifUShorts($image, [int]$id) {
    $bytes = Get-ExifBytes $image $id
    if (-not $bytes) { return @() }
    $values = @()
    for ($i = 0; $i + 1 -lt $bytes.Length; $i += 2) { $values += [System.BitConverter]::ToUInt16($bytes, $i) }
    return $values
}

function Get-ExifRational($image, [int]$id) {
    $bytes = Get-ExifBytes $image $id
    if (-not $bytes -or $bytes.Length -lt 8) { return $null }
    $num = [System.BitConverter]::ToUInt32($bytes, 0)
    $den = [System.BitConverter]::ToUInt32($bytes, 4)
    if ($den -eq 0) { return $null }
    return [double]$num / [double]$den
}

function Get-ExifDateTime($image, [int]$id) {
    $text = Get-ExifText $image $id
    if (-not $text) { return $null }
    $formats = @('yyyy:MM:dd HH:mm:ss', 'yyyy-MM-dd HH:mm:ss', 'yyyy:MM:dd HH:mm')
    foreach ($format in $formats) {
        $parsed = [datetime]::MinValue
        if ([datetime]::TryParseExact($text, $format, [System.Globalization.CultureInfo]::InvariantCulture, [System.Globalization.DateTimeStyles]::None, [ref]$parsed)) {
            return $parsed
        }
    }
    return $null
}

function Get-ExifGps($image) {
    $latBytes = Get-ExifBytes $image 0x0002
    $lonBytes = Get-ExifBytes $image 0x0004
    if (-not $latBytes -or -not $lonBytes -or $latBytes.Length -lt 24 -or $lonBytes.Length -lt 24) { return $null }

    function Convert-Dms([byte[]]$bytes) {
        $parts = @()
        for ($i = 0; $i -lt 3; $i++) {
            $num = [System.BitConverter]::ToUInt32($bytes, $i * 8)
            $den = [System.BitConverter]::ToUInt32($bytes, $i * 8 + 4)
            if ($den -eq 0) { return $null }
            $parts += ([double]$num / [double]$den)
        }
        return $parts[0] + ($parts[1] / 60) + ($parts[2] / 3600)
    }

    $lat = Convert-Dms $latBytes
    $lon = Convert-Dms $lonBytes
    if ($null -eq $lat -or $null -eq $lon) { return $null }

    $latRef = Get-ExifText $image 0x0001
    $lonRef = Get-ExifText $image 0x0003
    if ($latRef -eq 'S') { $lat = -$lat }
    if ($lonRef -eq 'W') { $lon = -$lon }
    if (($lat -eq 0) -and ($lon -eq 0)) { return $null }
    return @{ lat = $lat; lon = $lon }
}

function Format-Aperture([double]$value) {
    if ($value -le 0) { return $null }
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $rounded = [Math]::Round($value, 1)
    if ($rounded -eq [Math]::Floor($rounded)) { return ('f/{0}' -f [int]$rounded) }
    return 'f/' + $rounded.ToString('0.0', $invariant)
}

function Format-Shutter([double]$seconds) {
    if ($seconds -le 0) { return $null }
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    if ($seconds -ge 1) {
        if ($seconds -eq [Math]::Floor($seconds)) { return ('{0}s' -f [int]$seconds) }
        return $seconds.ToString('0.0', $invariant) + 's'
    }
    return ('1/{0}' -f [int][Math]::Round(1 / $seconds))
}

function Get-PhotoMeta($image, $file) {
    $make = Get-ExifText $image 0x010F
    $model = Get-ExifText $image 0x0110
    $camera = $null
    if ($make -and $model) {
        # "NIKON CORPORATION" + "NIKON Z 6" would read badly; keep the model alone
        # when it already contains the manufacturer name.
        $makeWord = ($make -split '\s+')[0]
        if ($model -like "*$makeWord*") { $camera = $model }
        else { $camera = "$make $model" }
    } elseif ($model) { $camera = $model } elseif ($make) { $camera = $make }

    $isoValues = Get-ExifUShorts $image 0x8827
    $iso = $null
    if ($isoValues.Count -gt 0 -and $isoValues[0] -gt 0) { $iso = [int]$isoValues[0] }

    $taken = Get-ExifDateTime $image 0x9003
    if (-not $taken) { $taken = Get-ExifDateTime $image 0x0132 }
    if (-not $taken) { $taken = $file.LastWriteTime }

    return [pscustomobject]@{
        camera   = $camera
        lens     = Get-ExifText $image 0xA434
        aperture = Format-Aperture (Get-ExifRational $image 0x829D)
        shutter  = Format-Shutter (Get-ExifRational $image 0x829A)
        iso      = $iso
        taken    = $taken
        gps      = Get-ExifGps $image
    }
}

# ------------------------------------------------------------- reverse geocoding

$placeCache = @{}
if (Test-Path -LiteralPath $PlaceCachePath) {
    try {
        $rawPlaces = Get-Content -LiteralPath $PlaceCachePath -Raw | ConvertFrom-Json
        if ($rawPlaces.schema -eq 5 -and $rawPlaces.places) {
            foreach ($prop in $rawPlaces.places.PSObject.Properties) {
                $placeCache[$prop.Name] = $prop.Value
            }
        } else {
            Write-Output '[gallery] places cache uses an older format, every location will be queried again'
        }
    } catch {
        Write-Warning '[gallery] could not read places cache, starting fresh'
    }
}
$placeCacheDirty = $false
$lastRequestAt = [datetime]::MinValue

# Remember the last endpoint that actually answered, so the next run does not
# spend a minute rediscovering it.
$endpointFile = Join-Path $siteRoot '.overpass-endpoint'
$script:activeEndpoint = $null
$script:networkDown = $false
if (Test-Path -LiteralPath $endpointFile) {
    $savedEndpoint = (Get-Content -LiteralPath $endpointFile -Raw).Trim()
    if ($savedEndpoint) { $script:activeEndpoint = $savedEndpoint }
}

function Save-PlaceCache {
    if (-not $script:placeCacheDirty) { return }
    $cacheObject = [pscustomobject]@{
        schema = 5
        places = [pscustomobject]$script:placeCache
    }
    $cacheJson = $cacheObject | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($PlaceCachePath, $cacheJson, (New-Object System.Text.UTF8Encoding($false)))
    $script:placeCacheDirty = $false
}

function Get-PlaceKey([double]$lat, [double]$lon) {
    $invariant = [System.Globalization.CultureInfo]::InvariantCulture
    $rounded = $lat.ToString('0.00', $invariant) + ',' + $lon.ToString('0.00', $invariant)
    $sha = [System.Security.Cryptography.SHA1]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($rounded))
    } finally { $sha.Dispose() }
    return [System.BitConverter]::ToString($bytes).Replace('-', '').ToLowerInvariant().Substring(0, 12)
}

function Invoke-Overpass([double]$lat, [double]$lon) {
    $query = '[out:json][timeout:25];is_in({0},{1});out tags;' -f $lat, $lon

    # Try the endpoint that worked last time first, then walk the mirror list.
    $endpoints = @()
    if ($script:activeEndpoint) { $endpoints += $script:activeEndpoint }
    foreach ($url in $OverpassUrl) {
        if ($endpoints -notcontains $url) { $endpoints += $url }
    }

    $lastError = $null
    foreach ($endpoint in $endpoints) {
        for ($attempt = 1; $attempt -le 2; $attempt++) {
            try {
                $wait = 1.5 - ((Get-Date) - $script:lastRequestAt).TotalSeconds
                if ($wait -gt 0) { Start-Sleep -Milliseconds ([int]($wait * 1000)) }

                $request = @{
                    Uri        = $endpoint
                    Method     = 'Post'
                    Body       = @{ data = $query }
                    Headers    = @{ 'User-Agent' = $UserAgent; 'Accept' = 'application/json' }
                    TimeoutSec = $TimeoutSec
                }
                if ($Proxy) { $request.Proxy = $Proxy }

                $response = Invoke-RestMethod @request
                $script:lastRequestAt = Get-Date

                if ($response.remark) { throw [string]$response.remark }

                if ($script:activeEndpoint -ne $endpoint) {
                    $script:activeEndpoint = $endpoint
                    [System.IO.File]::WriteAllText($endpointFile, $endpoint, (New-Object System.Text.UTF8Encoding($false)))
                    Write-Output ('[gallery] using overpass endpoint {0}' -f $endpoint)
                }
                return $response.elements
            } catch {
                $lastError = $_.Exception.Message
                # 502/503/504 are usually transient; give the same mirror one retry.
                $retryable = $lastError -match '\b(502|503|504)\b'
                if ($attempt -lt 2 -and $retryable) {
                    Write-Output ('[gallery] retrying {0} after: {1}' -f $endpoint, $lastError)
                    Start-Sleep -Seconds 2
                    continue
                }
                Write-Warning ('[gallery] endpoint failed: {0} ({1})' -f $endpoint, $lastError)
                break
            }
        }
    }

    $script:networkDown = $true
    Write-Warning '[gallery] every mirror failed; skipping the rest of the lookups in this run'
    throw ('no overpass endpoint answered: ' + $lastError)
}
# Overpass gives us the real admin_level of every boundary containing the point,
# so no per-country mapping is needed. Levels outside 2..8 are dropped.
$script:Levels = @(2, 3, 4, 5, 6, 7, 8)

# Turns the is_in result into two ordered maps ("2".."8" -> name). Every level is
# present; missing ones stay empty so the template can index them directly.
function ConvertFrom-Overpass($elements) {
    if (-not $elements) { return $null }

    $zh = [ordered]@{}
    $local = [ordered]@{}
    foreach ($level in $script:Levels) {
        $zh[[string]$level] = ''
        $local[[string]$level] = ''
    }

    $boundaries = @()
    foreach ($element in $elements) {
        $tags = $element.tags
        if (-not $tags) { continue }
        if ([string]$tags.boundary -ne 'administrative') { continue }

        $level = 0
        if (-not [int]::TryParse([string]$tags.admin_level, [ref]$level)) { continue }
        if ($level -lt 2 -or $level -gt 8) { continue }

        $boundaries += [pscustomobject]@{ Level = $level; Tags = $tags }
    }

    $seenZh = @{}
    $seenLocal = @{}

    foreach ($entry in ($boundaries | Sort-Object Level)) {
        $key = [string]$entry.Level

        $localName = ([string]$entry.Tags.name).Trim()
        $zhRaw = [string]$entry.Tags.'name:zh'
        if (-not $zhRaw) { $zhRaw = [string]$entry.Tags.'name:zh-Hans' }
        $zhName = if ($zhRaw) { Get-PrimaryName $zhRaw } else { $localName }

        if ($localName -and -not $local[$key] -and -not $seenLocal.ContainsKey($localName)) {
            $local[$key] = $localName
            $seenLocal[$localName] = $true
        }
        if ($zhName -and -not $zh[$key] -and -not $seenZh.ContainsKey($zhName)) {
            $zh[$key] = $zhName
            $seenZh[$zhName] = $true
        }
    }

    $filled = @($zh.Values | Where-Object { $_ }).Count + @($local.Values | Where-Object { $_ }).Count
    if ($filled -eq 0) { return $null }

    return [pscustomobject]@{ zh = $zh; local = $local; source = 'overpass' }
}

# Chinese names in OSM often look like "宫城县；宮城縣" (simplified; traditional).
# Keep the first segment only; traditional belongs to a later i18n pass.
function Get-PrimaryName([string]$value) {
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    $first = ($value -split '[;；]')[0].Trim()
    if ([string]::IsNullOrWhiteSpace($first)) { return $value.Trim() }
    return $first
}

function Get-PlaceText($place) {
    if (-not $place -or -not $place.zh) { return '' }

    $values = @()
    if ($place.zh -is [System.Collections.IDictionary]) {
        $values = @($place.zh.Values)
    } elseif ($place.zh -is [pscustomobject]) {
        foreach ($prop in $place.zh.PSObject.Properties) { $values += $prop.Value }
    }

    return ((@($values) | Where-Object { $_ }) -join ' ')
}

function Resolve-Place([double]$lat, [double]$lon, [switch]$Refresh) {
    $key = Get-PlaceKey $lat $lon
    if (-not $Refresh -and $placeCache.ContainsKey($key)) { return $placeCache[$key] }
    if ($NoGeocode) { return $null }
    if ($script:networkDown) { return $null }

    try {
        $elements = Invoke-Overpass $lat $lon
        $place = ConvertFrom-Overpass $elements
        if (-not $place) { return $null }
        $placeCache[$key] = $place
        $script:placeCacheDirty = $true
        Save-PlaceCache
        return $place
    } catch {
        Write-Warning ('[gallery] geocode failed ({0}, {1}): {2}' -f $lat, $lon, $_.Exception.Message)
        return $null
    }
}

# ---------------------------------------------------------------- manifest load

$previous = @{}
if (Test-Path -LiteralPath $ManifestPath) {
    try {
        $raw = Get-Content -LiteralPath $ManifestPath -Raw | ConvertFrom-Json
        foreach ($item in @($raw.items)) {
            if ($item -and $item.file) { $previous[[string]$item.file] = $item }
        }
    } catch {
        Write-Warning '[gallery] could not read manifest, rebuilding it'
    }
}

# ------------------------------------------------------------------ main loop

$extensions = @('.jpg', '.jpeg', '.png', '.bmp', '.gif')
$photos = Get-ChildItem -LiteralPath $SourceDir -File |
    Where-Object { $extensions -contains $_.Extension.ToLowerInvariant() } |
    Sort-Object Name

$entries = New-Object System.Collections.ArrayList
$seen = @{}
$converted = 0
$skipped = 0
$failed = 0

foreach ($photo in $photos) {
    $slug = Get-Slug $photo.Name
    $seen[$slug] = $true
    $fullPath = Join-Path $OutputDir ($slug + '.jpg')
    $thumbPath = Join-Path $thumbDir ($slug + '.jpg')
    $mtime = [DateTimeOffset]::new($photo.LastWriteTimeUtc).ToUnixTimeSeconds()
    $size = $photo.Length

    $old = $previous[$slug]
    $outputsExist = (Test-Path -LiteralPath $fullPath) -and (Test-Path -LiteralPath $thumbPath)
    $sourceUnchanged = $old -and ([long]$old.source_mtime -eq $mtime) -and ([long]$old.source_size -eq $size)

    if (-not $Force -and $outputsExist -and $sourceUnchanged -and $old.taken_at) {
        # Reused entries only carry year-month; that is enough to keep them in
        # the right month bucket when the list is sorted again below.
        if (-not ($old.PSObject.Properties.Name -contains '_sort')) {
            $old | Add-Member -NotePropertyName _sort -NotePropertyValue ([string]$old.taken_at) -Force
        }
        [void]$entries.Add($old)
        $skipped++
        continue
    }

    try {
        $image = Open-Oriented $photo.FullName
        try {
            $meta = Get-PhotoMeta $image $photo
            $full = Save-Resized $image $FullWidth $FullQuality $fullPath
            [void](Save-Resized $image $ThumbWidth $ThumbQuality $thumbPath)
        } finally {
            $image.Dispose()
        }

        $place = $null
        if ($meta.gps) { $place = Resolve-Place $meta.gps.lat $meta.gps.lon }

        $converted++
        [void]$entries.Add([pscustomobject]@{
            file         = $slug
            full         = '/assets/images/gallery/' + $slug + '.jpg'
            thumb        = '/assets/images/gallery/thumbs/' + $slug + '.jpg'
            width        = $full.Width
            height       = $full.Height
            source       = $photo.Name
            source_mtime = $mtime
            source_size  = $size
            taken_at     = $meta.taken.ToString('yyyy-MM')
            meta         = [pscustomobject]@{
                camera   = $meta.camera
                lens     = $meta.lens
                aperture = $meta.aperture
                shutter  = $meta.shutter
                iso      = $meta.iso
            }
            place        = $place
            _sort        = $meta.taken.ToString('yyyy-MM-dd HH:mm:ss')
        })
        Write-Output ('[gallery] {0} -> {1}.jpg  {2}x{3}  {4}  {5}' -f $photo.Name, $slug, $full.Width, $full.Height, $meta.taken.ToString('yyyy-MM'), (Get-PlaceText $place))
    } catch {
        $failed++
        Write-Warning ('[gallery] skipped {0}: {1}' -f $photo.Name, $_.Exception.Message)
    }
}

# Retry place lookups for entries that have a source file but no place label.
# -RefreshPlaces re-queries even entries that already have a label (use it after
# changing how labels are assembled).
if ($RetryPlaces -or $RefreshPlaces) {
    foreach ($entry in @($entries)) {
        if (-not $RefreshPlaces -and $entry.place) { continue }

        # Skip entries that already came from Overpass, so repeated runs make
        # progress instead of re-querying everything. Data produced by the old
        # Nominatim mapping has no source marker and is re-fetched.
        if ($RefreshPlaces -and -not $ForcePlaces -and $entry.place) {
            if ($entry.place.source -eq 'overpass') { continue }
        }
        $sourcePath = Join-Path $SourceDir $entry.source
        if (-not (Test-Path -LiteralPath $sourcePath)) { continue }
        try {
            $image = [System.Drawing.Image]::FromFile($sourcePath)
            try { $gps = Get-ExifGps $image } finally { $image.Dispose() }
            if (-not $gps) { continue }
            $place = Resolve-Place $gps.lat $gps.lon -Refresh:$RefreshPlaces
            if ($place) {
                $entry.place = $place
                Write-Output ('[gallery] place updated for {0}: {1}' -f $entry.file, (Get-PlaceText $place))
            } elseif ($entry.place) {
                Write-Warning ('[gallery] keeping previous place for {0}' -f $entry.file)
            }
        } catch {
            Write-Warning ('[gallery] retry failed for {0}' -f $entry.file)
        }
    }
}

# Keep entries whose source is gone but whose generated files still exist.
foreach ($slug in $previous.Keys) {
    if ($seen.ContainsKey($slug)) { continue }
    $old = $previous[$slug]
    $fullPath = Join-Path $siteRoot ($old.full.TrimStart('/') -replace '/', '\')
    $thumbPath = Join-Path $siteRoot ($old.thumb.TrimStart('/') -replace '/', '\')
    if ((Test-Path -LiteralPath $fullPath) -and (Test-Path -LiteralPath $thumbPath)) {
        if (-not ($old.PSObject.Properties.Name -contains '_sort')) {
            $old | Add-Member -NotePropertyName _sort -NotePropertyValue ([string]$old.taken_at) -Force
        }
        [void]$entries.Add($old)
    }
}

# Newest first. Entries without _sort (source removed) fall back to file name.
$sorted = $entries | Sort-Object -Property @{ Expression = { if ($_.PSObject.Properties.Name -contains '_sort') { $_._sort } else { '' } } } -Descending
$clean = @()
foreach ($entry in $sorted) {
    if ($entry.PSObject.Properties.Name -contains '_sort') { $entry.PSObject.Properties.Remove('_sort') }
    $clean += $entry
}

$manifest = [pscustomobject]@{
    schema       = 5
    generated_at = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    items        = @($clean)
}
$json = $manifest | ConvertTo-Json -Depth 6
[System.IO.File]::WriteAllText($ManifestPath, $json, (New-Object System.Text.UTF8Encoding($false)))

Save-PlaceCache

Write-Output ('[gallery] {0} converted, {1} unchanged, {2} failed, {3} items' -f $converted, $skipped, $failed, $clean.Count)


