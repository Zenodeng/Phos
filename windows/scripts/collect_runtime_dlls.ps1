param(
    [Parameter(Mandatory = $true)][string]$BinaryPath,
    [Parameter(Mandatory = $true)][string]$OutputDir,
    [string]$UcrtBin = "$env:USERPROFILE\msys64\ucrt64\bin"
)
$ErrorActionPreference = 'Stop'

$objdump = Join-Path $UcrtBin "objdump.exe"
if (-not (Test-Path $objdump)) { throw "objdump not found at $objdump" }
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$visited = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
$queue = New-Object 'System.Collections.Generic.Queue[string]'
$enginePath = (Resolve-Path $BinaryPath).Path
$engineDir = Split-Path -Parent $enginePath
$queue.Enqueue($enginePath)

while ($queue.Count -gt 0) {
    $curr = $queue.Dequeue()
    if (-not (Test-Path $curr)) { continue }
    $lines = & $objdump -p $curr | Select-String -Pattern "DLL Name:\s*(.+)$"
    foreach ($m in $lines) {
        $dll = $m.Matches[0].Groups[1].Value.Trim()
        if ($visited.Contains($dll)) { continue }
        $visited.Add($dll) | Out-Null

        # Resolve app-local build outputs first, then the UCRT64 dependencies.
        $src = Join-Path $engineDir $dll
        if (-not (Test-Path $src)) { $src = Join-Path $UcrtBin $dll }
        if (Test-Path $src) {
            $dst = Join-Path $OutputDir $dll
            if (-not (Test-Path $dst) -or ((Get-Item $src).Length -ne (Get-Item $dst).Length)) {
                Copy-Item -Force $src $dst
            }
            $queue.Enqueue($src)
        }
    }
}
Write-Output "Runtime UCRT64 DLL sync complete -> $OutputDir ($($visited.Count) inspected)"
