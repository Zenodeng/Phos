param(
    [string]$AdapterGguf,
    [string]$AdapterUrl,
    [string]$ExpectedSha256,
    [string]$AdapterName = "Phos v2 QAT2 (36-Layer Aesthetic LoRA)",
    [string]$AdapterVersion = "4.9.2",
    [string]$TargetDir = (Join-Path $env:LOCALAPPDATA "Phos\AI\Adapter"),
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'

function Verify-TargetDir([string]$Dir) {
    if (-not (Test-Path $Dir)) {
        Write-Warning "适配器目录不存在: $Dir"
        return $false
    }
    $manifestPath = Join-Path $Dir "manifest.json"
    $gguf = Get-ChildItem -Path $Dir -Filter "*.gguf" -File |
        Where-Object { $_.Name -notmatch '^(qwen|mmproj)' } |
        Select-Object -First 1
    if (-not $gguf) {
        Write-Warning "目录中未找到 GGUF 适配器文件: $Dir"
        return $false
    }
    $actual = (Get-FileHash -Algorithm SHA256 -Path $gguf.FullName).Hash
    Write-Output "GGUF:    $($gguf.FullName)"
    Write-Output "Size:    $([Math]::Round($gguf.Length / 1MB, 2)) MB"
    Write-Output "SHA-256: $actual"
    if (Test-Path $manifestPath) {
        $m = Get-Content -Raw -Encoding UTF8 $manifestPath | ConvertFrom-Json
        if ($m.productionEligible -eq $false) {
            throw "manifest.json 标记 productionEligible=false（研究权重不可用于正式修图）。"
        }
        $expected = if ($m.adapterGgufSHA256) { $m.adapterGgufSHA256 } elseif ($m.ggufSHA256) { $m.ggufSHA256 } else { $null }
        if ($expected -and ($actual -ine $expected.Trim())) {
            throw "SHA-256 校验失败！期望=$expected, 实际=$actual"
        }
        Write-Output "Name:    $($m.name) (v$($m.version))"
        Write-Output "Status:  [VERIFIED]"
    } else {
        Write-Output "Status:  [OK - 无 manifest.json]"
    }
    return $true
}

if ($VerifyOnly) {
    if (-not (Verify-TargetDir $TargetDir)) { exit 1 }
    exit 0
}

if ([string]::IsNullOrWhiteSpace($AdapterGguf) -and [string]::IsNullOrWhiteSpace($AdapterUrl)) {
    Write-Output "Phos 4.9.2 Windows 端侧 AI LoRA 适配器热更新工具（Stage-2 SFT v2 + QAT2）"
    Write-Output "===================================================================="
    Write-Output "用法："
    Write-Output "  1) 从本地 GGUF LoRA 安装/热更新："
    Write-Output "     powershell -ExecutionPolicy Bypass -File .\update_ai_adapter.ps1 -AdapterGguf C:\path\to\phos-v2-qat2.gguf"
    Write-Output "  2) 从 URL 下载并校验 SHA-256 后安装："
    Write-Output "     powershell -ExecutionPolicy Bypass -File .\update_ai_adapter.ps1 -AdapterUrl <URL> -ExpectedSha256 <HEX>"
    Write-Output "  3) 校验当前已安装适配器："
    Write-Output "     powershell -ExecutionPolicy Bypass -File .\update_ai_adapter.ps1 -VerifyOnly"
    Write-Output ""
    Write-Output "如需把上游 v4.9.2 的 36 层审美增强 MLX 适配器包 (Phos-AI-Adapter-Qwen3-VL-4B-v2-QAT2.zip) 转为 Windows GGUF，"
    Write-Output "请先运行配套脚本：python .\convert_mlx_adapter_to_gguf.py <zip路径>"
    Write-Output "清单与官方 SHA-256 见同目录 adapter-manifest.json。"
    exit 0
}

$tmpDownload = $null
try {
    $sourcePath = $AdapterGguf
    if (-not [string]::IsNullOrWhiteSpace($AdapterUrl)) {
        $tmpDownload = Join-Path ([System.IO.Path]::GetTempPath()) ("phos-adapter-" + [Guid]::NewGuid().ToString("N") + ".gguf")
        Write-Output "正在下载适配器 GGUF -> $tmpDownload"
        Invoke-WebRequest -Uri $AdapterUrl -OutFile $tmpDownload -Headers @{ "User-Agent" = "Phos-Model-Installer/4.9.2" } -UseBasicParsing
        $sourcePath = $tmpDownload
    }

    if (-not (Test-Path $sourcePath -PathType Leaf)) {
        throw "找不到 GGUF 文件: $sourcePath"
    }

    # Validate GGUF magic header ("GGUF")
    $fs = [System.IO.File]::OpenRead($sourcePath)
    try {
        $hdr = New-Object byte[] 4
        $read = $fs.Read($hdr, 0, 4)
        if ($read -lt 4 -or [System.Text.Encoding]::ASCII.GetString($hdr) -ne "GGUF") {
            throw "文件头校验失败：不是有效的 GGUF 格式 ($sourcePath)"
        }
    }
    finally { $fs.Dispose() }

    $actualHash = (Get-FileHash -Algorithm SHA256 -Path $sourcePath).Hash
    if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
        if ($actualHash -ine $ExpectedSha256.Trim()) {
            throw "SHA-256 校验失败！期望=$($ExpectedSha256.Trim()), 实际=$actualHash"
        }
        Write-Output "[Verified] SHA-256 校验通过: $actualHash"
    } else {
        Write-Output "[Info] 计算得到 SHA-256: $actualHash"
    }

    # Atomic backup of existing adapter directory into %LOCALAPPDATA%\Phos\AI\adapter-backup-<timestamp>
    $aiRoot = Split-Path -Parent $TargetDir
    if (-not (Test-Path $aiRoot)) { New-Item -ItemType Directory -Force -Path $aiRoot | Out-Null }

    $stagingDir = Join-Path $aiRoot ("adapter-staging-" + [Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $stagingDir | Out-Null

    $destFileName = "phos-v2-qat2.gguf"
    $stagedGguf = Join-Path $stagingDir $destFileName
    Copy-Item -Force $sourcePath $stagedGguf

    $manifestObj = [ordered]@{
        name               = $AdapterName
        version            = $AdapterVersion
        productionEligible = $true
        adapterFile        = $destFileName
        adapterGgufSHA256  = $actualHash
        updatedAt          = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
        sourceFile         = (Split-Path -Leaf $sourcePath)
    }
    $manifestJson = $manifestObj | ConvertTo-Json -Depth 4
    [System.IO.File]::WriteAllText((Join-Path $stagingDir "manifest.json"), $manifestJson, [System.Text.UTF8Encoding]::new($false))

    if (Test-Path $TargetDir) {
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $backupDir = Join-Path $aiRoot "adapter-backup-$stamp"
        Write-Output "备份旧版适配器 -> $backupDir"
        Move-Item -Path $TargetDir -Destination $backupDir
    }

    Move-Item -Path $stagingDir -Destination $TargetDir
    Write-Output ""
    Write-Output "热更新完成！Phos 下次调用本地 AI 修图时将自动优先加载新适配器："
    $null = Verify-TargetDir $TargetDir
}
finally {
    if ($tmpDownload -and (Test-Path $tmpDownload)) {
        Remove-Item -Force $tmpDownload -ErrorAction SilentlyContinue
    }
}
