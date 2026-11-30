param(
    [string]$Configuration = "Release",
    [string]$Version = "4.9.1"
)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot "env.ps1")

$engineDll = Join-Path $repoRoot "engine\build\PhosEngine.dll"
if (-not (Test-Path $engineDll)) {
    throw "PhosEngine.dll not found at $engineDll. Build engine/build first."
}
$launcherExe = Join-Path $repoRoot "engine\build\PhosLauncher.exe"
if (-not (Test-Path $launcherExe)) {
    throw "PhosLauncher.exe not found at $launcherExe. Build engine/build first."
}

$objdump = Join-Path $env:USERPROFILE "msys64\ucrt64\bin\objdump.exe"
if (-not (Test-Path $objdump)) {
    $cmd = Get-Command objdump.exe -ErrorAction SilentlyContinue
    if ($cmd) { $objdump = $cmd.Source } else { throw "objdump.exe not found." }
}

# MIT-clean gate on PhosEngine.dll & zero-runtime-DLL gate on PhosLauncher.exe
$engineImports = & $objdump -p $engineDll | Select-String -Pattern "DLL Name:"
$forbidden = $engineImports | Where-Object { $_.Line -match "x265|x264" }
if ($forbidden) {
    throw "MIT compliance violation: forbidden GPL codec dependency in PhosEngine.dll: $forbidden"
}

$launcherImports = & $objdump -p $launcherExe | Select-String -Pattern "DLL Name:"
$badLauncherDeps = $launcherImports | Where-Object { $_.Line -match "libstdc\+\+|libgcc|libwinpthread|libgomp|x265|x264" }
if ($badLauncherDeps) {
    throw "Root launcher PhosLauncher.exe must not depend on non-Windows runtime DLLs: $badLauncherDeps"
}

$distDir = Join-Path $repoRoot "dist"
$stageDir = Join-Path $distDir "Phos-$Version-Windows-x64"
$binDir = Join-Path $stageDir "bin"
$zipPath = Join-Path $distDir "Phos-$Version-Windows-x64.zip"
$shaPath = Join-Path $distDir "SHA256-Windows.txt"

if (Test-Path $stageDir) { Remove-Item -Recurse -Force $stageDir }
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
New-Item -ItemType Directory -Force -Path $binDir | Out-Null

$csproj = Join-Path $repoRoot "app\Phos.App\Phos.App.csproj"
Write-Output "Publishing Phos.App -> $binDir"
& dotnet publish $csproj -c $Configuration -r win-x64 --self-contained true -p:Platform=x64 -o $binDir
if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE" }

# Sync all MSYS2 UCRT64 runtime & transitive DLLs next to bin\Phos.exe
& (Join-Path $PSScriptRoot "collect_runtime_dlls.ps1") -BinaryPath $engineDll -OutputDir $binDir
if ($LASTEXITCODE -ne 0) { throw "collect_runtime_dlls.ps1 failed" }

# Trim debug symbols, crash dumper, and unused WinAppSDK satellite locale folders inside bin\
Get-ChildItem -Path $binDir -Filter "*.pdb" -File | Remove-Item -Force
$createdump = Join-Path $binDir "createdump.exe"
if (Test-Path $createdump) { Remove-Item -Force $createdump }

$keepLocales = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
@("en-us", "en-GB", "zh-CN", "zh-TW") | ForEach-Object { $keepLocales.Add($_) | Out-Null }
Get-ChildItem -Path $binDir -Directory | Where-Object {
    $_.Name -match "^[a-z]{2,3}(-[A-Za-z0-9]+)+$" -and -not $keepLocales.Contains($_.Name)
} | Remove-Item -Recurse -Force

# Place clean release root: Phos.exe + bin\ + docs + companion helper scripts
Copy-Item -Force $launcherExe (Join-Path $stageDir "Phos.exe")
Copy-Item -Force (Join-Path $repoRoot "THIRD_PARTY_NOTICES.txt") (Join-Path $stageDir "THIRD_PARTY_NOTICES.txt")
Copy-Item -Force (Join-Path $repoRoot "README-Windows.txt") (Join-Path $stageDir "README-Windows.txt")
Copy-Item -Force (Join-Path $PSScriptRoot "fetch_models.ps1") (Join-Path $stageDir "fetch_models.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "fetch_luts.ps1") (Join-Path $stageDir "fetch_luts.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "update_ai_adapter.ps1") (Join-Path $stageDir "update_ai_adapter.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "convert_mlx_adapter_to_gguf.py") (Join-Path $stageDir "convert_mlx_adapter_to_gguf.py")

# Strict recursive MIT gate: ensure ZERO x265/x264 files or DLL imports anywhere in stageDir
$badFiles = Get-ChildItem -Recurse -Path $stageDir -File | Where-Object { $_.Name -match "x265|x264" }
if ($badFiles) {
    throw "MIT compliance violation: forbidden file(s) staged: $($badFiles.FullName -join ', ')"
}
$nativeBins = Get-ChildItem -Path $binDir -Filter "*.dll" -File
foreach ($bin in $nativeBins) {
    if ($bin.Name -match "^(PhosEngine|lib|zlib|av|sw)") {
        $imp = & $objdump -p $bin.FullName 2>$null | Select-String -Pattern "DLL Name:" | Where-Object { $_.Line -match "x265|x264" }
        if ($imp) {
            throw "MIT compliance violation: $($bin.Name) imports forbidden GPL DLL: $imp"
        }
    }
}

$rootItems = Get-ChildItem -Path $stageDir
Write-Output "Stage root entries ($($rootItems.Count)): $($rootItems.Name -join ', ')"

Write-Output "Compressing portable release -> $zipPath"
Compress-Archive -Path (Join-Path $stageDir "*") -DestinationPath $zipPath -Force
$hash = (Get-FileHash -Algorithm SHA256 -Path $zipPath).Hash
[System.IO.File]::WriteAllText($shaPath, "$hash  Phos-$Version-Windows-x64.zip`n", [System.Text.UTF8Encoding]::new($false))

Write-Output "Package ready: $zipPath"
Write-Output "SHA-256: $hash -> $shaPath"
