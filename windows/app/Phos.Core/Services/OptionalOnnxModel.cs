using System.Net.Http;
using System.Security.Cryptography;

namespace Phos.Core.Services;

public sealed record OptionalOnnxModel(string Name, string FileName, string ModelRelativeUrl, string ExpectedSha256, long ExpectedLength, string FallbackDescription)
{
    public static readonly OptionalOnnxModel SuperResolution = new("Real-ESRGAN ×2", "superRes.onnx",
        "SceneWorks/real-esrgan-onnx/resolve/09f741bac80a246b407da3ee902bf5f3291b602f/real_esrgan_x2.onnx",
        "7115BA92E8A1BFA63D68558EF006EF3D91273A068D321B1439F8BB1C9179002C", 67073434, "导出时会使用 Lanczos 2×");
    public static readonly OptionalOnnxModel Depth = new("Depth Anything V2 Small", "depth-anything-v2-small.onnx",
        "onnx-community/depth-anything-v2-small/resolve/4472b7362082ad9968fee890ca0f1e5aca36b93d/onnx/model.onnx",
        "AFB6A5C28F3B6BF1618C6E43F02073EF9DFDC70E937502D51603E57B0A1DF10C", 99060839, "未安装时使用内置单目深度估计");
    public static readonly OptionalOnnxModel LaMa = new("LaMa", "lama_fp32.onnx",
        "Carve/LaMa-ONNX/resolve/c3c0c9e468934d62e79c329e35d82dd09ff8c444/lama_fp32.onnx",
        "1FAEF5301D78DB7DDA502FE59966957EC4B79DD64E16F03ED96913C7A4EB68D6", 208044816, "未安装时使用内置内容感知消除");
    public static readonly OptionalOnnxModel Sky = new("Sky Segmentation", "skyseg.onnx",
        "JianyuanWang/skyseg/resolve/3ba8c6df1d9ba9ff26f637c7ba9568ac11a9aa7f/skyseg.onnx",
        "AB9C34C64C3D821220A2886A4A06DA4642FFA14D5B30E8D5339056A089AA1D39", 175997079, "未安装时使用离线天空分割");
    public static readonly OptionalOnnxModel NeuralDenoise = new("AI 降噪 (Neural Denoise ONNX)", "denoise.onnx",
        "", "", 0, "未安装时使用 GPU 线性降噪；支持导入兼容 NCHW sRGB 降噪 ONNX");

    public static readonly OptionalOnnxModel[] AllSlots = [SuperResolution, Depth, LaMa, Sky, NeuralDenoise];

    public bool HasPinnedDownload => !string.IsNullOrEmpty(ModelRelativeUrl) && ExpectedLength > 0 && !string.IsNullOrEmpty(ExpectedSha256);

    private static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(5) };

    public string ModelPath => Path.Combine(AppPaths.ModelsDirectory, FileName);

    public async Task DownloadAsync(bool useMirror, CancellationToken cancellationToken)
    {
        if (!HasPinnedDownload)
            throw new InvalidOperationException("该模型插槽无固定远程下载地址，请点击导入本地 ONNX 模型。");
        string host = useMirror ? "https://hf-mirror.com/" : "https://huggingface.co/";
        var url = new Uri(host + ModelRelativeUrl);
        using var response = await Http.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength is { } declaredLength && declaredLength != ExpectedLength)
            throw new IOException("Unexpected ONNX file size");

        Directory.CreateDirectory(AppPaths.ModelsDirectory);
        string temporary = ModelPath + ".download-" + Guid.NewGuid().ToString("N");
        try
        {
            await using var source = await response.Content.ReadAsStreamAsync(cancellationToken);
            await using (var file = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 128 * 1024, true))
            {
                byte[] buffer = new byte[128 * 1024];
                long bytes = 0;
                int read;
                while ((read = await source.ReadAsync(buffer, cancellationToken)) > 0)
                {
                    bytes += read;
                    if (bytes > ExpectedLength) throw new IOException("Unexpected ONNX file size");
                    await file.WriteAsync(buffer.AsMemory(0, read), cancellationToken);
                }
                if (bytes != ExpectedLength) throw new IOException("Incomplete ONNX download");
            }
            await InstallVerifiedAsync(temporary, cancellationToken);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    public async Task ImportAsync(string path, CancellationToken cancellationToken)
    {
        Directory.CreateDirectory(AppPaths.ModelsDirectory);
        string temporary = ModelPath + ".import-" + Guid.NewGuid().ToString("N");
        try
        {
            await using (var input = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 128 * 1024, true))
            {
                if (input.Length == 0 || (HasPinnedDownload && input.Length != ExpectedLength))
                    throw new IOException($"This file does not match {Name}");
                await using var output = new FileStream(temporary, FileMode.CreateNew, FileAccess.Write, FileShare.None, 128 * 1024, true);
                await input.CopyToAsync(output, cancellationToken);
            }
            if (HasPinnedDownload)
                await InstallVerifiedAsync(temporary, cancellationToken);
            else
                File.Move(temporary, ModelPath, overwrite: true);
        }
        finally
        {
            if (File.Exists(temporary)) File.Delete(temporary);
        }
    }

    private async Task InstallVerifiedAsync(string temporary, CancellationToken cancellationToken)
    {
        byte[] hash;
        await using (var file = new FileStream(temporary, FileMode.Open, FileAccess.Read, FileShare.Read, 128 * 1024, true))
            hash = await SHA256.HashDataAsync(file, cancellationToken);
        if (!string.Equals(Convert.ToHexString(hash), ExpectedSha256, StringComparison.Ordinal))
            throw new IOException("The model failed SHA-256 verification");
        cancellationToken.ThrowIfCancellationRequested();
        File.Move(temporary, ModelPath, overwrite: true);
    }
}
