using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text;
using WinRT;

namespace Phos.App.Interop;

[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
public struct PhosImageInfo
{
    public int Width;
    public int Height;
    public int IsRaw;
    public int HasDisparity;
    public float Iso;
    public float ShutterSeconds;
    public float Aperture;
    public float FocalLengthMm;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 64)]
    public string CameraMake;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 96)]
    public string CameraModel;
    [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)]
    public string LensModel;
}

[ComImport]
[InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
[Guid("63aad0b8-7c24-40ff-85a8-640d944cc325")]
internal interface ISwapChainPanelNative
{
    [PreserveSig]
    int SetSwapChain(IntPtr swapChain);
}

public sealed class NativeEngine : IDisposable
{
    private const string DllName = "PhosEngine.dll";

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Ansi)]
    private static extern IntPtr phos_engine_create(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string shaderDirUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string assetsDirUtf8);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_engine_destroy(IntPtr engine);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_engine_self_test(IntPtr engine, byte[] outReportUtf8, int outReportCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_gpu_verify_all_kernels(IntPtr engine, byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_image_open(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string filePathUtf8,
        int rawEmbeddedLensCorrection,
        out IntPtr outImage,
        out PhosImageInfo outInfo,
        byte[] outErrorUtf8,
        int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_image_open_ex(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string filePathUtf8,
        int rawEmbeddedLensCorrection,
        int libRawHighlightMode,
        out IntPtr outImage,
        out PhosImageInfo outInfo,
        byte[] outErrorUtf8,
        int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_image_create_rgba32f(
        IntPtr engine, int width, int height, float[] rgbaFloatPixels, out IntPtr outImage);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_image_release(IntPtr image);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_render_thumbnail_bgra8(
        IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        int maxEdge,
        out int outWidth, out int outHeight,
        byte[] outBgraBuffer, int maxByteCount,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_render_histogram(
        IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        int[] outR256, int[] outG256, int[] outB256, int[] outL256);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_sample_depth(IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        double x, double y, int fullRes, int lensCompare, out double depth);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_sample_color(
        IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        double normX, double normY, int beforeAdjustments,
        out double outR, out double outG, out double outB);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern double phos_auto_straighten(IntPtr engine, IntPtr image);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_auto_straighten_json(IntPtr engine, IntPtr image, byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_upright_solve_json(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string guidesJsonUtf8,
        double width, double height, int constrainCrop,
        byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_auto_tone_json(
        IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string forcedSceneUtf8,
        byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_clut_list_json(IntPtr engine, byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_clut_reload(IntPtr engine);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_clut_import(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathUtf8,
        byte[] outNameUtf8, int outNameCap,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_dcp_list_json(IntPtr engine, byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_dcp_import(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathUtf8,
        byte[] outProfileIdUtf8, int outProfileIdCap,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_icc_list_json(IntPtr engine, byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_icc_import(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathUtf8,
        byte[] outProfileIdUtf8, int outProfileIdCap,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_lens_list_json(IntPtr engine, byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_lens_reload(IntPtr engine);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_lens_resolve_json(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string profileIdUtf8,
        double focal, double aperture, double distance, double cameraCrop,
        byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_lens_auto_match_json(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string cameraModelUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string lensModelUtf8,
        double focal, double aperture,
        byte[] outJsonUtf8, int outJsonCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_lens_import_xml(
        IntPtr engine,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string xmlPathUtf8,
        out int outImportedCount,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_clear_stage_cache(IntPtr engine);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_invalidate_ai_mask_cache(IntPtr engine, IntPtr image);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_swapchain_create(
        IntPtr engine, int width, int height, int preferHdr,
        out IntPtr outSwapChain, out IntPtr outDxgiSwapChainPtr, out int outIsHdrScrgb);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_swapchain_resize(
        IntPtr engine, IntPtr swapChain, int width, int height, float scaleX, float scaleY);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_render_to_swapchain_ex(
        IntPtr engine, IntPtr image, IntPtr swapChain,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        int fullRes, int cropMode, int beforeOriginal, int lensCompare, int splitComparison, float splitPosition,
        int clippingOverlay, int edrEnabled, float sdrWhiteNitsRatio,
        float normRectX, float normRectY, float normRectW, float normRectH,
        out int outRenderedWidth, out int outRenderedHeight,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_render_to_swapchain_v3(
        IntPtr engine, IntPtr image, IntPtr swapChain,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        int fullRes, int interactiveDraft, int cropMode, int beforeOriginal, int lensCompare, int splitComparison, float splitPosition,
        int clippingOverlay,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? softProofJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string? maskOverlayIdUtf8,
        int edrEnabled, float sdrWhiteNitsRatio,
        float normRectX, float normRectY, float normRectW, float normRectH,
        out int outRenderedWidth, out int outRenderedHeight,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern void phos_swapchain_destroy(IntPtr swapChain);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_fuse_files(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathsJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string destinationUtf8,
        int mode, int alignment, out int framesUsed, byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_stitch_panorama(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathsJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string destinationUtf8,
        int projection, int autoCrop, out int outUsedFrames, out int outDroppedFrames,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_export_image(
        IntPtr engine, IntPtr image,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string paramsJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string exportSettingsJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourcePathUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string destPathUtf8,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_color_match_json(
        IntPtr engine,
        IntPtr sourceImage,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string sourceParamsJsonUtf8,
        IntPtr referenceImage,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string referenceParamsJsonUtf8,
        [MarshalAs(UnmanagedType.LPUTF8Str)] string optionsJsonUtf8,
        byte[] outJsonUtf8, int outJsonCap,
        byte[] outErrorUtf8, int outErrorCap);

    [DllImport(DllName, CallingConvention = CallingConvention.Cdecl)]
    private static extern int phos_cull_analyze_file_json(
        [MarshalAs(UnmanagedType.LPUTF8Str)] string filePathUtf8,
        byte[] outJsonUtf8, int outJsonCap,
        byte[] outErrorUtf8, int outErrorCap);

    private IntPtr _handle;
    private readonly object _gate = new();

    public bool IsInitialized => _handle != IntPtr.Zero;

    public NativeEngine(string? shaderDir = null, string? assetsDir = null)
    {
        var baseDir = AppContext.BaseDirectory;
        shaderDir ??= Path.Combine(baseDir, "shaders");
        assetsDir ??= Path.Combine(baseDir, "assets");
        _handle = phos_engine_create(shaderDir, assetsDir);
    }

    private static string DecodeUtf8Buf(byte[] buf)
    {
        int len = Array.IndexOf(buf, (byte)0);
        if (len < 0) len = buf.Length;
        return Encoding.UTF8.GetString(buf, 0, len);
    }

    public (bool ok, string report) SelfTest()
    {
        lock (_gate)
        {
            if (_handle == IntPtr.Zero) return (false, "PhosEngine creation failed");
            var buf = new byte[512];
            int rc = phos_engine_self_test(_handle, buf, buf.Length);
            return (rc == 0, DecodeUtf8Buf(buf));
        }
    }

    public IntPtr OpenImage(string filePath, bool rawEmbeddedLens, out PhosImageInfo info, out string error)
        => OpenImageEx(filePath, rawEmbeddedLens, 5, out info, out error);

    public IntPtr OpenImageEx(string filePath, bool rawEmbeddedLens, int libRawHighlightMode, out PhosImageInfo info, out string error)
    {
        info = default;
        IntPtr handle;
        lock (_gate) handle = _handle;
        if (handle == IntPtr.Zero) { error = "Engine disposed"; return IntPtr.Zero; }
        var errBuf = new byte[512];
        int rc = phos_image_open_ex(handle, filePath, rawEmbeddedLens ? 1 : 0, libRawHighlightMode, out IntPtr img, out info, errBuf, errBuf.Length);
        error = rc == 0 ? string.Empty : DecodeUtf8Buf(errBuf);
        return rc == 0 ? img : IntPtr.Zero;
    }

    public IntPtr CreateImageFromRgba32F(int width, int height, float[] rgba)
    {
        lock (_gate)
        {
            if (_handle == IntPtr.Zero) return IntPtr.Zero;
            int rc = phos_image_create_rgba32f(_handle, width, height, rgba, out IntPtr img);
            return rc == 0 ? img : IntPtr.Zero;
        }
    }

    public void ReleaseImage(IntPtr image)
    {
        lock (_gate)
        {
            if (image != IntPtr.Zero) phos_image_release(image);
        }
    }

    public bool RenderThumbnailBgra8(IntPtr imageHandle, string paramsJson, int maxEdge,
        out int width, out int height, out byte[] bgraBytes, out string error)
    {
        width = 0; height = 0; bgraBytes = Array.Empty<byte>(); error = string.Empty;
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return false;
        var buf = new byte[maxEdge * maxEdge * 4];
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_render_thumbnail_bgra8(_handle, imageHandle, paramsJson, maxEdge,
                out width, out height, buf, buf.Length, errBuf, errBuf.Length);
            if (rc != 0)
            {
                error = DecodeUtf8Buf(errBuf);
                return false;
            }
        }
        int used = width * height * 4;
        bgraBytes = buf.AsSpan(0, Math.Min(used, buf.Length)).ToArray();
        return width > 0 && height > 0;
    }

    public bool RenderHistogram(IntPtr imageHandle, string paramsJson,
        out int[] r256, out int[] g256, out int[] b256, out int[] l256)
    {
        r256 = new int[256]; g256 = new int[256]; b256 = new int[256]; l256 = new int[256];
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return false;
        lock (_gate)
        {
            return phos_render_histogram(_handle, imageHandle, paramsJson, r256, g256, b256, l256) == 0;
        }
    }

    public bool SampleDepth(IntPtr image, string json, double x, double y, bool fullRes, bool lensCompare, out double depth)
    {
        depth = 0;
        lock (_gate)
            return _handle != IntPtr.Zero && image != IntPtr.Zero &&
                phos_sample_depth(_handle, image, json, x, y, fullRes ? 1 : 0, lensCompare ? 1 : 0, out depth) == 0;
    }

    public bool SampleColor(IntPtr imageHandle, string paramsJson, double normX, double normY, bool beforeAdjustments,
        out double r, out double g, out double b)
    {
        r = g = b = 0.5;
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return false;
        lock (_gate)
        {
            return phos_sample_color(_handle, imageHandle, paramsJson, normX, normY,
                beforeAdjustments ? 1 : 0, out r, out g, out b) == 0;
        }
    }

    public double AutoStraighten(IntPtr imageHandle)
    {
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return 0.0;
        lock (_gate)
        {
            return phos_auto_straighten(_handle, imageHandle);
        }
    }

    public (bool valid, double angle, double confidence, string source) AutoStraightenDetail(IntPtr imageHandle)
    {
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return (false, 0.0, 0.0, string.Empty);
        var buf = new byte[1024];
        lock (_gate)
        {
            phos_auto_straighten_json(_handle, imageHandle, buf, buf.Length);
        }
        try
        {
            using var doc = System.Text.Json.JsonDocument.Parse(DecodeUtf8Buf(buf));
            var r = doc.RootElement;
            bool valid = r.TryGetProperty("valid", out var v) && v.GetBoolean();
            double angle = r.TryGetProperty("angle", out var a) ? a.GetDouble() : 0.0;
            double conf = r.TryGetProperty("confidence", out var c) ? c.GetDouble() : 0.0;
            string src = r.TryGetProperty("source", out var s) ? (s.GetString() ?? "") : "";
            return (valid, angle, conf, src);
        }
        catch { return (false, 0.0, 0.0, string.Empty); }
    }

    public static string SolveUprightJson(string guidesJson, double width, double height, bool constrainCrop)
    {
        var buf = new byte[4096];
        phos_upright_solve_json(guidesJson, width, height, constrainCrop ? 1 : 0, buf, buf.Length);
        return DecodeUtf8Buf(buf);
    }

    public string AutoToneJson(IntPtr imageHandle, string forcedScene = "")
    {
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return "{}";
        var buf = new byte[4096];
        lock (_gate)
        {
            phos_auto_tone_json(_handle, imageHandle, forcedScene, buf, buf.Length);
        }
        return DecodeUtf8Buf(buf);
    }

    public string ClutListJson()
    {
        if (_handle == IntPtr.Zero) return "[]";
        var buf = new byte[262144];
        lock (_gate)
        {
            phos_clut_list_json(_handle, buf, buf.Length);
        }
        return DecodeUtf8Buf(buf);
    }

    public void ClutReload()
    {
        if (_handle == IntPtr.Zero) return;
        lock (_gate) { phos_clut_reload(_handle); }
    }

    public bool ImportClut(string sourcePath, out string relativeName, out string error)
    {
        relativeName = string.Empty;
        error = string.Empty;
        if (_handle == IntPtr.Zero) return false;
        var nameBuf = new byte[1024];
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_clut_import(_handle, sourcePath, nameBuf, nameBuf.Length, errBuf, errBuf.Length);
            if (rc != 0) { error = DecodeUtf8Buf(errBuf); return false; }
            relativeName = DecodeUtf8Buf(nameBuf);
            return true;
        }
    }

    public string DcpListJson()
    {
        if (_handle == IntPtr.Zero) return "[]";
        var buf = new byte[65536];
        lock (_gate) { phos_dcp_list_json(_handle, buf, buf.Length); }
        return DecodeUtf8Buf(buf);
    }

    public bool ImportDcp(string sourcePath, out string profileId, out string error)
    {
        profileId = string.Empty;
        error = string.Empty;
        if (_handle == IntPtr.Zero) return false;
        var idBuf = new byte[512];
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_dcp_import(_handle, sourcePath, idBuf, idBuf.Length, errBuf, errBuf.Length);
            if (rc != 0) { error = DecodeUtf8Buf(errBuf); return false; }
            profileId = DecodeUtf8Buf(idBuf);
            return true;
        }
    }

    public string IccListJson()
    {
        if (_handle == IntPtr.Zero) return "[]";
        var buf = new byte[65536];
        lock (_gate) { phos_icc_list_json(_handle, buf, buf.Length); }
        return DecodeUtf8Buf(buf);
    }

    public bool ImportIcc(string sourcePath, out string profileId, out string error)
    {
        profileId = string.Empty;
        error = string.Empty;
        if (_handle == IntPtr.Zero) return false;
        var idBuf = new byte[512];
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_icc_import(_handle, sourcePath, idBuf, idBuf.Length, errBuf, errBuf.Length);
            if (rc != 0) { error = DecodeUtf8Buf(errBuf); return false; }
            profileId = DecodeUtf8Buf(idBuf);
            return true;
        }
    }

    public void ClearStageCache()
    {
        if (_handle == IntPtr.Zero) return;
        lock (_gate) { phos_clear_stage_cache(_handle); }
    }

    public void InvalidateAiMaskCache(IntPtr imageHandle)
    {
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return;
        lock (_gate) { phos_invalidate_ai_mask_cache(_handle, imageHandle); }
    }

    public string LensListJson()
    {
        if (_handle == IntPtr.Zero) return "[]";
        var buf = new byte[262144];
        lock (_gate)
        {
            phos_lens_list_json(_handle, buf, buf.Length);
        }
        return DecodeUtf8Buf(buf);
    }

    public void LensReload()
    {
        if (_handle == IntPtr.Zero) return;
        lock (_gate) { phos_lens_reload(_handle); }
    }

    public string LensResolveJson(string profileId, double focal, double aperture, double distance, double crop)
    {
        if (_handle == IntPtr.Zero) return "{}";
        var buf = new byte[16384];
        lock (_gate)
        {
            phos_lens_resolve_json(_handle, profileId, focal, aperture, distance, crop, buf, buf.Length);
        }
        return DecodeUtf8Buf(buf);
    }

    public string LensAutoMatchJson(string cameraModel, string lensModel, double focal, double aperture)
    {
        if (_handle == IntPtr.Zero) return "{}";
        var buf = new byte[16384];
        lock (_gate)
        {
            phos_lens_auto_match_json(_handle, cameraModel, lensModel, focal, aperture, buf, buf.Length);
        }
        return DecodeUtf8Buf(buf);
    }

    public bool LensImportXml(string xmlPath, out int importedCount, out string error)
    {
        importedCount = 0; error = string.Empty;
        if (_handle == IntPtr.Zero) return false;
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_lens_import_xml(_handle, xmlPath, out importedCount, errBuf, errBuf.Length);
            if (rc != 0) error = DecodeUtf8Buf(errBuf);
            return rc == 0;
        }
    }

    public bool TryCreateSwapChainForPanel(SwapChainPanel panel, int width, int height, bool preferHdr,
        out IntPtr swapChainHandle, out bool isHdrScrgb)
    {
        swapChainHandle = IntPtr.Zero;
        isHdrScrgb = false;
        IntPtr dxgiPtr;
        int hdrFlag;
        lock (_gate)
        {
            if (_handle == IntPtr.Zero) return false;
            int rc = phos_swapchain_create(_handle, Math.Max(1, width), Math.Max(1, height),
                preferHdr ? 1 : 0, out swapChainHandle, out dxgiPtr, out hdrFlag);
            if (rc != 0 || dxgiPtr == IntPtr.Zero) return false;
        }

        var nativePanel = panel.As<ISwapChainPanelNative>();
        int hr = nativePanel.SetSwapChain(dxgiPtr);
        if (hr != 0)
        {
            DestroySwapChain(swapChainHandle);
            swapChainHandle = IntPtr.Zero;
            return false;
        }
        isHdrScrgb = hdrFlag != 0;
        return true;
    }

    public bool ResizeSwapChain(IntPtr swapChainHandle, int width, int height, float scaleX, float scaleY)
    {
        lock (_gate)
        {
            if (_handle == IntPtr.Zero || swapChainHandle == IntPtr.Zero) return false;
            return phos_swapchain_resize(_handle, swapChainHandle, Math.Max(1, width), Math.Max(1, height), scaleX, scaleY) == 0;
        }
    }

    public bool RenderToSwapChain(IntPtr imageHandle, IntPtr swapChainHandle, string paramsJson,
        bool clippingOverlay, bool edrEnabled, float normX, float normY, float normW, float normH, out string error)
    {
        return RenderToSwapChainEx(imageHandle, swapChainHandle, paramsJson,
            false, false, false, false, false, 0.5f,
            clippingOverlay, edrEnabled, normX, normY, normW, normH,
            out _, out _, out error);
    }

    public bool RenderToSwapChainEx(IntPtr imageHandle, IntPtr swapChainHandle, string paramsJson,
        bool fullRes, bool cropMode, bool beforeOriginal, bool lensCompare, bool splitComparison, float splitPos,
        bool clippingOverlay, bool edrEnabled, float normX, float normY, float normW, float normH,
        out int renderedW, out int renderedH, out string error, bool depthOverlay = false,
        bool interactiveDraft = false, string? softProofJson = null, string? maskOverlayId = null)
    {
        renderedW = 0; renderedH = 0; error = string.Empty;
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero || swapChainHandle == IntPtr.Zero) return false;
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_render_to_swapchain_v3(_handle, imageHandle, swapChainHandle, paramsJson,
                fullRes ? 1 : 0, interactiveDraft ? 1 : 0, cropMode ? 1 : 0, beforeOriginal ? 1 : 0,
                lensCompare ? 1 : 0, splitComparison ? 1 : 0, splitPos,
                (clippingOverlay ? 1 : 0) | (depthOverlay ? 2 : 0),
                softProofJson, maskOverlayId,
                edrEnabled ? 1 : 0, 1.0f,
                normX, normY, normW, normH,
                out renderedW, out renderedH, errBuf, errBuf.Length);
            if (rc != 0) error = DecodeUtf8Buf(errBuf);
            return rc == 0;
        }
    }

    public void DestroySwapChain(IntPtr swapChainHandle)
    {
        lock (_gate)
        {
            if (swapChainHandle != IntPtr.Zero) phos_swapchain_destroy(swapChainHandle);
        }
    }

    public static (bool success, int framesUsed, string error) FuseFiles(
        string[] paths, string destination, int mode, int alignment)
    {
        var json = System.Text.Json.JsonSerializer.Serialize(paths);
        var error = new byte[512];
        int result = phos_fuse_files(json, destination, mode, alignment, out int used, error, error.Length);
        return (result == 0, used, DecodeUtf8Buf(error));
    }

    public static (bool success, int usedFrames, int droppedFrames, string error) StitchPanorama(
        string[] paths, string destination, int projection, bool autoCrop)
    {
        var json = System.Text.Json.JsonSerializer.Serialize(paths);
        var error = new byte[512];
        int rc = phos_stitch_panorama(json, destination, projection, autoCrop ? 1 : 0,
            out int used, out int dropped, error, error.Length);
        return (rc == 0, used, dropped, DecodeUtf8Buf(error));
    }

    public static (bool ok, string detail) ExportFile(string sourcePath, string destination, bool rawLens,
        string editJson, string exportJson, int libRawHighlightMode = 5)
    {
        using var exporter = new NativeEngine();
        var image = exporter.OpenImageEx(sourcePath, rawLens, libRawHighlightMode, out _, out var openError);
        if (image == IntPtr.Zero) return (false, openError);
        try
        {
            bool ok = exporter.ExportImage(image, editJson, exportJson, sourcePath, destination, out var detail);
            return (ok, detail);
        }
        finally
        {
            exporter.ReleaseImage(image);
        }
    }

    public bool ExportImage(IntPtr imageHandle, string paramsJson, string exportSettingsJson,
        string sourcePath, string destPath, out string error)
    {
        error = string.Empty;
        if (_handle == IntPtr.Zero || imageHandle == IntPtr.Zero) return false;
        var errBuf = new byte[512];
        lock (_gate)
        {
            int rc = phos_export_image(_handle, imageHandle, paramsJson, exportSettingsJson, sourcePath, destPath, errBuf, errBuf.Length);
            error = DecodeUtf8Buf(errBuf);
            return rc == 0;
        }
    }

    public bool ColorMatchJson(IntPtr sourceImageHandle, string sourceParamsJson, string referencePath,
        string optionsJson, out string resultJson, out string error)
    {
        resultJson = string.Empty;
        error = string.Empty;
        if (_handle == IntPtr.Zero || sourceImageHandle == IntPtr.Zero || string.IsNullOrWhiteSpace(referencePath))
        {
            error = "Invalid image handles";
            return false;
        }
        IntPtr refHandle = IntPtr.Zero;
        lock (_gate)
        {
            var errBuf = new byte[512];
            int openRc = phos_image_open(_handle, referencePath, 1, out refHandle, out _, errBuf, errBuf.Length);
            if (openRc != 0 || refHandle == IntPtr.Zero)
            {
                error = DecodeUtf8Buf(errBuf);
                return false;
            }
            try
            {
                var jsonBuf = new byte[64 * 1024];
                int rc = phos_color_match_json(_handle, sourceImageHandle, sourceParamsJson, refHandle, "{}",
                    optionsJson, jsonBuf, jsonBuf.Length, errBuf, errBuf.Length);
                if (rc != 0)
                {
                    error = DecodeUtf8Buf(errBuf);
                    return false;
                }
                resultJson = DecodeUtf8Buf(jsonBuf);
                return !string.IsNullOrWhiteSpace(resultJson);
            }
            finally
            {
                phos_image_release(refHandle);
            }
        }
    }

    public static bool CullAnalyzeFileJson(string filePath, out string resultJson, out string error)
    {
        var jsonBuf = new byte[32 * 1024];
        var errBuf = new byte[512];
        int rc = phos_cull_analyze_file_json(filePath, jsonBuf, jsonBuf.Length, errBuf, errBuf.Length);
        resultJson = rc == 0 ? DecodeUtf8Buf(jsonBuf) : string.Empty;
        error = rc == 0 ? string.Empty : DecodeUtf8Buf(errBuf);
        return rc == 0 && !string.IsNullOrWhiteSpace(resultJson);
    }

    public void Dispose()
    {
        lock (_gate)
        {
            if (_handle != IntPtr.Zero)
            {
                phos_engine_destroy(_handle);
                _handle = IntPtr.Zero;
            }
        }
        GC.SuppressFinalize(this);
    }

    ~NativeEngine()
    {
        if (_handle != IntPtr.Zero)
        {
            phos_engine_destroy(_handle);
            _handle = IntPtr.Zero;
        }
    }
}
