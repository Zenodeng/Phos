using Phos.Core.Models;
using System.Globalization;

namespace Phos.Core.Services;

public enum InspectorCategory
{
    Light,
    Color,
    Detail,
    Geometry,
    Masks
}

public static class InspectorCategoryExtensions
{
    public static string Label(this InspectorCategory c) => c switch
    {
        InspectorCategory.Light => "明暗",
        InspectorCategory.Color => "色彩",
        InspectorCategory.Detail => "细节",
        InspectorCategory.Geometry => "变换",
        InspectorCategory.Masks => "蒙版",
        _ => c.ToString()
    };

    public static string LocalizedTitle(this InspectorCategory c)
    {
        if (LocalizationService.Shared.IsEnglish && c == InspectorCategory.Geometry)
            return "Crop";
        return LocalizationService.Tr(c.Label());
    }

    public static InspectorCategory CategoryForGroup(string groupTitle) => groupTitle switch
    {
        "白平衡" or "基本" or "质感与饱和度" => InspectorCategory.Light,
        "曲线" or "颜色分级" or "HSL · 混色" or "黑白" or "校准" or "胶片 CLUT" => InspectorCategory.Color,
        "细节" or "效果" or "焦外散景" or "镜头校正" => InspectorCategory.Detail,
        "变换与裁剪" => InspectorCategory.Geometry,
        _ => InspectorCategory.Masks
    };
}

public sealed record ParameterDescriptor(
    string Id,
    string Label,
    string Group,
    double Min,
    double Max,
    Func<EditParams, double> Get,
    Action<EditParams, double> Set,
    string Unit = "",
    int Decimals = 0,
    double Step = 1.0,
    double Response = 1.0)
{
    private static readonly EditParams Defaults = new();
    public double DefaultValue => Get(Defaults);
    public bool IsModified(EditParams p) => Math.Abs(Get(p) - DefaultValue) > 1e-9;

    public static readonly IReadOnlyList<ParameterDescriptor> All = new ParameterDescriptor[]
    {
        new("temperature", "色温", "白平衡", -100, 100, p => p.Temperature, (p, v) => p.Temperature = v),
        new("tint", "色调", "白平衡", -100, 100, p => p.Tint, (p, v) => p.Tint = v),

        new("exposure", "曝光", "基本", -5, 5, p => p.Exposure, (p, v) => p.Exposure = v, "EV", 2, 0.01),
        new("contrast", "对比度", "基本", -100, 100, p => p.Contrast, (p, v) => p.Contrast = v, "", 0, 1.0, 1.8),
        new("contrastPivot", "对比中心", "基本", -1, 1, p => p.ContrastPivot, (p, v) => p.ContrastPivot = v, "", 2, 0.05),
        new("highlightRolloff", "高光滚降", "基本", 0, 100, p => p.HighlightRolloff, (p, v) => p.HighlightRolloff = v),
        new("highlights", "高光", "基本", -100, 100, p => p.Highlights, (p, v) => p.Highlights = v),
        new("shadows", "阴影", "基本", -100, 100, p => p.Shadows, (p, v) => p.Shadows = v),
        new("whites", "白色", "基本", -100, 100, p => p.Whites, (p, v) => p.Whites = v),
        new("blacks", "黑色", "基本", -100, 100, p => p.Blacks, (p, v) => p.Blacks = v),

        new("texture", "纹理", "质感与饱和度", -100, 100, p => p.Texture, (p, v) => p.Texture = v),
        new("clarity", "清晰度", "质感与饱和度", 0, 100, p => p.Clarity, (p, v) => p.Clarity = v),
        new("dehaze", "去朦胧", "质感与饱和度", -100, 100, p => p.Dehaze, (p, v) => p.Dehaze = v),
        new("vibrance", "鲜艳度", "质感与饱和度", -100, 100, p => p.Vibrance, (p, v) => p.Vibrance = v),
        new("saturation", "饱和度", "质感与饱和度", -100, 100, p => p.Saturation, (p, v) => p.Saturation = v),
        new("hdrLimit", "HDR 极限", "质感与饱和度", 0, 100, p => p.HdrLimit, (p, v) => p.HdrLimit = v),

        new("refineSat", "饱和度补偿", "曲线", 0, 100, p => p.RefineSat, (p, v) => p.RefineSat = v),
        new("gradeBlend", "混合", "颜色分级", 0, 100, p => p.GradeBlend, (p, v) => p.GradeBlend = v),
        new("gradeBalance", "平衡", "颜色分级", -100, 100, p => p.GradeBalance, (p, v) => p.GradeBalance = v),

        new("monoRed", "红", "黑白", 0, 1, p => p.MonoRed, (p, v) => p.MonoRed = v, "", 2, 0.01),
        new("monoGreen", "绿", "黑白", 0, 1, p => p.MonoGreen, (p, v) => p.MonoGreen = v, "", 2, 0.01),
        new("monoBlue", "蓝", "黑白", 0, 1, p => p.MonoBlue, (p, v) => p.MonoBlue = v, "", 2, 0.01),

        new("sharpen", "锐化", "细节", 0, 2, p => p.Sharpen, (p, v) => p.Sharpen = v, "", 2, 0.01),
        new("sharpenRadius", "半径", "细节", 0.3, 3, p => p.SharpenRadius, (p, v) => p.SharpenRadius = v, "px", 2, 0.01),
        new("sharpenDetail", "细节", "细节", 0, 1, p => p.SharpenDetail, (p, v) => p.SharpenDetail = v, "", 2, 0.01),
        new("sharpenMask", "边缘蒙版", "细节", 0, 100, p => p.SharpenMask, (p, v) => p.SharpenMask = v),
        new("denoise", "明度降噪", "细节", 0, 100, p => p.Denoise, (p, v) => p.Denoise = v),
        new("denoiseColor", "颜色降噪", "细节", 0, 100, p => p.DenoiseColor, (p, v) => p.DenoiseColor = v),
        new("aiDenoise", "AI RAW 降噪", "细节", 0, 100, p => p.AiDenoise, (p, v) => p.AiDenoise = v),
        new("aiDenoiseDetail", "AI 细节保留", "细节", 0, 100, p => p.AiDenoiseDetail, (p, v) => p.AiDenoiseDetail = v),
        new("grain", "颗粒", "细节", 0, 100, p => p.Grain, (p, v) => p.Grain = v),
        new("grainSize", "颗粒大小", "细节", 0, 1, p => p.GrainSize, (p, v) => p.GrainSize = v, "", 2, 0.01),
        new("grainRoughness", "颗粒粗糙度", "细节", 0, 1, p => p.GrainRoughness, (p, v) => p.GrainRoughness = v, "", 2, 0.05),

        new("vignette", "暗角", "效果", -100, 100, p => p.Vignette, (p, v) => p.Vignette = v),
        new("vignetteStart", "暗角范围", "效果", 0, 1, p => p.VignetteStart, (p, v) => p.VignetteStart = v, "", 2, 0.01),
        new("halation", "光晕", "效果", 0, 100, p => p.Halation, (p, v) => p.Halation = v),
        new("halationThreshold", "高光阈值", "效果", 0, 100, p => p.HalationThreshold, (p, v) => p.HalationThreshold = v),
        new("halationRadius", "光晕半径", "效果", 0, 1, p => p.HalationRadius, (p, v) => p.HalationRadius = v, "", 2, 0.01),

        new("bokehAmount", "强度", "焦外散景", 0, 100, p => p.BokehAmount, (p, v) => p.BokehAmount = v),
        new("bokehFocusDepth", "对焦深度", "焦外散景", 0, 1, p => p.BokehFocusDepth, (p, v) => p.BokehFocusDepth = v, "", 2, 0.01),
        new("bokehFocusRange", "景深范围", "焦外散景", 0.02, 0.6, p => p.BokehFocusRange, (p, v) => p.BokehFocusRange = v, "", 2, 0.01),
        new("bokehHighlightBoost", "散景光斑", "焦外散景", 0, 100, p => p.BokehHighlightBoost, (p, v) => p.BokehHighlightBoost = v),
        new("bokehCatEye", "猫眼口径蚀", "焦外散景", 0, 100, p => p.BokehCatEye, (p, v) => p.BokehCatEye = v),

        new("caAmount", "色差", "镜头校正", -100, 100, p => p.CaAmount, (p, v) => p.CaAmount = v),
        new("purpleFringe", "紫边", "镜头校正", 0, 100, p => p.PurpleFringe, (p, v) => p.PurpleFringe = v),
        new("calibShadowTint", "阴影色", "校准", -100, 100, p => p.CalibShadowTint, (p, v) => p.CalibShadowTint = v),
        new("cameraProfileAmount", "配置强度", "校准", 0, 2, p => p.CameraProfileAmount, (p, v) => p.CameraProfileAmount = v, "", 2, 0.01),
        new("clutStrength", "浓度", "胶片 CLUT", 0, 1, p => p.ClutStrength, (p, v) => p.ClutStrength = v, "", 2, 0.01),
        new("filmPrintStrength", "显影强度", "胶片 CLUT", 0, 1, p => p.FilmPrintStrength, (p, v) => p.FilmPrintStrength = v, "", 2, 0.01),
        new("filmPrintLatitude", "宽容度保护", "胶片 CLUT", -100, 100, p => p.FilmPrintLatitude, (p, v) => p.FilmPrintLatitude = v),
        new("filmPrintDIR", "成色剂 DIR", "胶片 CLUT", -100, 100, p => p.FilmPrintDIR, (p, v) => p.FilmPrintDIR = v),
        new("filmPrintPreFlash", "暗部预闪", "胶片 CLUT", -100, 100, p => p.FilmPrintPreFlash, (p, v) => p.FilmPrintPreFlash = v),
        new("filmPrintWarmth", "滤色暖冷", "胶片 CLUT", -100, 100, p => p.FilmPrintWarmth, (p, v) => p.FilmPrintWarmth = v),

        new("straighten", "矫正", "变换与裁剪", -45, 45, p => p.Straighten, (p, v) => p.Straighten = v, "°", 2, 0.1),
        new("perspectiveV", "垂直透视", "变换与裁剪", -100, 100, p => p.PerspectiveV, (p, v) => p.PerspectiveV = v),
        new("perspectiveH", "水平透视", "变换与裁剪", -100, 100, p => p.PerspectiveH, (p, v) => p.PerspectiveH = v),
        new("cropX", "裁左", "变换与裁剪", 0, 1, p => p.CropX, (p, v) => p.CropX = v, "", 2, 0.01),
        new("cropY", "裁上", "变换与裁剪", 0, 1, p => p.CropY, (p, v) => p.CropY = v, "", 2, 0.01),
        new("cropW", "宽", "变换与裁剪", 0.1, 1, p => p.CropW, (p, v) => p.CropW = v, "", 2, 0.01),
        new("cropH", "高", "变换与裁剪", 0.1, 1, p => p.CropH, (p, v) => p.CropH = v, "", 2, 0.01),
    };

    private static readonly Dictionary<string, ParameterDescriptor> ById =
        All.ToDictionary(d => d.Id, StringComparer.Ordinal);

    public static ParameterDescriptor Named(string id) => ById[id];
}

public static class ParameterGroupSchema
{
    public static readonly string[] Titles =
    {
        "白平衡", "基本", "质感与饱和度", "曲线", "颜色分级",
        "HSL · 混色", "黑白", "细节", "效果", "焦外散景",
        "镜头校正", "校准", "胶片 CLUT", "变换与裁剪", "局部调整（蒙版）"
    };

    public static EditParams Reset(string group, EditParams original)
    {
        var p = original.Clone();
        var d = new EditParams();
        foreach (var field in ParameterDescriptor.All.Where(f => f.Group == group))
            field.Set(p, field.DefaultValue);

        switch (group)
        {
            case "白平衡":
                p.WhiteBalanceGains = d.WhiteBalanceGains;
                break;
            case "基本":
                p.ContrastPivot = d.ContrastPivot;
                p.HighlightRolloff = d.HighlightRolloff;
                break;
            case "质感与饱和度":
                p.HdrMode = d.HdrMode;
                break;
            case "曲线":
                p.Curve = d.Curve;
                p.LumaCurve = d.LumaCurve;
                p.CurveR = d.CurveR;
                p.CurveG = d.CurveG;
                p.CurveB = d.CurveB;
                break;
            case "颜色分级":
                p.GradeShadow = d.GradeShadow;
                p.GradeMid = d.GradeMid;
                p.GradeHigh = d.GradeHigh;
                break;
            case "HSL · 混色":
                p.Hsl = d.Hsl;
                p.PointColors = d.PointColors;
                break;
            case "黑白":
                p.Mono = d.Mono;
                break;
            case "细节":
                p.GrainRoughness = d.GrainRoughness;
                p.RetouchSpots = d.RetouchSpots;
                p.AiDenoise = d.AiDenoise;
                p.AiDenoiseDetail = d.AiDenoiseDetail;
                p.SuperResolution = d.SuperResolution;
                break;
            case "污点修复":
                p.RetouchSpots = d.RetouchSpots;
                break;
            case "焦外散景":
                p.BokehFocusDepth = d.BokehFocusDepth;
                p.BokehFocusRange = d.BokehFocusRange;
                p.BokehBlades = d.BokehBlades;
                p.BokehHighlightBoost = d.BokehHighlightBoost;
                p.BokehCatEye = d.BokehCatEye;
                p.BokehAutoDepth = d.BokehAutoDepth;
                break;
            case "镜头校正":
                p.LensCorrection = null;
                p.RawEmbeddedLensCorrection = d.RawEmbeddedLensCorrection;
                break;
            case "校准":
                p.PrimRed = d.PrimRed;
                p.PrimGreen = d.PrimGreen;
                p.PrimBlue = d.PrimBlue;
                p.CameraProfileName = d.CameraProfileName;
                p.CameraProfileAmount = d.CameraProfileAmount;
                p.RawDecoderMode = d.RawDecoderMode;
                p.LibRawHighlightMode = d.LibRawHighlightMode;
                break;
            case "胶片 CLUT":
                p.ClutName = d.ClutName;
                p.ClutHighlightProtect = d.ClutHighlightProtect;
                p.FilmPrintPreset = d.FilmPrintPreset;
                p.FilmPrintStrength = d.FilmPrintStrength;
                p.FilmPrintLatitude = d.FilmPrintLatitude;
                p.FilmPrintDIR = d.FilmPrintDIR;
                p.FilmPrintPreFlash = d.FilmPrintPreFlash;
                p.FilmPrintWarmth = d.FilmPrintWarmth;
                break;
            case "变换与裁剪":
                p.Rotation = d.Rotation;
                p.Flipped = d.Flipped;
                p.PerspectiveAuto = d.PerspectiveAuto;
                p.UprightGuides.Clear();
                p.UprightConstrainCrop = d.UprightConstrainCrop;
                break;
            case "局部调整（蒙版）":
                p.Masks.Clear();
                break;
        }
        return p;
    }

    private static readonly EditParams DefaultParams = new();

    public static bool IsModified(string group, EditParams p)
    {
        static bool Diff(double a, double b) => Math.Abs(a - b) > 1e-6;
        var d = DefaultParams;
        return group switch
        {
            "白平衡" => Diff(p.Temperature, d.Temperature) || Diff(p.Tint, d.Tint) ||
                p.WhiteBalanceGains.Length != 3 ||
                Diff(p.WhiteBalanceGains[0], 1.0) || Diff(p.WhiteBalanceGains[1], 1.0) || Diff(p.WhiteBalanceGains[2], 1.0),
            "基本" => Diff(p.Exposure, d.Exposure) || Diff(p.Contrast, d.Contrast) ||
                Diff(p.ContrastPivot, d.ContrastPivot) || Diff(p.HighlightRolloff, d.HighlightRolloff) ||
                Diff(p.Highlights, d.Highlights) || Diff(p.Shadows, d.Shadows) ||
                Diff(p.Whites, d.Whites) || Diff(p.Blacks, d.Blacks),
            "质感与饱和度" => Diff(p.Texture, d.Texture) || Diff(p.Clarity, d.Clarity) ||
                Diff(p.Dehaze, d.Dehaze) || Diff(p.Vibrance, d.Vibrance) ||
                Diff(p.Saturation, d.Saturation) || p.HdrMode != d.HdrMode || Diff(p.HdrLimit, d.HdrLimit),
            "曲线" => !p.Curve.IsIdentity || !p.LumaCurve.IsIdentity ||
                !p.CurveR.IsIdentity || !p.CurveG.IsIdentity || !p.CurveB.IsIdentity || Diff(p.RefineSat, d.RefineSat),
            "颜色分级" => !p.GradeShadow.IsNeutral || !p.GradeMid.IsNeutral || !p.GradeHigh.IsNeutral ||
                Diff(p.GradeBlend, d.GradeBlend) || Diff(p.GradeBalance, d.GradeBalance),
            "HSL · 混色" => !p.Hsl.IsNeutral || p.PointColors.Count > 0,
            "黑白" => p.Mono != d.Mono || Diff(p.MonoRed, d.MonoRed) || Diff(p.MonoGreen, d.MonoGreen) || Diff(p.MonoBlue, d.MonoBlue),
            "细节" => Diff(p.Sharpen, d.Sharpen) || Diff(p.SharpenRadius, d.SharpenRadius) ||
                Diff(p.SharpenDetail, d.SharpenDetail) || Diff(p.SharpenMask, d.SharpenMask) ||
                Diff(p.Denoise, d.Denoise) || Diff(p.DenoiseColor, d.DenoiseColor) ||
                Diff(p.AiDenoise, d.AiDenoise) || Diff(p.AiDenoiseDetail, d.AiDenoiseDetail) ||
                p.SuperResolution != d.SuperResolution || Diff(p.Grain, d.Grain) ||
                Diff(p.GrainSize, d.GrainSize) || Diff(p.GrainRoughness, d.GrainRoughness) ||
                p.RetouchSpots.Count > 0,
            "污点修复" => p.RetouchSpots.Count > 0,
            "效果" => Diff(p.Vignette, d.Vignette) || Diff(p.VignetteStart, d.VignetteStart) ||
                Diff(p.Halation, d.Halation) || Diff(p.HalationThreshold, d.HalationThreshold) ||
                Diff(p.HalationRadius, d.HalationRadius),
            "焦外散景" => Diff(p.BokehAmount, d.BokehAmount) || Diff(p.BokehFocusDepth, d.BokehFocusDepth) ||
                Diff(p.BokehFocusRange, d.BokehFocusRange) || p.BokehBlades != d.BokehBlades ||
                Diff(p.BokehHighlightBoost, d.BokehHighlightBoost) || Diff(p.BokehCatEye, d.BokehCatEye) ||
                p.BokehAutoDepth != d.BokehAutoDepth,
            "镜头校正" => p.LensCorrection != null || p.RawEmbeddedLensCorrection != d.RawEmbeddedLensCorrection ||
                Diff(p.CaAmount, d.CaAmount) || Diff(p.PurpleFringe, d.PurpleFringe),
            "校准" => !p.PrimRed.IsNeutral || !p.PrimGreen.IsNeutral || !p.PrimBlue.IsNeutral ||
                Diff(p.CalibShadowTint, d.CalibShadowTint) ||
                !string.IsNullOrEmpty(p.CameraProfileName) || Diff(p.CameraProfileAmount, d.CameraProfileAmount) ||
                p.RawDecoderMode != d.RawDecoderMode || p.LibRawHighlightMode != d.LibRawHighlightMode,
            "胶片 CLUT" => !string.IsNullOrEmpty(p.ClutName) || Diff(p.ClutStrength, d.ClutStrength) ||
                p.ClutHighlightProtect != d.ClutHighlightProtect || p.FilmPrintPreset != d.FilmPrintPreset ||
                Diff(p.FilmPrintStrength, d.FilmPrintStrength) || Diff(p.FilmPrintLatitude, d.FilmPrintLatitude) ||
                Diff(p.FilmPrintDIR, d.FilmPrintDIR) || Diff(p.FilmPrintPreFlash, d.FilmPrintPreFlash) ||
                Diff(p.FilmPrintWarmth, d.FilmPrintWarmth),
            "变换与裁剪" => p.Rotation != d.Rotation || p.Flipped != d.Flipped ||
                Diff(p.Straighten, d.Straighten) || Diff(p.CropX, d.CropX) || Diff(p.CropY, d.CropY) ||
                Diff(p.CropW, d.CropW) || Diff(p.CropH, d.CropH) || p.PerspectiveAuto != d.PerspectiveAuto ||
                Diff(p.PerspectiveV, d.PerspectiveV) || Diff(p.PerspectiveH, d.PerspectiveH) ||
                p.UprightGuides.Count > 0 || p.UprightConstrainCrop != d.UprightConstrainCrop,
            "局部调整（蒙版）" => p.Masks.Count > 0,
            _ => !Reset(group, p).Equals(p)
        };
    }
}

public static class ParameterInputPolicy
{
    public static double? Parse(string raw, double min, double max)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var norm = raw.Trim().Replace(',', '.').Replace("°", "").Replace("EV", "", StringComparison.OrdinalIgnoreCase).Replace("px", "", StringComparison.OrdinalIgnoreCase).Trim();
        if (!double.TryParse(norm, NumberStyles.Float, CultureInfo.InvariantCulture, out var val) || !double.IsFinite(val))
            return null;
        return Math.Clamp(val, min, max);
    }

    public static double ToSliderPosition(double value, double min, double max, double response)
    {
        double span = max - min;
        if (span <= 0) return 0;
        if (Math.Abs(response - 1.0) < 1e-6) return Math.Clamp((value - min) / span, 0, 1);
        if (min < 0 && max > 0)
        {
            double maxAbs = Math.Max(Math.Abs(min), Math.Abs(max));
            double n = Math.Clamp(value / maxAbs, -1, 1);
            return ((n < 0 ? -1 : 1) * Math.Pow(Math.Abs(n), 1.0 / response) + 1.0) * 0.5;
        }
        return Math.Pow(Math.Clamp((value - min) / span, 0, 1), 1.0 / response);
    }

    public static double FromSliderPosition(double u, double min, double max, double response)
    {
        double uc = Math.Clamp(u, 0, 1);
        double span = max - min;
        if (Math.Abs(response - 1.0) < 1e-6) return min + uc * span;
        if (min < 0 && max > 0)
        {
            double maxAbs = Math.Max(Math.Abs(min), Math.Abs(max));
            double n = (uc - 0.5) * 2.0;
            return Math.Clamp((n < 0 ? -1 : 1) * Math.Pow(Math.Abs(n), response) * maxAbs, min, max);
        }
        return min + Math.Pow(uc, response) * span;
    }
}

[Flags]
public enum EditGroup
{
    None = 0,
    WhiteBalance = 1 << 0,
    Tone = 1 << 1,
    Color = 1 << 2,
    Detail = 1 << 3,
    Effects = 1 << 4,
    Lens = 1 << 5,
    Geometry = 1 << 6,
    Masks = 1 << 7,
    Defaults = WhiteBalance | Tone | Color | Detail | Effects | Lens
}

public static class EditGroupExtensions
{
    public static EditParams Apply(EditParams source, EditParams target, EditGroup groups)
    {
        var p = target.Clone();
        if (groups.HasFlag(EditGroup.WhiteBalance))
        {
            p.Temperature = source.Temperature;
            p.Tint = source.Tint;
            p.WhiteBalanceGains = (double[])source.WhiteBalanceGains.Clone();
        }
        if (groups.HasFlag(EditGroup.Tone))
        {
            p.Exposure = source.Exposure;
            p.Contrast = source.Contrast;
            p.ContrastPivot = source.ContrastPivot;
            p.HighlightRolloff = source.HighlightRolloff;
            p.Highlights = source.Highlights;
            p.Shadows = source.Shadows;
            p.Whites = source.Whites;
            p.Blacks = source.Blacks;
            p.Clarity = source.Clarity;
            p.Texture = source.Texture;
            p.Dehaze = source.Dehaze;
            p.HdrMode = source.HdrMode;
            p.HdrLimit = source.HdrLimit;
        }
        if (groups.HasFlag(EditGroup.Color))
        {
            p.Vibrance = source.Vibrance;
            p.Saturation = source.Saturation;
            p.Curve = source.Curve.Clone();
            p.LumaCurve = source.LumaCurve.Clone();
            p.CurveR = source.CurveR.Clone();
            p.CurveG = source.CurveG.Clone();
            p.CurveB = source.CurveB.Clone();
            p.RefineSat = source.RefineSat;
            p.Hsl = source.Hsl.Clone();
            p.PointColors = source.PointColors.Select(x => x.Clone()).ToList();
            p.GradeShadow = source.GradeShadow.Clone();
            p.GradeMid = source.GradeMid.Clone();
            p.GradeHigh = source.GradeHigh.Clone();
            p.GradeBlend = source.GradeBlend;
            p.GradeBalance = source.GradeBalance;
            p.Mono = source.Mono;
            p.MonoRed = source.MonoRed;
            p.MonoGreen = source.MonoGreen;
            p.MonoBlue = source.MonoBlue;
            p.PrimRed = source.PrimRed.Clone();
            p.PrimGreen = source.PrimGreen.Clone();
            p.PrimBlue = source.PrimBlue.Clone();
            p.CalibShadowTint = source.CalibShadowTint;
            p.CameraProfileName = source.CameraProfileName;
            p.CameraProfileAmount = source.CameraProfileAmount;
            p.RawDecoderMode = source.RawDecoderMode;
            p.LibRawHighlightMode = source.LibRawHighlightMode;
            p.ClutName = source.ClutName;
            p.ClutStrength = source.ClutStrength;
            p.ClutHighlightProtect = source.ClutHighlightProtect;
            p.FilmPrintPreset = source.FilmPrintPreset;
            p.FilmPrintStrength = source.FilmPrintStrength;
            p.FilmPrintLatitude = source.FilmPrintLatitude;
            p.FilmPrintDIR = source.FilmPrintDIR;
            p.FilmPrintPreFlash = source.FilmPrintPreFlash;
            p.FilmPrintWarmth = source.FilmPrintWarmth;
        }
        if (groups.HasFlag(EditGroup.Detail))
        {
            p.Sharpen = source.Sharpen;
            p.SharpenRadius = source.SharpenRadius;
            p.SharpenDetail = source.SharpenDetail;
            p.SharpenMask = source.SharpenMask;
            p.Denoise = source.Denoise;
            p.DenoiseColor = source.DenoiseColor;
            p.AiDenoise = source.AiDenoise;
            p.AiDenoiseDetail = source.AiDenoiseDetail;
            p.SuperResolution = source.SuperResolution;
            p.RetouchSpots = PhosJson.DeepClone(source.RetouchSpots);
        }
        if (groups.HasFlag(EditGroup.Effects))
        {
            p.Grain = source.Grain;
            p.GrainSize = source.GrainSize;
            p.GrainRoughness = source.GrainRoughness;
            p.Vignette = source.Vignette;
            p.VignetteStart = source.VignetteStart;
            p.Halation = source.Halation;
            p.HalationRadius = source.HalationRadius;
            p.HalationThreshold = source.HalationThreshold;
        }
        if (groups.HasFlag(EditGroup.Lens))
        {
            p.LensCorrection = source.LensCorrection is null ? null : PhosJson.DeepClone(source.LensCorrection);
            p.RawEmbeddedLensCorrection = source.RawEmbeddedLensCorrection;
            p.CaAmount = source.CaAmount;
            p.PurpleFringe = source.PurpleFringe;
        }
        if (groups.HasFlag(EditGroup.Geometry))
        {
            p.Rotation = source.Rotation;
            p.Flipped = source.Flipped;
            p.Straighten = source.Straighten;
            p.CropX = source.CropX;
            p.CropY = source.CropY;
            p.CropW = source.CropW;
            p.CropH = source.CropH;
            p.PerspectiveAuto = source.PerspectiveAuto;
            p.PerspectiveV = source.PerspectiveV;
            p.PerspectiveH = source.PerspectiveH;
            p.UprightGuides = source.UprightGuides.Select(g => g.Clone()).ToList();
            p.UprightConstrainCrop = source.UprightConstrainCrop;
        }
        if (groups.HasFlag(EditGroup.Masks))
        {
            p.Masks = source.Masks.Select(m =>
            {
                var copy = PhosJson.DeepClone(m);
                copy.Id = Guid.NewGuid();
                return copy;
            }).ToList();
            p.BokehAmount = source.BokehAmount;
            p.BokehFocusDepth = source.BokehFocusDepth;
            p.BokehFocusRange = source.BokehFocusRange;
            p.BokehBlades = source.BokehBlades;
            p.BokehHighlightBoost = source.BokehHighlightBoost;
            p.BokehCatEye = source.BokehCatEye;
            p.BokehAutoDepth = source.BokehAutoDepth;
        }
        return p;
    }
}

public sealed record BatchEditResult(List<string> Succeeded, List<string> Failures);

public static class BatchEditor
{
    public static BatchEditResult Apply(EditParams source, IEnumerable<string> photoPaths, EditGroup groups)
    {
        var ok = new List<string>();
        var fail = new List<string>();
        if (groups == EditGroup.None) return new BatchEditResult(ok, fail);

        foreach (var path in photoPaths)
        {
            var load = SidecarStore.Load(path);
            if (load.ReadFailed)
            {
                fail.Add($"{Path.GetFileName(path)}：{load.ErrorMessage}");
                continue;
            }
            var sc = load.Sidecar;
            sc.Snapshots.Add(new EditSnapshot { Name = "批量同步前", Params = sc.Params.Clone() });
            sc.Params = EditGroupExtensions.Apply(source, sc.Params, groups);
            if (SidecarStore.Save(path, sc, out var err))
                ok.Add(path);
            else
                fail.Add($"{Path.GetFileName(path)}：{err}");
        }
        return new BatchEditResult(ok, fail);
    }
}

public sealed record CropAspectPreset(string Id, string Label, double? Ratio);

public static class CropGeometryMath
{
    public static readonly CropAspectPreset[] Presets =
    [
        new("free", "自由", null),
        new("original", "原图", -1.0),
        new("1:1", "1:1", 1.0),
        new("4:3", "4:3", 4.0 / 3.0),
        new("3:2", "3:2", 3.0 / 2.0),
        new("16:9", "16:9", 16.0 / 9.0),
        new("5:4", "5:4", 5.0 / 4.0)
    ];

    public static (double Width, double Height) PreStraightenSize(int sourceW, int sourceH, int rotation)
    {
        int rot = ((rotation % 360) + 360) % 360;
        bool swap = rot == 90 || rot == 270;
        double w = Math.Max(1.0, swap ? sourceH : sourceW);
        double h = Math.Max(1.0, swap ? sourceW : sourceH);
        return (w, h);
    }

    /// <summary>Largest axis-aligned inscribed normalized crop rect (Y-up macOS convention) inside rotated image without black corners.</summary>
    public static (double X, double Y, double W, double H) InscribedCrop(
        double imageW, double imageH, double angleDeg, double? aspectRatio = null)
    {
        double w = Math.Max(1.0, imageW), h = Math.Max(1.0, imageH);
        double rad = Math.Abs(angleDeg) * Math.PI / 180.0;
        if (rad < 1e-5)
        {
            if (aspectRatio is { } ar && ar > 0.05)
                return CenteredAspectRect(w, h, ar, 1.0, 1.0);
            return (0.0, 0.0, 1.0, 1.0);
        }

        double s = Math.Sin(rad), c = Math.Cos(rad);
        double targetAspect = (aspectRatio is { } a && a > 0.05) ? a : (w / h);

        // Max half-extents of a rotated axis-aligned box with width/height = targetAspect inside [-w/2,w/2]x[-h/2,h/2]
        // |x*c + y*s| <= w/2  and  |x*s + y*c| <= h/2, with x = targetAspect * y
        double denomX = targetAspect * c + s;
        double denomY = targetAspect * s + c;
        double maxH = Math.Min(w / Math.Max(1e-6, denomX), h / Math.Max(1e-6, denomY));
        double maxW = maxH * targetAspect;

        // Post-rotation bounding box of image is (w*c + h*s, w*s + h*c), or in Phos's pre-crop normalized space (w, h)
        // Phos geometry_warp already scales by inscribed scale inside (w, h) OR crops inside (w, h).
        // When matching upstream Engine.inscribedCrop: normalized relative to rotated canvas (w, h).
        double nw = Math.Clamp(maxW / w, 0.05, 1.0);
        double nh = Math.Clamp(maxH / h, 0.05, 1.0);
        double nx = Math.Clamp(0.5 - nw * 0.5, 0.0, 1.0 - nw);
        double ny = Math.Clamp(0.5 - nh * 0.5, 0.0, 1.0 - nh);
        return (nx, ny, nw, nh);
    }

    public static (double X, double Y, double W, double H) CenteredAspectRect(
        double imageW, double imageH, double targetAspect, double boundW = 1.0, double boundH = 1.0)
    {
        double imgAspect = Math.Max(1e-4, imageW) / Math.Max(1e-4, imageH);
        double nw, nh;
        if (targetAspect >= imgAspect)
        {
            nw = boundW;
            nh = nw * (imgAspect / targetAspect);
            if (nh > boundH)
            {
                nh = boundH;
                nw = nh * (targetAspect / imgAspect);
            }
        }
        else
        {
            nh = boundH;
            nw = nh * (targetAspect / imgAspect);
            if (nw > boundW)
            {
                nw = boundW;
                nh = nw * (imgAspect / targetAspect);
            }
        }
        nw = Math.Clamp(nw, 0.05, 1.0);
        nh = Math.Clamp(nh, 0.05, 1.0);
        return (Math.Clamp(0.5 - nw * 0.5, 0.0, 1.0 - nw), Math.Clamp(0.5 - nh * 0.5, 0.0, 1.0 - nh), nw, nh);
    }

    public static bool IsAutoTrimCrop(double cropX, double cropY, double cropW, double cropH,
        double imageW, double imageH, double prevAngleDeg, double? aspectRatio = null)
    {
        if (Math.Abs(cropX) < 1e-3 && Math.Abs(cropY) < 1e-3 && Math.Abs(cropW - 1.0) < 1e-3 && Math.Abs(cropH - 1.0) < 1e-3)
            return true;
        var ins = InscribedCrop(imageW, imageH, prevAngleDeg, aspectRatio);
        return Math.Abs(cropX - ins.X) < 0.015 && Math.Abs(cropY - ins.Y) < 0.015 &&
               Math.Abs(cropW - ins.W) < 0.015 && Math.Abs(cropH - ins.H) < 0.015;
    }

    public static (double X, double Y, double W, double H) ConstrainCropRect(
        double x, double y, double w, double h, double imageW, double imageH, double angleDeg)
    {
        var ins = InscribedCrop(imageW, imageH, angleDeg, null);
        double minX = ins.X, maxX = ins.X + ins.W;
        double minY = ins.Y, maxY = ins.Y + ins.H;
        double nw = Math.Clamp(w, 0.05, Math.Max(0.05, ins.W));
        double nh = Math.Clamp(h, 0.05, Math.Max(0.05, ins.H));
        double nx = Math.Clamp(x, minX, Math.Max(minX, maxX - nw));
        double ny = Math.Clamp(y, minY, Math.Max(minY, maxY - nh));
        return (nx, ny, nw, nh);
    }
}

public static class CropHitTesting
{
    public static string? HitRole(double px, double py, double rx, double ry, double rw, double rh)
    {
        double rMinX = rx, rMaxX = rx + rw, rMinY = ry, rMaxY = ry + rh;
        if (px < rMinX - 18 || px > rMaxX + 18 || py < rMinY - 18 || py > rMaxY + 18)
            return "rotate";

        double left = Math.Abs(px - rMinX), right = Math.Abs(px - rMaxX);
        double top = Math.Abs(py - rMinY), bottom = Math.Abs(py - rMaxY);
        if (Math.Min(left, right) <= 22 && Math.Min(top, bottom) <= 22)
            return (top <= bottom ? "t" : "b") + (left <= right ? "l" : "r");

        var edges = new[] { ("l", left), ("r", right), ("t", top), ("b", bottom) };
        var best = edges.OrderBy(e => e.Item2).First();
        if (best.Item2 <= 16) return best.Item1;

        return px >= rMinX && px <= rMaxX && py >= rMinY && py <= rMaxY ? "move" : "rotate";
    }
}
