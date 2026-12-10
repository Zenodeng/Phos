param(
    [string]$Configuration = "Release",
    [string]$Version,
    [string]$UcrtBin = $env:PHOS_UCRT_BIN
)
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$flutterBin = Join-Path $env:USERPROFILE "flutter\bin"
if (-not $UcrtBin) { $UcrtBin = Join-Path $env:USERPROFILE "msys64\ucrt64\bin" }
if (-not (Test-Path (Join-Path $UcrtBin "objdump.exe"))) {
    $objdumpCommand = Get-Command objdump.exe -ErrorAction Stop
    $UcrtBin = Split-Path -Parent $objdumpCommand.Source
}
foreach ($p in @($flutterBin, $UcrtBin)) {
    if ((Test-Path $p) -and ($env:PATH -notlike "*$p*")) { $env:PATH = "$p;$env:PATH" }
}

$engineDll = Join-Path $repoRoot "engine\build\PhosEngine.dll"
$shaderDir = Join-Path $repoRoot "engine\build\shaders"
$launcherExe = Join-Path $repoRoot "engine\build\PhosLauncher.exe"
$assetsDir = Join-Path $repoRoot "assets"

if (-not (Test-Path $engineDll)) { throw "PhosEngine.dll not found at $engineDll." }
if (-not (Test-Path $launcherExe)) { throw "PhosLauncher.exe not found at $launcherExe." }

$objdump = Join-Path $UcrtBin "objdump.exe"
if (-not (Test-Path $objdump)) {
    $cmd = Get-Command objdump.exe -ErrorAction SilentlyContinue
    if ($cmd) { $objdump = $cmd.Source } else { throw "objdump.exe not found." }
}

# MIT-clean gate on PhosEngine.dll & zero-runtime-DLL gate on PhosLauncher.exe
$forbidden = & $objdump -p $engineDll | Select-String -Pattern "DLL Name:" | Where-Object { $_.Line -match "x265|x264" }
if ($forbidden) { throw "MIT compliance violation in PhosEngine.dll: $forbidden" }

$badLauncherDeps = & $objdump -p $launcherExe | Select-String -Pattern "DLL Name:" | Where-Object { $_.Line -match "libstdc\+\+|libgcc|libwinpthread|libgomp|x265|x264" }
if ($badLauncherDeps) { throw "Root launcher PhosLauncher.exe has unexpected deps: $badLauncherDeps" }

$appDir = Join-Path $repoRoot "app"
$pubspec = Get-Content -Raw (Join-Path $appDir "pubspec.yaml")
$appVersion = [regex]::Match($pubspec, '(?m)^version:\s*(\d+\.\d+\.\d+)').Groups[1].Value
if (-not $appVersion) { throw "Flutter app version is missing from pubspec.yaml." }
if ($Version -and $Version -ne $appVersion) { throw "Package version $Version does not match Flutter app version $appVersion." }
$Version = $appVersion
Write-Output "Building Flutter Windows ($Configuration)..."
Push-Location $appDir
try {
    & flutter build windows --release "--dart-define=PHOS_WINDOWS_VERSION=$Version"
    if ($LASTEXITCODE -ne 0) { throw "flutter build windows failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$flutterOut = Join-Path $appDir "build\windows\x64\runner\Release"
if (-not (Test-Path (Join-Path $flutterOut "Phos.exe"))) {
    throw "Expected Flutter output Phos.exe not found in $flutterOut"
}

$distDir = Join-Path $repoRoot "dist"
$stageDir = Join-Path $distDir "Phos-$Version-Windows-x64"
$binDir = Join-Path $stageDir "bin"
$zipPath = Join-Path $distDir "Phos-$Version-Windows-x64.zip"
$shaPath = Join-Path $distDir "SHA256-Windows.txt"

if (Test-Path $stageDir) { Remove-Item -Recurse -Force $stageDir }
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
New-Item -ItemType Directory -Force -Path $binDir | Out-Null

# Copy Flutter Release bundle into bin\
Copy-Item -Recurse -Force (Join-Path $flutterOut "*") $binDir
# Copy PhosEngine.dll, compiled HLSL .cso shaders, and assets into bin\
Copy-Item -Force $engineDll (Join-Path $binDir "PhosEngine.dll")
foreach ($runtimeDll in @("onnxruntime.dll", "onnxruntime_providers_shared.dll", "DirectML.dll")) {
    Copy-Item -Force (Join-Path $repoRoot "engine\build\$runtimeDll") $binDir
}
Copy-Item -Recurse -Force (Join-Path $repoRoot "engine\build\notices") $stageDir
Copy-Item -Recurse -Force $shaderDir (Join-Path $binDir "shaders")
Copy-Item -Recurse -Force $assetsDir (Join-Path $binDir "assets")

# Sync all MSYS2 UCRT64 runtime & transitive DLLs next to bin\Phos.exe
& (Join-Path $PSScriptRoot "collect_runtime_dlls.ps1") -BinaryPath $engineDll -OutputDir $binDir -UcrtBin $UcrtBin
if ($LASTEXITCODE -ne 0) { throw "collect_runtime_dlls.ps1 failed" }

# Trim PDBs
Get-ChildItem -Path $binDir -Filter "*.pdb" -File | Remove-Item -Force

# Place clean release root: Phos.exe + bin\ + docs + companion helper scripts
Copy-Item -Force $launcherExe (Join-Path $stageDir "Phos.exe")
Copy-Item -Force (Join-Path $repoRoot "THIRD_PARTY_NOTICES.txt") (Join-Path $stageDir "THIRD_PARTY_NOTICES.txt")
Copy-Item -Force (Join-Path $repoRoot "README-Windows.txt") (Join-Path $stageDir "README-Windows.txt")
Copy-Item -Force (Join-Path $PSScriptRoot "apply_update.ps1") (Join-Path $stageDir "apply_update.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "fetch_models.ps1") (Join-Path $stageDir "fetch_models.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "fetch_luts.ps1") (Join-Path $stageDir "fetch_luts.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "update_ai_adapter.ps1") (Join-Path $stageDir "update_ai_adapter.ps1")
Copy-Item -Force (Join-Path $PSScriptRoot "adapter-manifest.json") (Join-Path $stageDir "adapter-manifest.json")
Copy-Item -Force (Join-Path $PSScriptRoot "convert_mlx_adapter_to_gguf.py") (Join-Path $stageDir "convert_mlx_adapter_to_gguf.py")

# Strict recursive MIT gate: ensure ZERO x265/x264 files or DLL imports
$badFiles = Get-ChildItem -Recurse -Path $stageDir -File | Where-Object { $_.Name -match "x265|x264" }
if ($badFiles) { throw "MIT compliance violation: $($badFiles.FullName -join ', ')" }
foreach ($bin in (Get-ChildItem -Path $binDir -Filter "*.dll" -File)) {
    if ($bin.Name -match "^(PhosEngine|lib|zlib|av|sw)") {
        $imp = & $objdump -p $bin.FullName 2>$null | Select-String -Pattern "DLL Name:" | Where-Object { $_.Line -match "x265|x264" }
        if ($imp) { throw "MIT compliance violation: $($bin.Name) imports $imp" }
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
