param(
    [switch]$Mirror,
    [string]$ModelsDir = (Join-Path $env:LOCALAPPDATA "Phos\Models")
)
$ErrorActionPreference = 'Stop'

$hostBase = if ($Mirror) { "https://hf-mirror.com/" } else { "https://huggingface.co/" }
New-Item -ItemType Directory -Force -Path $ModelsDir | Out-Null

$models = @(
    @{
        Name     = "Real-ESRGAN x2 (Super Resolution)"
        FileName = "superRes.onnx"
        RelUrl   = "SceneWorks/real-esrgan-onnx/resolve/09f741bac80a246b407da3ee902bf5f3291b602f/real_esrgan_x2.onnx"
        Sha256   = "7115BA92E8A1BFA63D68558EF006EF3D91273A068D321B1439F8BB1C9179002C"
        Bytes    = 67073434L
    },
    @{
        Name     = "Depth Anything V2 Small (Monocular Depth)"
        FileName = "depth-anything-v2-small.onnx"
        RelUrl   = "onnx-community/depth-anything-v2-small/resolve/4472b7362082ad9968fee890ca0f1e5aca36b93d/onnx/model.onnx"
        Sha256   = "AFB6A5C28F3B6BF1618C6E43F02073EF9DFDC70E937502D51603E57B0A1DF10C"
        Bytes    = 99060839L
    },
    @{
        Name     = "LaMa (AI Object Inpainting)"
        FileName = "lama_fp32.onnx"
        RelUrl   = "Carve/LaMa-ONNX/resolve/c3c0c9e468934d62e79c329e35d82dd09ff8c444/lama_fp32.onnx"
        Sha256   = "1FAEF5301D78DB7DDA502FE59966957EC4B79DD64E16F03ED96913C7A4EB68D6"
        Bytes    = 208044816L
    },
    @{
        Name     = "Sky Segmentation (SkySeg ONNX)"
        FileName = "skyseg.onnx"
        RelUrl   = "JianyuanWang/skyseg/resolve/3ba8c6df1d9ba9ff26f637c7ba9568ac11a9aa7f/skyseg.onnx"
        Sha256   = "AB9C34C64C3D821220A2886A4A06DA4642FFA14D5B30E8D5339056A089AA1D39"
        Bytes    = 175997079L
    }
)

foreach ($m in $models) {
    $dest = Join-Path $ModelsDir $m.FileName
    if (Test-Path $dest) {
        $existingHash = (Get-FileHash -Algorithm SHA256 -Path $dest).Hash
        if ($existingHash -eq $m.Sha256) {
            Write-Output "[OK] $($m.FileName) already verified ($($m.Sha256))"
            continue
        }
        Write-Warning "Existing $($m.FileName) hash mismatch ($existingHash); re-downloading..."
        Remove-Item -Force $dest
    }

    $url = $hostBase + $m.RelUrl
    $tmp = "$dest.download"
    Write-Output "Downloading $($m.Name) -> $dest"
    Invoke-WebRequest -Uri $url -OutFile $tmp -UseBasicParsing

    $len = (Get-Item $tmp).Length
    if ($len -ne $m.Bytes) {
        Remove-Item -Force $tmp
        throw "Size mismatch for $($m.FileName): expected $($m.Bytes), got $len"
    }
    $hash = (Get-FileHash -Algorithm SHA256 -Path $tmp).Hash
    if ($hash -ne $m.Sha256) {
        Remove-Item -Force $tmp
        throw "SHA-256 mismatch for $($m.FileName): expected $($m.Sha256), got $hash"
    }
    Move-Item -Force $tmp $dest
    Write-Output "[Verified] $($m.FileName) SHA-256 = $hash"
}

Write-Output ""
Write-Output "All pinned ONNX models installed cleanly to: $ModelsDir"
Write-Output "Optional custom slots supported if manually imported via AI Model Hub:"
Write-Output "  - denoise.onnx      (NCHW sRGB [0..1] AI denoising network)"
Write-Output "  - face_parsing.onnx (BiSeNet 19-class 512x512 portrait parts)"
Write-Output "  - Local Qwen3-VL:   $env:LOCALAPPDATA\Phos\AI\Prepared\{qwen3vl-4b-q4km.gguf, mmproj-f16.gguf, phos-p2-f32.gguf}"
