param(
    [string]$Dest = (Join-Path ([Environment]::GetFolderPath("MyDocuments")) "RawTherapee\HaldCLUT"),
    [ValidateSet("auto", "clean", "merge")]
    [string]$Mode = "auto",
    [switch]$Overwrite,
    [switch]$SkipIwltbap,
    [switch]$SkipGoogleDrive,
    [switch]$Direct,
    [switch]$Strict
)
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Net.Http

$rangeHelperCs = @"
using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;

public sealed class PhosHttpRangeStream : Stream
{
    private readonly HttpClient _client;
    private readonly string _url;
    private readonly long _length;
    private readonly long _tailStart;
    private readonly byte[] _tailData;
    private long _pos;

    public PhosHttpRangeStream(HttpClient client, string url, long length)
    {
        _client = client;
        _url = url;
        _length = length;
        long tailSize = Math.Min(length, 256 * 1024);
        _tailStart = length - tailSize;
        _tailData = Fetch(_tailStart, length - 1);
    }

    private byte[] Fetch(long start, long end)
    {
        Exception last = null;
        for (int attempt = 1; attempt <= 3; attempt++)
        {
            try
            {
                using (var req = new HttpRequestMessage(HttpMethod.Get, _url))
                {
                    req.Headers.Range = new RangeHeaderValue(start, end);
                    using (var resp = _client.SendAsync(req, HttpCompletionOption.ResponseContentRead).GetAwaiter().GetResult())
                    {
                        resp.EnsureSuccessStatusCode();
                        return resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult();
                    }
                }
            }
            catch (Exception ex)
            {
                last = ex;
                if (attempt < 3) System.Threading.Thread.Sleep(1200 * attempt);
            }
        }
        throw new IOException("Range request failed (" + _url + " " + start + "-" + end + "): " + (last != null ? last.Message : "unknown"), last);
    }

    public override bool CanRead => true;
    public override bool CanSeek => true;
    public override bool CanWrite => false;
    public override long Length => _length;
    public override long Position
    {
        get => _pos;
        set => _pos = Math.Max(0, Math.Min(_length, value));
    }

    public override int Read(byte[] buffer, int offset, int count)
    {
        if (_pos >= _length || count <= 0) return 0;
        int want = (int)Math.Min(count, _length - _pos);
        byte[] chunk;
        if (_pos >= _tailStart)
        {
            int s = (int)(_pos - _tailStart);
            int avail = Math.Min(want, _tailData.Length - s);
            Buffer.BlockCopy(_tailData, s, buffer, offset, avail);
            _pos += avail;
            return avail;
        }
        chunk = Fetch(_pos, _pos + want - 1);
        int got = Math.Min(want, chunk.Length);
        Buffer.BlockCopy(chunk, 0, buffer, offset, got);
        _pos += got;
        return got;
    }

    public override long Seek(long offset, SeekOrigin origin)
    {
        long target = origin == SeekOrigin.Begin ? offset
            : origin == SeekOrigin.Current ? _pos + offset
            : _length + offset;
        _pos = Math.Max(0, Math.Min(_length, target));
        return _pos;
    }

    public override void Flush() { }
    public override void SetLength(long value) { throw new NotSupportedException(); }
    public override void Write(byte[] buffer, int offset, int count) { throw new NotSupportedException(); }
}
"@

if (-not ("PhosHttpRangeStream" -as [type])) {
    Add-Type -TypeDefinition $rangeHelperCs -ReferencedAssemblies System.Net.Http
}

$UserAgent = "Phos-Optional-LUT-Installer/4.9.2 (+https://zenodeng.com)"
$UrlRawTherapeeZip = "https://rawtherapee.com/shared/HaldCLUT.zip"
$UrlSowerbyZip     = "https://blog.sowerby.me/LUTs/Fujifilm-XTrans-III.zip"
$UrlIwltbapZip     = "https://luts.iwltbap.com/free/LUTs_Color_Grading_Pack_(Free)_by_IWLTBAP.zip"
$AbpyRepo          = @("abpy", "FujifilmCameraProfiles", "master", "provia%20conversion%20luts/")
$ImnzRepo          = @("imnz730", "LUTs", "master", "")
$UrlPictureFxSpring = "https://gmic.eu/color_presets/picturefx/clut/goldfx_spring_breeze.png"
$UrlPictureFx800T   = "https://drive.google.com/uc?export=download&id=1wcHcKKY2AW6vK-2i5MuB1OJglQ-qU6yw"

$RawTherapeeItems = @(
    @("常用推荐/Agfa Vista 200.png",                  "HaldCLUT/Color/Agfa/Agfa Vista 200.png"),
    @("常用推荐/Fuji 400H 2.png",                     "HaldCLUT/Color/Fuji/Fuji 400H 2.png"),
    @("常用推荐/Fuji Superia 400 2.png",              "HaldCLUT/Color/Fuji/Fuji Superia 400 2.png"),
    @("常用推荐/Ilford HP5 2.png",                    "HaldCLUT/Black-and-White/Ilford/Ilford HP5 2.png"),
    @("常用推荐/Kodak Ektar 100.png",                 "HaldCLUT/Color/Kodak/Kodak Ektar 100.png"),
    @("常用推荐/Kodak Kodachrome 64.png",             "HaldCLUT/Color/Kodak/Kodak Kodachrome 64.png"),
    @("常用推荐/Kodak Portra 400 2.png",              "HaldCLUT/Color/Kodak/Kodak Portra 400 2.png"),
    @("常用推荐/Kodak T-Max 400.png",                 "HaldCLUT/Black-and-White/Kodak/Kodak T-Max 400.png"),
    @("01_日常与经典胶片/Kodak Portra 160 2.png",     "HaldCLUT/Color/Kodak/Kodak Portra 160 2.png"),
    @("01_日常与经典胶片/Kodak Portra 400 NC 2.png",  "HaldCLUT/Color/Kodak/Kodak Portra 400 NC 2.png"),
    @("01_日常与经典胶片/Kodak Portra 800 2.png",     "HaldCLUT/Color/Kodak/Kodak Portra 800 2.png"),
    @("01_日常与经典胶片/Fuji Provia 100F.png",       "HaldCLUT/Color/Fuji/Fuji Provia 100F.png"),
    @("01_日常与经典胶片/Fuji Velvia 50.png",         "HaldCLUT/Color/Fuji/Fuji Velvia 50.png"),
    @("03_电影感与印片/TealOrange2.png",              "HaldCLUT/Color/CreativePack-1/TealOrange2.png"),
    @("03_电影感与印片/BleachBypass2.png",            "HaldCLUT/Color/CreativePack-1/BleachBypass2.png"),
    @("03_电影感与印片/DropBlues.png",                "HaldCLUT/Color/CreativePack-1/DropBlues.png"),
    @("04_拍立得复古/Polaroid 690 3.png",             "HaldCLUT/Color/Polaroid/Polaroid 690 3.png"),
    @("04_拍立得复古/Polaroid PX-70 3.png",           "HaldCLUT/Color/Polaroid/Polaroid PX-70 3.png")
)

$SowerbyItems = @(
    @("02_富士模拟/Fuji XTrans III - Classic Chrome.png", "Fuji XTrans III - Classic Chrome.png"),
    @("02_富士模拟/Fuji XTrans III - Pro Neg Hi.png",     "Fuji XTrans III - Pro Neg Hi.png"),
    @("02_富士模拟/Fuji XTrans III - Velvia.png",         "Fuji XTrans III - Velvia.png"),
    @("02_富士模拟/Fuji XTrans III - Acros.png",          "Fuji XTrans III - Acros.png"),
    @("02_富士模拟/Fuji XTrans III - Acros+Ye.png",       "Fuji XTrans III - Acros+Ye.png")
)

$AbpyItems = @(
    @("02_富士模拟/Fuji XTrans IV - Classic Neg (sRGB).cube",   "Provia%20to%20Classic%20Neg%20sRGB.cube"),
    @("02_富士模拟/Fuji XTrans IV - Nostalgic Neg (sRGB).cube", "Provia%20to%20Nostalgic%20Neg%20sRGB.cube"),
    @("02_富士模拟/Fuji XTrans IV - Bleach Bypass (sRGB).cube", "Provia%20to%20Bleach%20Bypass%20sRGB.cube")
)

$IwltbapItems = @(
    @("03_电影感与印片/IWLTBAP F-8700-V2-STD.cube",      "01 - Standard/F-8700-V2-STD.cube"),
    @("03_电影感与印片/IWLTBAP Aspen - Standard.cube",   "08 - Bonus/Aspen/IWLTBAP Aspen - Standard.cube"),
    @("03_电影感与印片/IWLTBAP Sedona - Standard.cube",  "08 - Bonus/Sedona/IWLTBAP Sedona - Standard.cube"),
    @("03_电影感与印片/IWLTBAP Humble - Standard.cube",  "08 - Bonus/Humble/IWLTBAP Humble - Standard.cube")
)

$handler = New-Object System.Net.Http.HttpClientHandler
$handler.AllowAutoRedirect = $true
$http = New-Object System.Net.Http.HttpClient($handler)
$http.Timeout = [TimeSpan]::FromSeconds(180)
$http.DefaultRequestHeaders.UserAgent.ParseAdd($UserAgent)

function Download-Bytes([string]$Url, [int]$Retries = 3, [int]$TimeoutSeconds = 45) {
    $lastErr = $null
    for ($attempt = 1; $attempt -le $Retries; $attempt++) {
        $cts = New-Object System.Threading.CancellationTokenSource([TimeSpan]::FromSeconds($TimeoutSeconds))
        try {
            $resp = $http.GetAsync($Url, $cts.Token).GetAwaiter().GetResult()
            $resp.EnsureSuccessStatusCode() | Out-Null
            return $resp.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        }
        catch {
            $lastErr = $_
            if ($attempt -lt $Retries) { Start-Sleep -Milliseconds (1200 * $attempt) }
        }
        finally {
            $cts.Dispose()
        }
    }
    throw "下载失败 ($Url): $lastErr"
}

function Get-GitHubRawCandidates([string[]]$RepoSpec, [string]$SubPath) {
    $owner = $RepoSpec[0]
    $repo = $RepoSpec[1]
    $branch = $RepoSpec[2]
    $fullPath = $RepoSpec[3] + $SubPath
    $urls = @(
        "https://cdn.jsdelivr.net/gh/$owner/$repo@$branch/$fullPath",
        "https://testingcf.jsdelivr.net/gh/$owner/$repo@$branch/$fullPath",
        "https://fastly.jsdelivr.net/gh/$owner/$repo@$branch/$fullPath",
        "https://raw.githubusercontent.com/$owner/$repo/$branch/$fullPath"
    )
    if ($Direct) {
        return @($urls[3], $urls[0], $urls[1], $urls[2])
    }
    return $urls
}

function Download-BytesCandidates([string[]]$Urls, [string]$Name, [scriptblock]$Validator = $null, [int]$RetriesPerUrl = 2, [int]$TimeoutSeconds = 25) {
    $lastErr = $null
    foreach ($u in $Urls) {
        for ($attempt = 1; $attempt -le $RetriesPerUrl; $attempt++) {
            try {
                $bytes = Download-Bytes -Url $u -Retries 1 -TimeoutSeconds $TimeoutSeconds
                if ($Validator) {
                    & $Validator $bytes $Name
                }
                return $bytes
            }
            catch {
                $lastErr = "$u -> $_"
                if ($attempt -lt $RetriesPerUrl) { Start-Sleep -Milliseconds (800 * $attempt) }
            }
        }
    }
    throw "所有候选源均下载失败 ($Name): $lastErr"
}

function Open-RemoteZip([string]$Url) {
    try {
        $req = New-Object System.Net.Http.HttpRequestMessage([System.Net.Http.HttpMethod]::Get, $Url)
        $req.Headers.Range = New-Object System.Net.Http.Headers.RangeHeaderValue(0, 15)
        $resp = $http.SendAsync($req, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
        if ([int]$resp.StatusCode -eq 206 -and $resp.Content.Headers.ContentRange -and $resp.Content.Headers.ContentRange.Length) {
            $totalLen = [long]$resp.Content.Headers.ContentRange.Length
            $resp.Dispose()
            $raw = New-Object PhosHttpRangeStream($http, $Url, $totalLen)
            $buf = New-Object System.IO.BufferedStream($raw, 524288)
            $zip = New-Object System.IO.Compression.ZipArchive($buf, [System.IO.Compression.ZipArchiveMode]::Read, $false)
            return @{ Zip = $zip; Stream = $buf; UsedRange = $true }
        }
        $resp.Dispose()
    }
    catch {
        # Fallback to full download
    }
    $bytes = Download-Bytes $Url
    $ms = New-Object System.IO.MemoryStream(, $bytes)
    $zip = New-Object System.IO.Compression.ZipArchive($ms, [System.IO.Compression.ZipArchiveMode]::Read, $false)
    return @{ Zip = $zip; Stream = $ms; UsedRange = $false }
}

function Read-ZipEntryBytes($Zip, [string]$EntryPath) {
    $entry = $Zip.GetEntry($EntryPath)
    if (-not $entry) {
        $entry = $Zip.Entries | Where-Object { $_.FullName -ieq $EntryPath -or $_.FullName.EndsWith("/" + $EntryPath, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
    }
    if (-not $entry) { throw "ZIP 中找不到条目: $EntryPath" }
    $s = $entry.Open()
    $ms = New-Object System.IO.MemoryStream
    try {
        $s.CopyTo($ms)
        return $ms.ToArray()
    }
    finally {
        $s.Dispose()
        $ms.Dispose()
    }
}

function Test-PngBytes([byte[]]$Bytes, [string]$Name) {
    if ($Bytes.Length -lt 1024 -or $Bytes[0] -ne 0x89 -or $Bytes[1] -ne 0x50 -or $Bytes[2] -ne 0x4E -or $Bytes[3] -ne 0x47) {
        throw "PNG 校验失败（可能未获取到有效图像）: $Name"
    }
}

function Parse-Cube1D([string]$Text, [string]$Name) {
    $size = 0
    $rmin = 0.0
    $rmax = 1.0
    $vals = New-Object System.Collections.Generic.List[double]
    foreach ($rawLine in ($Text -split "`r?`n")) {
        $idx = $rawLine.IndexOf('#')
        $line = if ($idx -ge 0) { $rawLine.Substring(0, $idx).Trim() } else { $rawLine.Trim() }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $up = $line.ToUpperInvariant()
        if ($up.StartsWith("LUT_1D_SIZE")) { $size = [int](($line -split '\s+')[-1]); continue }
        if ($up.StartsWith("LUT_1D_INPUT_RANGE")) {
            $sp = $line -split '\s+'
            $rmin = [double]::Parse($sp[1], [System.Globalization.CultureInfo]::InvariantCulture)
            $rmax = [double]::Parse($sp[2], [System.Globalization.CultureInfo]::InvariantCulture)
            continue
        }
        if ($up.StartsWith("TITLE") -or $up.StartsWith("DOMAIN_")) { continue }
        $parts = $line -split '\s+'
        if ($parts.Length -eq 3) {
            $vals.Add([double]::Parse($parts[0], [System.Globalization.CultureInfo]::InvariantCulture))
        }
    }
    if ($size -le 0 -or $vals.Count -ne $size) {
        throw "1D .cube 校验失败 ($Name): 声明=$size, 实际=$($vals.Count)"
    }
    return @{ Table = $vals.ToArray(); Min = $rmin; Max = $rmax }
}

function Parse-Cube3D([string]$Text, [string]$Name) {
    $size = 0
    $rList = New-Object System.Collections.Generic.List[double]
    $gList = New-Object System.Collections.Generic.List[double]
    $bList = New-Object System.Collections.Generic.List[double]
    foreach ($rawLine in ($Text -split "`r?`n")) {
        $idx = $rawLine.IndexOf('#')
        $line = if ($idx -ge 0) { $rawLine.Substring(0, $idx).Trim() } else { $rawLine.Trim() }
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $up = $line.ToUpperInvariant()
        if ($up.StartsWith("LUT_3D_SIZE")) { $size = [int](($line -split '\s+')[-1]); continue }
        if ($up.StartsWith("TITLE") -or $up.StartsWith("DOMAIN_") -or $up.StartsWith("LUT_1D_") -or $up.StartsWith("LUT_3D_INPUT_RANGE")) { continue }
        $parts = $line -split '\s+'
        if ($parts.Length -eq 3) {
            $rList.Add([double]::Parse($parts[0], [System.Globalization.CultureInfo]::InvariantCulture))
            $gList.Add([double]::Parse($parts[1], [System.Globalization.CultureInfo]::InvariantCulture))
            $bList.Add([double]::Parse($parts[2], [System.Globalization.CultureInfo]::InvariantCulture))
        }
    }
    if ($size -le 0 -or $rList.Count -ne ($size * $size * $size)) {
        throw ".cube 校验失败 ($Name): 声明维度=$size, 实际点数=$($rList.Count)"
    }
    return @{ Size = $size; R = $rList.ToArray(); G = $gList.ToArray(); B = $bList.ToArray() }
}

function Test-Cube1DBytes([byte[]]$Bytes, [string]$Name) {
    $text = [System.Text.Encoding]::UTF8.GetString($Bytes)
    if ($text.IndexOf("LUT_1D_SIZE", [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw "1D .cube 校验失败（缺少 LUT_1D_SIZE，可能被拦截为网页）: $Name"
    }
    $null = Parse-Cube1D $text $Name
}

function Test-CubeBytes([byte[]]$Bytes, [string]$Name) {
    $text = [System.Text.Encoding]::UTF8.GetString($Bytes)
    if ($text.IndexOf("LUT_3D_SIZE", [System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
        throw ".cube 校验失败（缺少 LUT_3D_SIZE，可能被拦截为网页）: $Name"
    }
    $null = Parse-Cube3D $text $Name
}

function Eval-1D([double]$X, $Cube1D) {
    $table = $Cube1D.Table
    $span = if ($Cube1D.Max -ne $Cube1D.Min) { $Cube1D.Max - $Cube1D.Min } else { 1.0 }
    $u = ($X - $Cube1D.Min) / $span
    if ($u -lt 0.0) { $u = 0.0 } elseif ($u -gt 1.0) { $u = 1.0 }
    $t = $u * ($table.Length - 1)
    $i0 = [int][Math]::Floor($t)
    $i1 = if ($i0 + 1 -lt $table.Length) { $i0 + 1 } else { $i0 }
    $f = $t - $i0
    return $table[$i0] * (1.0 - $f) + $table[$i1] * $f
}

function Bake-SrgbCineonFilm($S2L, $L2C, [string]$FilmText, [string]$Title, [int]$OutN = 33) {
    $film = Parse-Cube3D $FilmText $Title
    $n = $film.Size
    $nm1 = $n - 1
    $n2 = $n * $n
    $tR = $film.R; $tG = $film.G; $tB = $film.B

    $axis = New-Object double[] $OutN
    for ($i = 0; $i -lt $OutN; $i++) {
        $lin = Eval-1D ($i / [double]($OutN - 1)) $S2L
        $axis[$i] = Eval-1D $lin $L2C
    }

    $sb = New-Object System.Text.StringBuilder (33 * 33 * 33 * 30)
    $null = $sb.AppendLine("TITLE `"$Title`"")
    $null = $sb.AppendLine("# Baked by Phos Optional LUT Installer (Windows): sRGB -> Linear -> Cineon Log -> Film Print LUT")
    $null = $sb.AppendLine("LUT_3D_SIZE $OutN")
    $null = $sb.AppendLine("DOMAIN_MIN 0.0 0.0 0.0")
    $null = $sb.AppendLine("DOMAIN_MAX 1.0 1.0 1.0")
    $inv = [System.Globalization.CultureInfo]::InvariantCulture

    for ($bi = 0; $bi -lt $OutN; $bi++) {
        $cb = [Math]::Max(0.0, [Math]::Min(1.0, $axis[$bi])) * $nm1
        $b0 = [int]$cb; $b1 = if ($b0 -lt $nm1) { $b0 + 1 } else { $nm1 }; $fb = $cb - $b0; $fb0 = 1.0 - $fb
        for ($gi = 0; $gi -lt $OutN; $gi++) {
            $cg = [Math]::Max(0.0, [Math]::Min(1.0, $axis[$gi])) * $nm1
            $g0 = [int]$cg; $g1 = if ($g0 -lt $nm1) { $g0 + 1 } else { $nm1 }; $fg = $cg - $g0; $fg0 = 1.0 - $fg
            for ($ri = 0; $ri -lt $OutN; $ri++) {
                $cr = [Math]::Max(0.0, [Math]::Min(1.0, $axis[$ri])) * $nm1
                $r0 = [int]$cr; $r1 = if ($r0 -lt $nm1) { $r0 + 1 } else { $nm1 }; $fr = $cr - $r0; $fr0 = 1.0 - $fr

                $i000 = $r0 + $g0 * $n + $b0 * $n2; $i100 = $r1 + $g0 * $n + $b0 * $n2
                $i010 = $r0 + $g1 * $n + $b0 * $n2; $i110 = $r1 + $g1 * $n + $b0 * $n2
                $i001 = $r0 + $g0 * $n + $b1 * $n2; $i101 = $r1 + $g0 * $n + $b1 * $n2
                $i011 = $r0 + $g1 * $n + $b1 * $n2; $i111 = $r1 + $g1 * $n + $b1 * $n2

                $w000 = $fr0 * $fg0 * $fb0; $w100 = $fr * $fg0 * $fb0
                $w010 = $fr0 * $fg * $fb0;  $w110 = $fr * $fg * $fb0
                $w001 = $fr0 * $fg0 * $fb;  $w101 = $fr * $fg0 * $fb
                $w011 = $fr0 * $fg * $fb;   $w111 = $fr * $fg * $fb

                $or = [Math]::Max(0.0, [Math]::Min(1.0, $tR[$i000]*$w000 + $tR[$i100]*$w100 + $tR[$i010]*$w010 + $tR[$i110]*$w110 + $tR[$i001]*$w001 + $tR[$i101]*$w101 + $tR[$i011]*$w011 + $tR[$i111]*$w111))
                $og = [Math]::Max(0.0, [Math]::Min(1.0, $tG[$i000]*$w000 + $tG[$i100]*$w100 + $tG[$i010]*$w010 + $tG[$i110]*$w110 + $tG[$i001]*$w001 + $tG[$i101]*$w101 + $tG[$i011]*$w011 + $tG[$i111]*$w111))
                $ob = [Math]::Max(0.0, [Math]::Min(1.0, $tB[$i000]*$w000 + $tB[$i100]*$w100 + $tB[$i010]*$w010 + $tB[$i110]*$w110 + $tB[$i001]*$w001 + $tB[$i101]*$w101 + $tB[$i011]*$w011 + $tB[$i111]*$w111))
                $null = $sb.AppendFormat($inv, "{0:F6} {1:F6} {2:F6}`n", $or, $og, $ob)
            }
        }
    }
    return [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
}

function Write-TargetFile([string]$RelPath, [byte[]]$Data) {
    $full = Join-Path $Dest ($RelPath -replace '/', '\')
    $dir = Split-Path -Parent $full
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    if ((Test-Path $full) -and -not $Overwrite) { return "skipped" }
    [System.IO.File]::WriteAllBytes($full, $Data)
    return "written"
}

function Count-ExistingLuts([string]$Dir) {
    if (-not (Test-Path $Dir)) { return 0 }
    return (Get-ChildItem -Path $Dir -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Extension -match '^\.(png|tif|tiff|cube)$' -and -not $_.Name.StartsWith('.') }).Count
}

$existingCount = Count-ExistingLuts $Dest
$resolvedMode = $Mode
if ($existingCount -eq 0) {
    $resolvedMode = "clean"
} elseif ($Mode -eq "auto") {
    $resolvedMode = "merge"
}

if ($resolvedMode -eq "clean" -and (Test-Path $Dest) -and $existingCount -gt 0) {
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss"
    $parent = Split-Path -Parent $Dest
    $backup = Join-Path $parent "HaldCLUT_备份_$stamp"
    Write-Output "正在备份旧 LUT 目录 -> $backup"
    Move-Item -Path $Dest -Destination $backup
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    $oldMyLut = Join-Path $backup "我的LUT"
    if (Test-Path $oldMyLut) {
        Copy-Item -Recurse -Force $oldMyLut (Join-Path $Dest "我的LUT")
        Write-Output "已迁回用户自定义目录: 我的LUT"
    }
} else {
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
}

$written = 0
$skipped = 0
$failed = New-Object System.Collections.Generic.List[string]
$skippedBlocked = New-Object System.Collections.Generic.List[string]

function Record-Status([string]$RelPath, [string]$Status) {
    if ($Status -eq "written") { $script:written++; Write-Output "  [写入] $RelPath" }
    else { $script:skipped++; Write-Output "  [跳过] $RelPath" }
}

Write-Output "Phos 4.9.2 精选胶片 LUT 安装器 -> $Dest (模式: $resolvedMode)"
Write-Output ""

# 1. RawTherapee (18 LUTs via HTTP Range)
Write-Output "[1/6] RawTherapee Film Simulation Collection (18 款)..."
$rtPending = @($RawTherapeeItems | Where-Object { $Overwrite -or -not (Test-Path (Join-Path $Dest ($_[0] -replace '/', '\'))) })
if ($rtPending.Count -eq 0) {
    foreach ($pair in $RawTherapeeItems) { Record-Status $pair[0] "skipped" }
} else {
    try {
        $rt = Open-RemoteZip $UrlRawTherapeeZip
        Write-Output ("  连接模式: " + $(if ($rt.UsedRange) { "HTTP Range 按需分片" } else { "完整下载" }))
        try {
            foreach ($pair in $RawTherapeeItems) {
                $rel = $pair[0]; $zpath = $pair[1]
                $full = Join-Path $Dest ($rel -replace '/', '\')
                if ((Test-Path $full) -and -not $Overwrite) { Record-Status $rel "skipped"; continue }
                $bytes = Read-ZipEntryBytes $rt.Zip $zpath
                Test-PngBytes $bytes $rel
                Record-Status $rel (Write-TargetFile $rel $bytes)
            }
            try {
                $readmeBytes = Read-ZipEntryBytes $rt.Zip "HaldCLUT/README.txt"
                [System.IO.File]::WriteAllBytes((Join-Path $Dest "RawTherapee-README.txt"), $readmeBytes)
            } catch {}
        }
        finally { $rt.Zip.Dispose(); $rt.Stream.Dispose() }
    }
    catch {
        Write-Warning "RawTherapee 下载失败: $_"
        $failed.Add("RawTherapee: $_")
    }
}

# 2. Stuart Sowerby Fujifilm X-Trans III (5 LUTs)
Write-Output "[2/6] Stuart Sowerby Fujifilm X-Trans III (5 款)..."
$swPending = @($SowerbyItems | Where-Object { $Overwrite -or -not (Test-Path (Join-Path $Dest ($_[0] -replace '/', '\'))) })
if ($swPending.Count -eq 0) {
    foreach ($pair in $SowerbyItems) { Record-Status $pair[0] "skipped" }
} else {
    try {
        $sw = Open-RemoteZip $UrlSowerbyZip
        try {
            foreach ($pair in $SowerbyItems) {
                $rel = $pair[0]; $zpath = $pair[1]
                $full = Join-Path $Dest ($rel -replace '/', '\')
                if ((Test-Path $full) -and -not $Overwrite) { Record-Status $rel "skipped"; continue }
                $bytes = Read-ZipEntryBytes $sw.Zip $zpath
                Test-PngBytes $bytes $rel
                Record-Status $rel (Write-TargetFile $rel $bytes)
            }
        }
        finally { $sw.Zip.Dispose(); $sw.Stream.Dispose() }
    }
    catch {
        Write-Warning "Sowerby 富士预设下载失败: $_"
        $failed.Add("Sowerby: $_")
    }
}

# 3. abpy Fujifilm X-Trans IV sRGB (3 LUTs, jsDelivr CDN + GitHub 回退)
Write-Output "[3/6] abpy Fujifilm X-Trans IV sRGB (3 款)..."
foreach ($pair in $AbpyItems) {
    $rel = $pair[0]
    try {
        $full = Join-Path $Dest ($rel -replace '/', '\')
        if ((Test-Path $full) -and -not $Overwrite) { Record-Status $rel "skipped"; continue }
        $urls = Get-GitHubRawCandidates $AbpyRepo $pair[1]
        $bytes = Download-BytesCandidates -Urls $urls -Name $rel -Validator ${function:Test-CubeBytes}
        Record-Status $rel (Write-TargetFile $rel $bytes)
    }
    catch {
        Write-Warning "下载失败 ($rel): $_"
        $failed.Add("${rel}: $_")
    }
}

# 4. imnz730 Kodak 2383 D65 & Fuji 3513DI D65 (sRGB -> Linear -> Cineon Log local 33^3 bake)
Write-Output "[4/6] imnz730 Kodak 2383 D65 / Fuji 3513DI D65 (本机 sRGB 33³ 重采样)..."
$k2383Rel = "03_电影感与印片/Kodak 2383 D65 (sRGB适配).cube"
$f3513Rel = "03_电影感与印片/Fujifilm 3513DI D65 (sRGB适配).cube"
$needK = $Overwrite -or (-not (Test-Path (Join-Path $Dest ($k2383Rel -replace '/', '\'))))
$needF = $Overwrite -or (-not (Test-Path (Join-Path $Dest ($f3513Rel -replace '/', '\'))))
if ($needK -or $needF) {
    try {
        $s2lBytes = Download-BytesCandidates -Urls (Get-GitHubRawCandidates $ImnzRepo "VFX%20IO/sRGB%20to%20Linear.cube") -Name "sRGB to Linear" -Validator ${function:Test-Cube1DBytes}
        $l2cBytes = Download-BytesCandidates -Urls (Get-GitHubRawCandidates $ImnzRepo "VFX%20IO/Linear%20to%20Cineon%20Log.cube") -Name "Linear to Cineon Log" -Validator ${function:Test-Cube1DBytes}
        $s2l = Parse-Cube1D ([System.Text.Encoding]::UTF8.GetString($s2lBytes)) "sRGB to Linear"
        $l2c = Parse-Cube1D ([System.Text.Encoding]::UTF8.GetString($l2cBytes)) "Linear to Cineon Log"

        if ($needK) {
            try {
                $kBytes = Download-BytesCandidates -Urls (Get-GitHubRawCandidates $ImnzRepo "Film%20Looks/Rec709%20Kodak%202383%20D65.cube") -Name $k2383Rel -Validator ${function:Test-CubeBytes}
                $kBaked = Bake-SrgbCineonFilm $s2l $l2c ([System.Text.Encoding]::UTF8.GetString($kBytes)) "Kodak 2383 D65 (sRGB)" 33
                Record-Status $k2383Rel (Write-TargetFile $k2383Rel $kBaked)
            }
            catch {
                Write-Warning "Kodak 2383 烘焙失败: $_"
                $failed.Add("${k2383Rel}: $_")
            }
        } else { Record-Status $k2383Rel "skipped" }

        if ($needF) {
            try {
                $fBytes = Download-BytesCandidates -Urls (Get-GitHubRawCandidates $ImnzRepo "Film%20Looks/Rec709%20Fujifilm%203513DI%20D65.cube") -Name $f3513Rel -Validator ${function:Test-CubeBytes}
                $fBaked = Bake-SrgbCineonFilm $s2l $l2c ([System.Text.Encoding]::UTF8.GetString($fBytes)) "Fujifilm 3513DI D65 (sRGB)" 33
                Record-Status $f3513Rel (Write-TargetFile $f3513Rel $fBaked)
            }
            catch {
                Write-Warning "Fujifilm 3513DI 烘焙失败: $_"
                $failed.Add("${f3513Rel}: $_")
            }
        } else { Record-Status $f3513Rel "skipped" }
    }
    catch {
        Write-Warning "imnz730 1D 曲线下载失败: $_"
        $failed.Add("imnz730: $_")
    }
} else {
    Record-Status $k2383Rel "skipped"
    Record-Status $f3513Rel "skipped"
}

# 5. PictureFX (2 LUTs)
Write-Output "[5/6] PictureFX GoldFX Spring Breeze & CineStill 800T v2 (2 款)..."
try {
    $rel = "01_日常与经典胶片/PictureFX GoldFX Spring Breeze.png"
    if ((Test-Path (Join-Path $Dest ($rel -replace '/', '\'))) -and -not $Overwrite) {
        Record-Status $rel "skipped"
    } else {
        $bytes = Download-Bytes -Url $UrlPictureFxSpring -Retries 3 -TimeoutSeconds 30
        Test-PngBytes $bytes $rel
        Record-Status $rel (Write-TargetFile $rel $bytes)
    }
} catch { Write-Warning "PictureFX Spring Breeze 下载失败: $_"; $failed.Add("PictureFX Spring: $_") }

$rel800t = "03_电影感与印片/PictureFX CineStill 800T v2.cube"
if ((Test-Path (Join-Path $Dest ($rel800t -replace '/', '\'))) -and -not $Overwrite) {
    Record-Status $rel800t "skipped"
} elseif ($SkipGoogleDrive) {
    Write-Output "  [跳过] $rel800t（已指定 -SkipGoogleDrive）"
    $skippedBlocked.Add($rel800t)
} else {
    try {
        $bytes = Download-Bytes -Url $UrlPictureFx800T -Retries 1 -TimeoutSeconds 12
        Test-CubeBytes $bytes $rel800t
        Record-Status $rel800t (Write-TargetFile $rel800t $bytes)
    } catch {
        Write-Warning "已跳过 $rel800t（上游托管在 Google Drive，国内直连通常不可达；不影响其余 LUT 安装）: $_"
        $skippedBlocked.Add($rel800t)
        if ($Strict) { $failed.Add("PictureFX 800T: $_") }
    }
}

# 6. IWLTBAP (4 LUTs, optional)
if (-not $SkipIwltbap) {
    Write-Output "[6/6] IWLTBAP Free Color Grading Pack (4 款)..."
    $iwPending = @($IwltbapItems | Where-Object { $Overwrite -or -not (Test-Path (Join-Path $Dest ($_[0] -replace '/', '\'))) })
    if ($iwPending.Count -eq 0) {
        foreach ($pair in $IwltbapItems) { Record-Status $pair[0] "skipped" }
    } else {
        try {
            $iw = Open-RemoteZip $UrlIwltbapZip
            Write-Output ("  连接模式: " + $(if ($iw.UsedRange) { "HTTP Range 按需分片" } else { "完整下载" }))
            try {
                foreach ($pair in $IwltbapItems) {
                    $rel = $pair[0]; $zpath = $pair[1]
                    $full = Join-Path $Dest ($rel -replace '/', '\')
                    if ((Test-Path $full) -and -not $Overwrite) { Record-Status $rel "skipped"; continue }
                    $bytes = Read-ZipEntryBytes $iw.Zip $zpath
                    Test-CubeBytes $bytes $rel
                    Record-Status $rel (Write-TargetFile $rel $bytes)
                }
            }
            finally { $iw.Zip.Dispose(); $iw.Stream.Dispose() }
        }
        catch {
            Write-Warning "IWLTBAP 下载失败: $_"
            $failed.Add("IWLTBAP: $_")
        }
    }
} else {
    Write-Output "[6/6] 已跳过 IWLTBAP (-SkipIwltbap)"
}

$licenseNote = @"
Phos 精选胶片 LUT 第三方许可与来源说明
======================================

所有胶片预设均由本脚本在用户本机从原作者公开渠道实时下载，未随 Phos 程序再分发。

1. RawTherapee Film Simulation Collection (CC BY-SA 4.0)
   https://rawtherapee.com/shared/HaldCLUT.zip
2. Stuart Sowerby Fujifilm X-Trans III Film Simulations (Community Free)
   https://blog.sowerby.me/fuji-film-simulation-profiles/
3. abpy FujifilmCameraProfiles (CC BY-NC-SA 4.0 — 非商业使用)
   https://github.com/abpy/FujifilmCameraProfiles
4. imnz730 Kodak 2383 D65 / Fuji 3513DI D65 (本机 sRGB -> Linear -> Cineon Log 33³ 重采样)
   https://github.com/imnz730/LUTs
5. PictureFX GoldFX Spring Breeze & CineStill 800T v2 (Author Free Release)
   https://gmic.eu/color_presets/picturefx_sample_1.html
$(if (-not $SkipIwltbap) { "6. IWLTBAP LUTs Color Grading Pack Free (Freeware — 禁止转售/再分发)`n   https://luts.iwltbap.com/" } else { "" })
"@
[System.IO.File]::WriteAllText((Join-Path $Dest "THIRD_PARTY_LICENSES.txt"), $licenseNote, [System.Text.UTF8Encoding]::new($false))
$http.Dispose()

Write-Output ""
Write-Output "完成！写入: $written, 跳过已有: $skipped, 外链受限跳过: $($skippedBlocked.Count), 失败: $($failed.Count)"
if ($skippedBlocked.Count -gt 0) {
    Write-Output ("已跳过 Google Drive 受限条目（不影响其余 LUT 使用）：`n  - " + ($skippedBlocked -join "`n  - "))
}
Write-Output "目标目录: $Dest"
Write-Output "请在 Phos 右侧「颜色 -> 胶片 CLUT」中点击「刷新」即可使用。"
if ($failed.Count -gt 0) {
    Write-Warning ("以下条目未能下载（已写入的文件已保留，可重新运行脚本补齐）：`n  - " + ($failed -join "`n  - "))
    exit 1
}
