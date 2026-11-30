# Phos-Windows build environment helper (dot-source before running scripts)
$ErrorActionPreference = 'Stop'

$PhosRoot = Split-Path -Parent $PSScriptRoot
$DotnetDir = Join-Path $env:LOCALAPPDATA "Microsoft\dotnet"
$WinGetPkgs = Join-Path $env:LOCALAPPDATA "Microsoft\WinGet\Packages"
$MinGitCmd = Join-Path $WinGetPkgs "Git.MinGit_Microsoft.Winget.Source_8wekyb3d8bbwe\cmd"
$CMakeBin = Join-Path $WinGetPkgs "Kitware.CMake_Microsoft.Winget.Source_8wekyb3d8bbwe\cmake-4.4.4-windows-x86_64\bin"
$NinjaDir = Join-Path $WinGetPkgs "Ninja-build.Ninja_Microsoft.Winget.Source_8wekyb3d8bbwe"
$MsysRoot = Join-Path $env:USERPROFILE "msys64"
$UcrtBin = Join-Path $MsysRoot "ucrt64\bin"
$MsysUsrBin = Join-Path $MsysRoot "usr\bin"

foreach ($p in @($DotnetDir, $MinGitCmd, $CMakeBin, $NinjaDir, $UcrtBin)) {
    if ((Test-Path $p) -and ($env:PATH -notlike "*$p*")) {
        $env:PATH = "$p;$env:PATH"
    }
}

$env:DOTNET_ROOT = $DotnetDir
$env:MSYS2_PATH_TYPE = "inherit"

# Enable local proxy if listening on 127.0.0.1:7897 and not already set
if (-not $env:HTTP_PROXY) {
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $ar = $tcp.BeginConnect("127.0.0.1", 7897, $null, $null)
        if ($ar.AsyncWaitHandle.WaitOne(200) -and $tcp.Connected) {
            $env:HTTP_PROXY = "http://127.0.0.1:7897"
            $env:HTTPS_PROXY = "http://127.0.0.1:7897"
        }
        $tcp.Close()
    } catch {}
}
