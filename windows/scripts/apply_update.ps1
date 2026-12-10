param(
    [Parameter(Mandatory = $true)][string]$InstallRoot,
    [Parameter(Mandatory = $true)][string]$ArchivePath,
    [Parameter(Mandatory = $true)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ExpectedSha,
    [Parameter(Mandatory = $true)][ValidatePattern('^\d+\.\d+\.\d+$')][string]$Version,
    [int]$ParentPid = 0,
    [switch]$NoRestart
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root = (Resolve-Path -LiteralPath $InstallRoot).ProviderPath
$archive = (Resolve-Path -LiteralPath $ArchivePath).ProviderPath
$launcher = Join-Path $root 'Phos.exe'
if (-not (Test-Path -LiteralPath $launcher -PathType Leaf) -or
    -not (Test-Path -LiteralPath (Join-Path $root 'bin\Phos.exe') -PathType Leaf)) {
    throw 'The portable Phos installation was not found.'
}
if ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint) {
    throw 'The updater requires a regular installation directory.'
}
$progressFile = Join-Path $root '.phos-update-status.txt'
$unique = [Guid]::NewGuid().ToString('N')
$staging = Join-Path $root ".phos-stage-$unique"
$backup = Join-Path $root ".phos-backup-$unique"
$allowed = @('Phos.exe', 'bin', 'README-Windows.txt', 'THIRD_PARTY_NOTICES.txt', 'notices',
    'fetch_models.ps1', 'fetch_luts.ps1', 'update_ai_adapter.ps1', 'adapter-manifest.json',
    'convert_mlx_adapter_to_gguf.py', 'apply_update.ps1')
$movedExisting = [System.Collections.Generic.List[string]]::new()
$movedNew = [System.Collections.Generic.List[string]]::new()
$started = $false
$lockPath = Join-Path $root '.phos-update.lock'
$lock = [IO.File]::Open($lockPath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
try {
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $ExpectedSha) {
        throw 'The downloaded archive failed its SHA-256 check.'
    }
    $zip = [IO.Compression.ZipFile]::OpenRead($archive)
    try {
        $seen = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $required = @('Phos.exe', 'bin/Phos.exe', 'bin/PhosEngine.dll', 'bin/flutter_windows.dll', 'bin/data/app.so')
        $expandedBytes = 0L
        foreach ($entry in $zip.Entries) {
            $normalized = $entry.FullName.Replace('\', '/').TrimEnd('/')
            $parts = $normalized.Split('/')
            if ($parts[0] -notin $allowed -or $parts.Where({
                    $_ -in @('', '.', '..') -or $_ -match '[:*?"<>|\x00-\x1f]|[. ]$' -or
                    $_ -match '^(?i:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)'
                }).Count -gt 0 -or -not $seen.Add($normalized) -or
                (($entry.ExternalAttributes -shr 16) -band 0xF000) -eq 0xA000) {
                throw 'The update archive contains an unexpected path.'
            }
            $expandedBytes += $entry.Length
            if ($expandedBytes -gt 2GB) { throw 'The unpacked update is too large.' }
        }
        foreach ($path in $required) {
            if (-not $seen.Contains($path)) { throw "Update archive is missing $path." }
        }
    } finally { $zip.Dispose() }

    [IO.Compression.ZipFile]::ExtractToDirectory($archive, $staging)
    $incoming = Get-Item -LiteralPath (Join-Path $staging 'bin\Phos.exe')
    $fileVersion = $incoming.VersionInfo
    if ("$($fileVersion.FileMajorPart).$($fileVersion.FileMinorPart).$($fileVersion.FileBuildPart)" -ne $Version) {
        throw 'The executable version does not match the release tag.'
    }
    $smoke = Start-Process -FilePath (Join-Path $staging 'Phos.exe') -ArgumentList '--smoke-ui' `
        -WorkingDirectory $staging -PassThru
    if (-not $smoke.WaitForExit(30000)) {
        throw 'The update did not complete its startup check.'
    }
    if ($smoke.ExitCode -ne 0) { throw 'The update failed its startup check.' }
    if ($ParentPid -gt 0) {
        $parent = Get-Process -Id $ParentPid -ErrorAction SilentlyContinue
        if ($parent -and -not $parent.WaitForExit(30000)) { throw 'Phos did not close before the update.' }
    }
    New-Item -ItemType Directory -Path $backup | Out-Null
    foreach ($entry in Get-ChildItem -LiteralPath $staging) {
        $name = $entry.Name
        $existing = Join-Path $root $name
        if (Test-Path -LiteralPath $existing) {
            Move-Item -LiteralPath $existing -Destination (Join-Path $backup $name)
            $movedExisting.Add($name)
        }
        Move-Item -LiteralPath $entry.FullName -Destination $existing
        $movedNew.Add($name)
    }
    "Updated to $Version. Backup: $backup" | Set-Content -LiteralPath $progressFile -Encoding UTF8
    if (-not $NoRestart) {
        Start-Process -FilePath $launcher -WorkingDirectory $root
        $started = $true
    }
} catch {
    $failure = $_
    try {
        foreach ($name in $movedNew) {
            Move-Item -LiteralPath (Join-Path $root $name) -Destination (Join-Path $staging $name)
        }
        foreach ($name in $movedExisting) {
            Move-Item -LiteralPath (Join-Path $backup $name) -Destination (Join-Path $root $name)
        }
    } catch {
        $failure = "Update failed and automatic rollback was incomplete. Backup: $backup. $_"
    }
    "Update failed for $Version. $failure" | Set-Content -LiteralPath $progressFile -Encoding UTF8
    $oldProcessStillOpen = $ParentPid -gt 0 -and (Get-Process -Id $ParentPid -ErrorAction SilentlyContinue)
    if (-not $NoRestart -and -not $started -and -not $oldProcessStillOpen -and
        (Test-Path -LiteralPath $launcher -PathType Leaf)) {
        Start-Process -FilePath $launcher -WorkingDirectory $root
    }
    throw $failure
} finally {
    $lock.Dispose()
    if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue }
}
