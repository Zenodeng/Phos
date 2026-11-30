using System.Globalization;
using System.Security;
using System.Text;
using System.Xml;
using System.Xml.Linq;

namespace Phos.Core.Models;

public sealed class XmpMetadata
{
    public int Rating { get; set; }
    public bool Picked { get; set; }
    public bool Rejected { get; set; }
    public ColorLabel ColorLabel { get; set; } = ColorLabel.None;
    public List<string> Keywords { get; set; } = new();
    public EditParams Params { get; set; } = new();
    public string Title { get; set; } = string.Empty;
    public bool HasEdits { get; set; }
}

public static class XmpSidecar
{
    private static readonly XNamespace RdfNs = "http://www.w3.org/1999/02/22-rdf-syntax-ns#";
    private static readonly XNamespace XNs = "adobe:ns:meta/";
    private static readonly XNamespace XmpNs = "http://ns.adobe.com/xap/1.0/";
    private static readonly XNamespace XmpDmNs = "http://ns.adobe.com/xmp/1.0/DynamicMedia/";
    private static readonly XNamespace DcNs = "http://purl.org/dc/elements/1.1/";
    private static readonly XNamespace CrsNs = "http://ns.adobe.com/camera-raw-settings/1.0/";

    public static string XmpPath(string photoPath) => Path.ChangeExtension(photoPath, ".xmp");

    public static XmpMetadata? Read(string photoPath)
    {
        var path = XmpPath(photoPath);
        if (!File.Exists(path))
        {
            var alt = photoPath + ".xmp";
            if (File.Exists(alt)) path = alt;
            else return null;
        }
        try
        {
            var info = new FileInfo(path);
            if (info.Length > 4 * 1024 * 1024) return null;
            var bytes = File.ReadAllBytes(path);
            return Parse(bytes);
        }
        catch
        {
            return null;
        }
    }

    public static Preset? ParsePreset(string filePath)
    {
        if (!File.Exists(filePath)) return null;
        try
        {
            var bytes = File.ReadAllBytes(filePath);
            var fallback = Path.GetFileNameWithoutExtension(filePath);
            return ParsePreset(bytes, string.IsNullOrWhiteSpace(fallback) ? "Preset" : fallback);
        }
        catch
        {
            return null;
        }
    }

    public static Preset? ParsePreset(ReadOnlySpan<byte> data, string fallbackName = "Preset")
    {
        var meta = Parse(data);
        if (meta is null) return null;
        var name = string.IsNullOrWhiteSpace(meta.Title) ? fallbackName : meta.Title;
        return new Preset
        {
            Id = Guid.NewGuid(),
            Name = string.IsNullOrWhiteSpace(name) ? "Preset" : name,
            Params = meta.Params,
            Builtin = false
        };
    }

    public static XmpMetadata? Parse(ReadOnlySpan<byte> data)
    {
        if (data.IsEmpty || data.Length > 4 * 1024 * 1024) return null;
        var text = Encoding.UTF8.GetString(data);
        if (text.Contains("<!ENTITY", StringComparison.OrdinalIgnoreCase) ||
            text.Contains("<!DOCTYPE", StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        try
        {
            var settings = new XmlReaderSettings
            {
                DtdProcessing = DtdProcessing.Prohibit,
                XmlResolver = null,
                IgnoreComments = true,
                IgnoreWhitespace = true
            };
            using var sr = new StringReader(text);
            using var reader = XmlReader.Create(sr, settings);
            var doc = XDocument.Load(reader);
            var desc = doc.Descendants(RdfNs + "Description").FirstOrDefault();
            if (desc is null) return null;

            var meta = new XmpMetadata();
            var p = meta.Params;

            static string? AttrOn(XElement el, XNamespace ns, string local) =>
                el.Attribute(ns + local)?.Value ?? el.Element(ns + local)?.Value;

            static double? NumOn(XElement el, XNamespace ns, string local) =>
                double.TryParse(AttrOn(el, ns, local), NumberStyles.Float, CultureInfo.InvariantCulture, out var v) && double.IsFinite(v) ? v : null;

            string? Attr(XNamespace ns, string local) => AttrOn(desc, ns, local);
            double? Num(XNamespace ns, string local) => NumOn(desc, ns, local);

            if (int.TryParse(Attr(XmpNs, "Rating"), NumberStyles.Integer, CultureInfo.InvariantCulture, out var rating))
            {
                if (rating < 0)
                {
                    meta.Rejected = true;
                    meta.Rating = 0;
                }
                else
                {
                    meta.Rating = Math.Clamp(rating, 0, 5);
                }
            }

            if (bool.TryParse(Attr(XmpDmNs, "good"), out var good))
                meta.Picked = good;

            meta.ColorLabel = ColorLabelExtensions.FromXmpLabel(Attr(XmpNs, "Label"));

            var subjects = desc.Elements(DcNs + "subject").Descendants(RdfNs + "li")
                .Select(e => e.Value.Trim()).Where(s => !string.IsNullOrEmpty(s)).Distinct().ToList();
            meta.Keywords = subjects;

            var title = desc.Elements(DcNs + "title").Descendants(RdfNs + "li").FirstOrDefault()?.Value?.Trim();
            if (!string.IsNullOrEmpty(title)) meta.Title = title;
            else if (desc.Elements(CrsNs + "Name").Descendants(RdfNs + "li").FirstOrDefault()?.Value?.Trim() is { Length: > 0 } crsLiTitle)
                meta.Title = crsLiTitle;
            else if (!string.IsNullOrEmpty(Attr(CrsNs, "Name"))) meta.Title = Attr(CrsNs, "Name")!;

            void SetDouble(double? v, Action<double> apply)
            {
                if (v is { } val)
                {
                    apply(val);
                    meta.HasEdits = true;
                }
            }

            if (Attr(CrsNs, "CameraProfile") is { Length: > 0 } camProf)
            {
                p.CameraProfileName = camProf.Trim();
                meta.HasEdits = true;
            }
            SetDouble(Num(CrsNs, "PerspectiveVertical"), v => p.PerspectiveV = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "PerspectiveHorizontal"), v => p.PerspectiveH = Math.Clamp(v, -100, 100));

            // Guided Upright segments (crs:UprightFourSegments0..3, LR Y-down -> Phos Y-up)
            var guides = new SortedDictionary<int, UprightGuide>();
            for (int i = 0; i < 4; i++)
            {
                var raw = Attr(CrsNs, $"UprightFourSegments{i}");
                if (string.IsNullOrWhiteSpace(raw)) continue;
                var parts = raw.Split(',', StringSplitOptions.TrimEntries);
                if (parts.Length == 4 &&
                    double.TryParse(parts[0], NumberStyles.Float, CultureInfo.InvariantCulture, out var x0) &&
                    double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out var y0) &&
                    double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out var x1) &&
                    double.TryParse(parts[3], NumberStyles.Float, CultureInfo.InvariantCulture, out var y1))
                {
                    guides[i] = new UprightGuide
                    {
                        X0 = Math.Clamp(x0, 0, 1),
                        Y0 = Math.Clamp(1.0 - y0, 0, 1),
                        X1 = Math.Clamp(x1, 0, 1),
                        Y1 = Math.Clamp(1.0 - y1, 0, 1)
                    };
                }
            }
            if (guides.Count >= 2)
            {
                p.UprightGuides = guides.Values.ToList();
                meta.HasEdits = true;
            }

            if (Num(CrsNs, "IncrementalTemperature") is double incTemp)
            {
                p.Temperature = Math.Clamp(incTemp, -100, 100);
                meta.HasEdits = true;
            }
            else if (Num(CrsNs, "Temperature") is double absTemp && absTemp is >= 2000 and <= 12000)
            {
                p.Temperature = Math.Clamp((6500.0 - absTemp) / 25.0, -100, 100);
                meta.HasEdits = true;
            }
            SetDouble(Num(CrsNs, "IncrementalTint") ?? Num(CrsNs, "Tint"), v => p.Tint = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Exposure2012") ?? Num(CrsNs, "Exposure"), v => p.Exposure = Math.Clamp(v, -5, 5));
            SetDouble(Num(CrsNs, "Contrast2012") ?? Num(CrsNs, "Contrast"), v => p.Contrast = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Highlights2012"), v => p.Highlights = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Shadows2012"), v => p.Shadows = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Whites2012"), v => p.Whites = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Blacks2012"), v => p.Blacks = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Texture"), v => p.Texture = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Clarity2012"), v => p.Clarity = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Dehaze"), v => p.Dehaze = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Vibrance"), v => p.Vibrance = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "Saturation"), v => p.Saturation = Math.Clamp(v, -100, 100));

            ToneCurve? ReadCurve(string elemName)
            {
                var el = desc.Element(CrsNs + elemName);
                if (el is null) return null;
                var pts = new List<double[]>();
                foreach (var li in el.Descendants(RdfNs + "li"))
                {
                    var parts = li.Value.Split(',');
                    if (parts.Length >= 2 &&
                        double.TryParse(parts[0].Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var x) &&
                        double.TryParse(parts[1].Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var y))
                    {
                        pts.Add(new[] { Math.Clamp(x / 255.0, 0.0, 1.0), Math.Clamp(y / 255.0, 0.0, 1.0) });
                    }
                }
                if (pts.Count >= 2)
                {
                    meta.HasEdits = true;
                    return new ToneCurve(pts);
                }
                return null;
            }

            p.Curve = ReadCurve("ToneCurvePV2012") ?? p.Curve;
            p.CurveR = ReadCurve("ToneCurvePV2012Red") ?? p.CurveR;
            p.CurveG = ReadCurve("ToneCurvePV2012Green") ?? p.CurveG;
            p.CurveB = ReadCurve("ToneCurvePV2012Blue") ?? p.CurveB;

            string[] bandNames = { "Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta" };
            for (int i = 0; i < 8; i++)
            {
                var b = bandNames[i];
                var cur = p.Hsl[i];
                SetDouble(Num(CrsNs, "HueAdjustment" + b), h => cur.Hue = Math.Clamp(h * 0.6, -60, 60));
                SetDouble(Num(CrsNs, "SaturationAdjustment" + b), s => cur.Sat = Math.Clamp(s, -100, 100));
                SetDouble(Num(CrsNs, "LuminanceAdjustment" + b), l => cur.Lum = Math.Clamp(l, -100, 100));
                p.Hsl[i] = cur;
            }

            SetDouble(Num(CrsNs, "ColorGradeShadowHue") ?? Num(CrsNs, "SplitToningShadowHue"), v => p.GradeShadow.Hue = Math.Clamp(v, 0, 360));
            SetDouble(Num(CrsNs, "ColorGradeShadowSat") ?? Num(CrsNs, "SplitToningShadowSaturation"), v => p.GradeShadow.Sat = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "ColorGradeShadowLum"), v => p.GradeShadow.Lum = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "ColorGradeMidtoneHue"), v => p.GradeMid.Hue = Math.Clamp(v, 0, 360));
            SetDouble(Num(CrsNs, "ColorGradeMidtoneSat"), v => p.GradeMid.Sat = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "ColorGradeMidtoneLum"), v => p.GradeMid.Lum = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "ColorGradeHighlightHue") ?? Num(CrsNs, "SplitToningHighlightHue"), v => p.GradeHigh.Hue = Math.Clamp(v, 0, 360));
            SetDouble(Num(CrsNs, "ColorGradeHighlightSat") ?? Num(CrsNs, "SplitToningHighlightSaturation"), v => p.GradeHigh.Sat = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "ColorGradeHighlightLum"), v => p.GradeHigh.Lum = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "ColorGradeBalance") ?? Num(CrsNs, "SplitToningBalance"), v => p.GradeBalance = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "ColorGradeBlending"), v => p.GradeBlend = Math.Clamp(v, 0, 100));

            if (bool.TryParse(Attr(CrsNs, "ConvertToGrayscale"), out var mono))
            {
                p.Mono = mono;
                if (mono) meta.HasEdits = true;
                if (Num(CrsNs, "GrayMixerRed") is double mr &&
                    Num(CrsNs, "GrayMixerGreen") is double mg &&
                    Num(CrsNs, "GrayMixerBlue") is double mb)
                {
                    double r = Math.Max(0, mr + 100) / 200.0;
                    double g = Math.Max(0, mg + 100) / 200.0;
                    double bl = Math.Max(0, mb + 100) / 200.0;
                    double sum = r + g + bl;
                    if (sum > 1e-4)
                    {
                        p.MonoRed = r / sum;
                        p.MonoGreen = g / sum;
                        p.MonoBlue = bl / sum;
                        meta.HasEdits = true;
                    }
                }
            }

            SetDouble(Num(CrsNs, "Sharpness"), sh => p.Sharpen = Math.Clamp(sh / 50.0, 0, 2));
            SetDouble(Num(CrsNs, "SharpenRadius"), v => p.SharpenRadius = Math.Clamp(v, 0.3, 3.0));
            SetDouble(Num(CrsNs, "SharpenDetail"), sd => p.SharpenDetail = Math.Clamp(sd / 100.0, 0, 1));
            SetDouble(Num(CrsNs, "SharpenEdgeMasking"), v => p.SharpenMask = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "LuminanceSmoothing"), v => p.Denoise = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "ColorNoiseReduction"), v => p.DenoiseColor = Math.Clamp(v, 0, 100));

            SetDouble(Num(CrsNs, "GrainAmount"), v => p.Grain = Math.Clamp(v, 0, 100));
            SetDouble(Num(CrsNs, "GrainSize"), gs => p.GrainSize = Math.Clamp(gs / 100.0, 0.0, 1.0));
            SetDouble(Num(CrsNs, "GrainFrequency") ?? Num(CrsNs, "GrainRoughness"), gr => p.GrainRoughness = Math.Clamp(gr / 100.0, 0.0, 1.0));

            SetDouble(Num(CrsNs, "PostCropVignetteAmount"), v => p.Vignette = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "PostCropVignetteMidpoint"), vm => p.VignetteStart = Math.Clamp(vm / 100.0, 0.0, 1.0));

            SetDouble(Num(CrsNs, "ShadowTint"), v => p.CalibShadowTint = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "RedHue"), rh => p.PrimRed.Hue = Math.Clamp(rh * 0.6, -60, 60));
            SetDouble(Num(CrsNs, "RedSaturation"), v => p.PrimRed.Sat = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "GreenHue"), gh => p.PrimGreen.Hue = Math.Clamp(gh * 0.6, -60, 60));
            SetDouble(Num(CrsNs, "GreenSaturation"), v => p.PrimGreen.Sat = Math.Clamp(v, -100, 100));
            SetDouble(Num(CrsNs, "BlueHue"), bh => p.PrimBlue.Hue = Math.Clamp(bh * 0.6, -60, 60));
            SetDouble(Num(CrsNs, "BlueSaturation"), v => p.PrimBlue.Sat = Math.Clamp(v, -100, 100));

            if (bool.TryParse(Attr(CrsNs, "HasCrop"), out var hasCrop) && hasCrop)
            {
                double top = Num(CrsNs, "CropTop") ?? 0.0;
                double left = Num(CrsNs, "CropLeft") ?? 0.0;
                double bottom = Num(CrsNs, "CropBottom") ?? 1.0;
                double right = Num(CrsNs, "CropRight") ?? 1.0;
                p.CropX = Math.Clamp(left, 0.0, 0.95);
                p.CropW = Math.Clamp(right - left, 0.05, 1.0 - p.CropX);
                p.CropY = Math.Clamp(1.0 - bottom, 0.0, 0.95);
                p.CropH = Math.Clamp(bottom - top, 0.05, 1.0 - p.CropY);
                if (Num(CrsNs, "CropAngle") is double ca) p.Straighten = Math.Clamp(-ca, -45, 45);
                meta.HasEdits = true;
            }

            // Lightroom / ACR MaskGroupBasedCorrections
            var maskGroups = desc.Element(CrsNs + "MaskGroupBasedCorrections")?.Element(RdfNs + "Seq");
            if (maskGroups is not null)
            {
                foreach (var li in maskGroups.Elements(RdfNs + "li"))
                {
                    var corrEl = li.Element(RdfNs + "Description") ?? li;
                    var mask = ParseMaskGroup(corrEl, AttrOn, NumOn);
                    if (mask is not null)
                    {
                        p.Masks.Add(mask);
                        meta.HasEdits = true;
                    }
                }
            }

            return meta;
        }
        catch
        {
            return null;
        }
    }

    private static Mask? ParseMaskGroup(
        XElement corrEl,
        Func<XElement, XNamespace, string, string?> attrOn,
        Func<XElement, XNamespace, string, double?> numOn)
    {
        var masksSeq = corrEl.Element(CrsNs + "CorrectionMasks")?.Element(RdfNs + "Seq");
        if (masksSeq is null) return null;

        var components = new List<MaskComponent>();
        foreach (var maskLi in masksSeq.Elements(RdfNs + "li"))
        {
            var mEl = maskLi.Element(RdfNs + "Description") ?? maskLi;
            var comp = ParseSingleMaskComponent(mEl, attrOn, numOn);
            if (comp is not null) components.Add(comp);
        }
        if (components.Count == 0) return null;

        var first = components[0];
        var mask = new Mask
        {
            Name = attrOn(corrEl, CrsNs, "CorrectionName") is { Length: > 0 } nm ? nm : first.Kind.Label(),
            Kind = first.Kind,
            Enabled = !string.Equals(attrOn(corrEl, CrsNs, "CorrectionActive"), "false", StringComparison.OrdinalIgnoreCase),
            Inverted = first.Inverted,
            X0 = first.X0,
            Y0 = first.Y0,
            X1 = first.X1,
            Y1 = first.Y1,
            Radius = first.Radius,
            RadiusX = first.RadiusX,
            RadiusY = first.RadiusY,
            RadialAngle = first.RadialAngle,
            Feather = first.Feather,
            GradientVersion = first.GradientVersion,
            Strokes = first.Strokes,
            SampleRGB = first.SampleRGB,
            Tolerance = first.Tolerance,
            LumLow = first.LumLow,
            LumHigh = first.LumHigh,
            LumSoft = first.LumSoft,
            Components = components.Skip(1).ToList()
        };

        var adj = mask.Adjust;
        if (numOn(corrEl, CrsNs, "LocalExposure2012") is double ex) adj.Exposure = Math.Clamp(ex * 4.0, -4, 4);
        if (numOn(corrEl, CrsNs, "LocalContrast2012") is double ct) adj.Contrast = Math.Clamp(ct * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalHighlights2012") is double hi) adj.Highlights = Math.Clamp(hi * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalShadows2012") is double sh) adj.Shadows = Math.Clamp(sh * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalWhites2012") is double wh) adj.Whites = Math.Clamp(wh * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalBlacks2012") is double bl) adj.Blacks = Math.Clamp(bl * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalTemperature") is double tp) adj.Temperature = Math.Clamp(tp * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalTint") is double tn) adj.Tint = Math.Clamp(tn * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalSaturation") is double sa) adj.Saturation = Math.Clamp(sa * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalTexture") is double tx) adj.Texture = Math.Clamp(tx * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalClarity2012") is double cl) adj.Clarity = Math.Clamp(cl * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalDehaze") is double dh) adj.Dehaze = Math.Clamp(dh * 100.0, -100, 100);
        if (numOn(corrEl, CrsNs, "LocalSharpness") is double sp) adj.Sharpen = Math.Clamp(sp * 100.0, 0, 100);
        if (numOn(corrEl, CrsNs, "LocalLuminanceNoise") is double dn) adj.Denoise = Math.Clamp(dn * 100.0, 0, 100);
        if (numOn(corrEl, CrsNs, "LocalHue") is double hu) adj.HueShift = Math.Clamp(hu * 180.0, -180, 180);

        return mask;
    }

    private static MaskComponent? ParseSingleMaskComponent(
        XElement el,
        Func<XElement, XNamespace, string, string?> attrOn,
        Func<XElement, XNamespace, string, double?> numOn)
    {
        var what = attrOn(el, CrsNs, "What");
        if (string.IsNullOrEmpty(what) || !what.StartsWith("Mask/", StringComparison.Ordinal)) return null;

        int blendMode = int.TryParse(attrOn(el, CrsNs, "MaskBlendMode"), out var bm) ? bm : 0;
        var comp = new MaskComponent
        {
            Op = blendMode == 1 ? MaskBoolOp.Subtract : blendMode == 2 ? MaskBoolOp.Intersect : MaskBoolOp.Add,
            Enabled = !string.Equals(attrOn(el, CrsNs, "MaskActive"), "false", StringComparison.OrdinalIgnoreCase),
            Inverted = string.Equals(attrOn(el, CrsNs, "MaskInverted"), "true", StringComparison.OrdinalIgnoreCase)
        };

        switch (what)
        {
            case "Mask/Gradient":
            {
                if (numOn(el, CrsNs, "FullX") is not double fx || numOn(el, CrsNs, "FullY") is not double fy ||
                    numOn(el, CrsNs, "ZeroX") is not double zx || numOn(el, CrsNs, "ZeroY") is not double zy)
                    return null;
                comp.Kind = MaskKind.Linear;
                comp.X0 = fx; comp.Y0 = 1.0 - fy;
                comp.X1 = zx; comp.Y1 = 1.0 - zy;
                comp.GradientVersion = 2;
                return comp;
            }
            case "Mask/CircularGradient":
            {
                if (numOn(el, CrsNs, "Left") is not double l || numOn(el, CrsNs, "Right") is not double r ||
                    numOn(el, CrsNs, "Top") is not double t || numOn(el, CrsNs, "Bottom") is not double b)
                    return null;
                comp.Kind = MaskKind.Radial;
                comp.X0 = (l + r) * 0.5;
                comp.Y0 = 1.0 - (t + b) * 0.5;
                comp.RadiusX = Math.Max(0.01, Math.Abs(r - l) * 0.5);
                comp.RadiusY = Math.Max(0.01, Math.Abs(b - t) * 0.5);
                comp.Radius = (comp.RadiusX.Value + comp.RadiusY.Value) * 0.5;
                comp.RadialAngle = -(numOn(el, CrsNs, "Angle") ?? 0.0);
                double fv = numOn(el, CrsNs, "Feather") ?? 50.0;
                comp.Feather = Math.Clamp(fv > 1.0 ? fv / 100.0 : fv, 0, 1);
                comp.GradientVersion = 1;
                if (string.Equals(attrOn(el, CrsNs, "Flipped"), "false", StringComparison.OrdinalIgnoreCase))
                    comp.Inverted = !comp.Inverted;
                return comp;
            }
            case "Mask/RangeMask":
            {
                int typ = int.TryParse(attrOn(el, CrsNs, "Type"), out var tv) ? tv : 0;
                if (typ == 2)
                {
                    comp.Kind = MaskKind.LuminanceRange;
                    var vals = (attrOn(el, CrsNs, "LumRange") ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries)
                        .Select(s => double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? (double?)d : null)
                        .Where(d => d.HasValue).Select(d => d!.Value).ToArray();
                    if (vals.Length >= 4)
                    {
                        comp.LumLow = Math.Clamp(vals[1], 0, 1);
                        comp.LumHigh = Math.Clamp(vals[2], comp.LumLow, 1);
                        comp.LumSoft = Math.Clamp(Math.Max(vals[1] - vals[0], vals[3] - vals[2]), 0.01, 0.5);
                    }
                    return comp;
                }
                else
                {
                    comp.Kind = MaskKind.ColorRange;
                    double amt = numOn(el, CrsNs, "ColorAmount") ?? 50.0;
                    comp.Tolerance = Math.Clamp(amt / 100.0 * 0.6, 0.02, 0.8);
                    var rgb = (attrOn(el, CrsNs, "SampleRGB") ?? "").Split(' ', StringSplitOptions.RemoveEmptyEntries)
                        .Select(s => double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out var d) ? (double?)d : null)
                        .Where(d => d.HasValue).Select(d => d!.Value).ToArray();
                    if (rgb.Length >= 3) comp.SampleRGB = [rgb[0], rgb[1], rgb[2]];
                    return comp;
                }
            }
            case "Mask/Paint":
            {
                comp.Kind = MaskKind.Brush;
                double rad = Math.Clamp(numOn(el, CrsNs, "Radius") ?? 0.05, 0.005, 0.35);
                double fth = Math.Clamp(numOn(el, CrsNs, "Feather") ?? 0.5, 0, 1);
                var dabs = el.Element(CrsNs + "Dabs")?.Descendants(RdfNs + "li").ToList();
                if (dabs is { Count: > 0 })
                {
                    var pts = new List<double[]>();
                    foreach (var dab in dabs)
                    {
                        var parts = dab.Value.Split(' ', StringSplitOptions.RemoveEmptyEntries);
                        if (parts.Length >= 3 &&
                            double.TryParse(parts[1], NumberStyles.Float, CultureInfo.InvariantCulture, out var x) &&
                            double.TryParse(parts[2], NumberStyles.Float, CultureInfo.InvariantCulture, out var y))
                        {
                            pts.Add([Math.Clamp(x, 0, 1), Math.Clamp(1.0 - y, 0, 1)]);
                        }
                    }
                    if (pts.Count > 0)
                        comp.Strokes.Add(new Stroke { Pts = pts, Radius = rad, Feather = fth });
                }
                return comp;
            }
            case "Mask/Image":
            {
                int sub = int.TryParse(attrOn(el, CrsNs, "MaskSubType"), out var sv) ? sv : 1;
                int cat = int.TryParse(attrOn(el, CrsNs, "MaskSubCategoryID"), out var cv) ? cv : 0;
                comp.Kind = sub switch
                {
                    2 => MaskKind.Sky,
                    4 => MaskKind.Background,
                    3 => cat switch
                    {
                        2 => MaskKind.FaceSkin,
                        3 => MaskKind.BodySkin,
                        4 => MaskKind.Eyebrows,
                        5 or 6 => MaskKind.Eyes,
                        7 => MaskKind.Lips,
                        8 => MaskKind.Teeth,
                        9 => MaskKind.Hair,
                        10 => MaskKind.Clothes,
                        _ => MaskKind.Person
                    },
                    _ => MaskKind.Subject
                };
                return comp;
            }
            default:
                return null;
        }
    }

    public static string Serialize(XmpMetadata meta)
    {
        var p = meta.Params;
        static string F(double v) => v.ToString("0.####", CultureInfo.InvariantCulture);

        int ratingVal = meta.Rejected ? -1 : Math.Clamp(meta.Rating, 0, 5);
        double cropTop = Math.Clamp(1.0 - (p.CropY + p.CropH), 0.0, 1.0);
        double cropBottom = Math.Clamp(1.0 - p.CropY, 0.0, 1.0);
        double cropLeft = Math.Clamp(p.CropX, 0.0, 1.0);
        double cropRight = Math.Clamp(p.CropX + p.CropW, 0.0, 1.0);
        bool hasCrop = cropLeft > 0.001 || cropRight < 0.999 || cropTop > 0.001 || cropBottom < 0.999 || Math.Abs(p.Straighten) > 0.01;

        var desc = new XElement(RdfNs + "Description",
            new XAttribute(RdfNs + "about", ""),
            new XAttribute(XNamespace.Xmlns + "xmp", XmpNs.NamespaceName),
            new XAttribute(XNamespace.Xmlns + "xmpDM", XmpDmNs.NamespaceName),
            new XAttribute(XNamespace.Xmlns + "dc", DcNs.NamespaceName),
            new XAttribute(XNamespace.Xmlns + "crs", CrsNs.NamespaceName),
            new XAttribute(XmpNs + "CreatorTool", "Phos"),
            new XAttribute(XmpNs + "Rating", ratingVal),
            new XAttribute(XmpDmNs + "good", meta.Picked ? "True" : "False"),
            new XAttribute(CrsNs + "Version", "16.0"),
            new XAttribute(CrsNs + "ProcessVersion", "11.0"),
            new XAttribute(CrsNs + "IncrementalTemperature", F(p.Temperature)),
            new XAttribute(CrsNs + "IncrementalTint", F(p.Tint)),
            new XAttribute(CrsNs + "Temperature", ((int)Math.Round(6500 - p.Temperature * 25)).ToString(CultureInfo.InvariantCulture)),
            new XAttribute(CrsNs + "Tint", F(p.Tint)),
            new XAttribute(CrsNs + "Exposure2012", F(p.Exposure)),
            new XAttribute(CrsNs + "Contrast2012", F(p.Contrast)),
            new XAttribute(CrsNs + "Highlights2012", F(p.Highlights)),
            new XAttribute(CrsNs + "Shadows2012", F(p.Shadows)),
            new XAttribute(CrsNs + "Whites2012", F(p.Whites)),
            new XAttribute(CrsNs + "Blacks2012", F(p.Blacks)),
            new XAttribute(CrsNs + "Texture", F(p.Texture)),
            new XAttribute(CrsNs + "Clarity2012", F(p.Clarity)),
            new XAttribute(CrsNs + "Dehaze", F(p.Dehaze)),
            new XAttribute(CrsNs + "Vibrance", F(p.Vibrance)),
            new XAttribute(CrsNs + "Saturation", F(p.Saturation)),
            new XAttribute(CrsNs + "ConvertToGrayscale", p.Mono ? "True" : "False"),
            new XAttribute(CrsNs + "GrayMixerRed", F(p.MonoRed * 200.0 - 100.0)),
            new XAttribute(CrsNs + "GrayMixerGreen", F(p.MonoGreen * 200.0 - 100.0)),
            new XAttribute(CrsNs + "GrayMixerBlue", F(p.MonoBlue * 200.0 - 100.0)),
            new XAttribute(CrsNs + "Sharpness", F(p.Sharpen * 50.0)),
            new XAttribute(CrsNs + "SharpenRadius", F(p.SharpenRadius)),
            new XAttribute(CrsNs + "SharpenDetail", F(p.SharpenDetail * 100.0)),
            new XAttribute(CrsNs + "SharpenEdgeMasking", F(p.SharpenMask)),
            new XAttribute(CrsNs + "LuminanceSmoothing", F(p.Denoise)),
            new XAttribute(CrsNs + "ColorNoiseReduction", F(p.DenoiseColor)),
            new XAttribute(CrsNs + "GrainAmount", F(p.Grain)),
            new XAttribute(CrsNs + "GrainSize", F(p.GrainSize * 100.0)),
            new XAttribute(CrsNs + "GrainFrequency", F(p.GrainRoughness * 100.0)),
            new XAttribute(CrsNs + "PostCropVignetteAmount", F(p.Vignette)),
            new XAttribute(CrsNs + "PostCropVignetteMidpoint", F(p.VignetteStart * 100.0)),
            new XAttribute(CrsNs + "ShadowTint", F(p.CalibShadowTint)),
            new XAttribute(CrsNs + "RedHue", F(p.PrimRed.Hue / 0.6)),
            new XAttribute(CrsNs + "RedSaturation", F(p.PrimRed.Sat)),
            new XAttribute(CrsNs + "GreenHue", F(p.PrimGreen.Hue / 0.6)),
            new XAttribute(CrsNs + "GreenSaturation", F(p.PrimGreen.Sat)),
            new XAttribute(CrsNs + "BlueHue", F(p.PrimBlue.Hue / 0.6)),
            new XAttribute(CrsNs + "BlueSaturation", F(p.PrimBlue.Sat)),
            new XAttribute(CrsNs + "ColorGradeShadowHue", F(p.GradeShadow.Hue)),
            new XAttribute(CrsNs + "ColorGradeShadowSat", F(p.GradeShadow.Sat)),
            new XAttribute(CrsNs + "ColorGradeShadowLum", F(p.GradeShadow.Lum)),
            new XAttribute(CrsNs + "ColorGradeMidtoneHue", F(p.GradeMid.Hue)),
            new XAttribute(CrsNs + "ColorGradeMidtoneSat", F(p.GradeMid.Sat)),
            new XAttribute(CrsNs + "ColorGradeMidtoneLum", F(p.GradeMid.Lum)),
            new XAttribute(CrsNs + "ColorGradeHighlightHue", F(p.GradeHigh.Hue)),
            new XAttribute(CrsNs + "ColorGradeHighlightSat", F(p.GradeHigh.Sat)),
            new XAttribute(CrsNs + "ColorGradeHighlightLum", F(p.GradeHigh.Lum)),
            new XAttribute(CrsNs + "ColorGradeBalance", F(p.GradeBalance)),
            new XAttribute(CrsNs + "ColorGradeBlending", F(p.GradeBlend)),
            new XAttribute(CrsNs + "HasCrop", hasCrop ? "True" : "False"),
            new XAttribute(CrsNs + "HasSettings", "True")
        );

        if (meta.ColorLabel != ColorLabel.None)
            desc.SetAttributeValue(XmpNs + "Label", meta.ColorLabel.XmpLabelName());

        if (!string.IsNullOrEmpty(p.CameraProfileName))
            desc.SetAttributeValue(CrsNs + "CameraProfile", p.CameraProfileName);

        if (Math.Abs(p.PerspectiveV) > 1e-4)
            desc.SetAttributeValue(CrsNs + "PerspectiveVertical", F(p.PerspectiveV));
        if (Math.Abs(p.PerspectiveH) > 1e-4)
            desc.SetAttributeValue(CrsNs + "PerspectiveHorizontal", F(p.PerspectiveH));
        if (p.UprightGuides.Count >= 2)
        {
            int count = Math.Min(p.UprightGuides.Count, 4);
            desc.SetAttributeValue(CrsNs + "PerspectiveUpright", "5");
            desc.SetAttributeValue(CrsNs + "UprightFourSegmentsCount", count.ToString(CultureInfo.InvariantCulture));
            for (int i = 0; i < count; i++)
            {
                var g = p.UprightGuides[i];
                string seg = string.Format(CultureInfo.InvariantCulture, "{0:F6},{1:F6},{2:F6},{3:F6}",
                    g.X0, 1.0 - g.Y0, g.X1, 1.0 - g.Y1);
                desc.SetAttributeValue(CrsNs + $"UprightFourSegments{i}", seg);
            }
        }

        if (hasCrop)
        {
            desc.SetAttributeValue(CrsNs + "CropTop", F(cropTop));
            desc.SetAttributeValue(CrsNs + "CropLeft", F(cropLeft));
            desc.SetAttributeValue(CrsNs + "CropBottom", F(cropBottom));
            desc.SetAttributeValue(CrsNs + "CropRight", F(cropRight));
            desc.SetAttributeValue(CrsNs + "CropAngle", F(-p.Straighten));
        }

        string[] bandNames = { "Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta" };
        for (int i = 0; i < 8; i++)
        {
            var b = bandNames[i];
            var cur = p.Hsl[i];
            desc.SetAttributeValue(CrsNs + ("HueAdjustment" + b), F(cur.Hue / 0.6));
            desc.SetAttributeValue(CrsNs + ("SaturationAdjustment" + b), F(cur.Sat));
            desc.SetAttributeValue(CrsNs + ("LuminanceAdjustment" + b), F(cur.Lum));
        }

        XElement CurveSeq(string name, ToneCurve c) =>
            new(CrsNs + name,
                new XElement(RdfNs + "Seq",
                    c.Points.Select(pt => new XElement(RdfNs + "li",
                        $"{Math.Round(pt[0] * 255.0)}, {Math.Round(pt[1] * 255.0)}"))));

        desc.Add(CurveSeq("ToneCurvePV2012", p.Curve));
        desc.Add(CurveSeq("ToneCurvePV2012Red", p.CurveR));
        desc.Add(CurveSeq("ToneCurvePV2012Green", p.CurveG));
        desc.Add(CurveSeq("ToneCurvePV2012Blue", p.CurveB));

        if (meta.Keywords.Count > 0)
        {
            desc.Add(new XElement(DcNs + "subject",
                new XElement(RdfNs + "Bag",
                    meta.Keywords.Select(k => new XElement(RdfNs + "li", k)))));
        }

        var masksElem = SerializeMasks(p.Masks, F);
        if (masksElem is not null) desc.Add(masksElem);

        var doc = new XDocument(
            new XElement(XNs + "xmpmeta",
                new XAttribute(XNamespace.Xmlns + "x", XNs.NamespaceName),
                new XElement(RdfNs + "RDF",
                    new XAttribute(XNamespace.Xmlns + "rdf", RdfNs.NamespaceName),
                    desc)));

        return doc.ToString(SaveOptions.None);
    }

    private static XElement? SerializeMasks(List<Mask> masks, Func<double, string> f)
    {
        var exportable = masks.Where(m => m.Kind != MaskKind.Depth).ToList();
        if (exportable.Count == 0) return null;

        var groupItems = new List<XElement>();
        foreach (var m in exportable)
        {
            var corrDesc = new XElement(RdfNs + "Description",
                new XAttribute(CrsNs + "What", "Correction"),
                new XAttribute(CrsNs + "CorrectionAmount", "1"),
                new XAttribute(CrsNs + "CorrectionActive", m.Enabled ? "true" : "false"),
                new XAttribute(CrsNs + "CorrectionName", string.IsNullOrEmpty(m.Name) ? m.Kind.Label() : m.Name),
                new XAttribute(CrsNs + "CorrectionSyncID", m.Id.ToString("N")));

            var a = m.Adjust;
            if (Math.Abs(a.Exposure) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalExposure2012", f(a.Exposure / 4.0));
            if (Math.Abs(a.Contrast) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalContrast2012", f(a.Contrast / 100.0));
            if (Math.Abs(a.Highlights) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalHighlights2012", f(a.Highlights / 100.0));
            if (Math.Abs(a.Shadows) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalShadows2012", f(a.Shadows / 100.0));
            if (Math.Abs(a.Whites) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalWhites2012", f(a.Whites / 100.0));
            if (Math.Abs(a.Blacks) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalBlacks2012", f(a.Blacks / 100.0));
            if (Math.Abs(a.Temperature) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalTemperature", f(a.Temperature / 100.0));
            if (Math.Abs(a.Tint) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalTint", f(a.Tint / 100.0));
            if (Math.Abs(a.Saturation) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalSaturation", f(a.Saturation / 100.0));
            if (Math.Abs(a.Texture) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalTexture", f(a.Texture / 100.0));
            if (Math.Abs(a.Clarity) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalClarity2012", f(a.Clarity / 100.0));
            if (Math.Abs(a.Dehaze) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalDehaze", f(a.Dehaze / 100.0));
            if (Math.Abs(a.Sharpen) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalSharpness", f(a.Sharpen / 100.0));
            if (Math.Abs(a.Denoise) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalLuminanceNoise", f(a.Denoise / 100.0));
            if (Math.Abs(a.HueShift) > 1e-4) corrDesc.SetAttributeValue(CrsNs + "LocalHue", f(a.HueShift / 180.0));

            var subElems = new List<XElement>();
            var primary = SerializeSingleMaskComponent(
                m.Kind, true, m.Inverted, MaskBoolOp.Add,
                m.X0, m.Y0, m.X1, m.Y1, m.Radius, m.RadiusX, m.RadiusY, m.RadialAngle, m.Feather,
                m.Strokes, m.SampleRGB, m.Tolerance, m.LumLow, m.LumHigh, m.LumSoft, f);
            if (primary is not null) subElems.Add(primary);

            foreach (var c in m.Components)
            {
                var ce = SerializeSingleMaskComponent(
                    c.Kind, c.Enabled, c.Inverted, c.Op,
                    c.X0, c.Y0, c.X1, c.Y1, c.Radius, c.RadiusX, c.RadiusY, c.RadialAngle, c.Feather,
                    c.Strokes, c.SampleRGB, c.Tolerance, c.LumLow, c.LumHigh, c.LumSoft, f);
                if (ce is not null) subElems.Add(ce);
            }
            if (subElems.Count == 0) continue;

            corrDesc.Add(new XElement(CrsNs + "CorrectionMasks", new XElement(RdfNs + "Seq", subElems)));
            groupItems.Add(new XElement(RdfNs + "li", corrDesc));
        }

        if (groupItems.Count == 0) return null;
        return new XElement(CrsNs + "MaskGroupBasedCorrections", new XElement(RdfNs + "Seq", groupItems));
    }

    private static XElement? SerializeSingleMaskComponent(
        MaskKind kind, bool enabled, bool inverted, MaskBoolOp op,
        double x0, double y0, double x1, double y1,
        double radius, double? radiusX, double? radiusY, double radialAngle, double feather,
        List<Stroke> strokes, double[] sampleRgb, double tolerance,
        double lumLow, double lumHigh, double lumSoft, Func<double, string> f)
    {
        int blendMode = op == MaskBoolOp.Subtract ? 1 : op == MaskBoolOp.Intersect ? 2 : 0;
        var baseAttrs = new object[]
        {
            new XAttribute(CrsNs + "MaskActive", enabled ? "true" : "false"),
            new XAttribute(CrsNs + "MaskBlendMode", blendMode.ToString(CultureInfo.InvariantCulture)),
            new XAttribute(CrsNs + "MaskInverted", inverted ? "true" : "false"),
            new XAttribute(CrsNs + "MaskValue", "1")
        };

        switch (kind)
        {
            case MaskKind.Linear:
                return new XElement(RdfNs + "li",
                    new XAttribute(CrsNs + "What", "Mask/Gradient"),
                    baseAttrs,
                    new XAttribute(CrsNs + "FullX", f(x0)),
                    new XAttribute(CrsNs + "FullY", f(1.0 - y0)),
                    new XAttribute(CrsNs + "ZeroX", f(x1)),
                    new XAttribute(CrsNs + "ZeroY", f(1.0 - y1)));
            case MaskKind.Radial:
            {
                double rx = radiusX ?? radius;
                double ry = radiusY ?? radius;
                double cyLr = 1.0 - y0;
                return new XElement(RdfNs + "li",
                    new XAttribute(CrsNs + "What", "Mask/CircularGradient"),
                    baseAttrs,
                    new XAttribute(CrsNs + "Left", f(x0 - rx)),
                    new XAttribute(CrsNs + "Top", f(cyLr - ry)),
                    new XAttribute(CrsNs + "Right", f(x0 + rx)),
                    new XAttribute(CrsNs + "Bottom", f(cyLr + ry)),
                    new XAttribute(CrsNs + "Angle", f(-radialAngle)),
                    new XAttribute(CrsNs + "Feather", ((int)Math.Round(Math.Clamp(feather, 0, 1) * 100)).ToString(CultureInfo.InvariantCulture)),
                    new XAttribute(CrsNs + "Flipped", "true"));
            }
            case MaskKind.LuminanceRange:
            {
                double lo = Math.Clamp(lumLow, 0, 1);
                double hi = Math.Clamp(lumHigh, lo, 1);
                double sLo = Math.Max(0, lo - lumSoft);
                double sHi = Math.Min(1, hi + lumSoft);
                return new XElement(RdfNs + "li",
                    new XAttribute(CrsNs + "What", "Mask/RangeMask"),
                    baseAttrs,
                    new XAttribute(CrsNs + "Type", "2"),
                    new XAttribute(CrsNs + "LumRange", $"{f(sLo)} {f(lo)} {f(hi)} {f(sHi)}"),
                    new XAttribute(CrsNs + "LuminanceDepthSampleInfo", "0 0.5 0.5"));
            }
            case MaskKind.ColorRange:
            {
                double r = sampleRgb.Length >= 3 ? sampleRgb[0] : 0.5;
                double g = sampleRgb.Length >= 3 ? sampleRgb[1] : 0.5;
                double b = sampleRgb.Length >= 3 ? sampleRgb[2] : 0.5;
                int amt = (int)Math.Round(Math.Clamp(tolerance / 0.6, 0, 1) * 100);
                return new XElement(RdfNs + "li",
                    new XAttribute(CrsNs + "What", "Mask/RangeMask"),
                    baseAttrs,
                    new XAttribute(CrsNs + "Type", "1"),
                    new XAttribute(CrsNs + "ColorAmount", amt.ToString(CultureInfo.InvariantCulture)),
                    new XAttribute(CrsNs + "SampleRGB", $"{f(r)} {f(g)} {f(b)}"));
            }
            case MaskKind.Brush:
            {
                if (strokes.Count == 0) return null;
                var st = strokes[0];
                var dabs = strokes.SelectMany(s => s.Pts.Take(250))
                    .Take(600)
                    .Select(pt => new XElement(RdfNs + "li", $"d {f(pt[0])} {f(1.0 - pt[1])}"))
                    .ToList();
                var d = new XElement(RdfNs + "Description",
                    new XAttribute(CrsNs + "What", "Mask/Paint"),
                    baseAttrs,
                    new XAttribute(CrsNs + "Radius", f(st.Radius)),
                    new XAttribute(CrsNs + "Feather", f(st.Feather)),
                    new XAttribute(CrsNs + "Flow", "1"),
                    new XElement(CrsNs + "Dabs", new XElement(RdfNs + "Seq", dabs)));
                return new XElement(RdfNs + "li", d);
            }
            case MaskKind.Depth:
                return null;
            default:
            {
                (int subType, int? subCat) = kind switch
                {
                    MaskKind.Subject or MaskKind.Foreground => (1, (int?)null),
                    MaskKind.Sky => (2, null),
                    MaskKind.Background => (4, null),
                    MaskKind.Person => (3, 1),
                    MaskKind.FaceSkin => (3, 2),
                    MaskKind.BodySkin => (3, 3),
                    MaskKind.Eyebrows => (3, 4),
                    MaskKind.Eyes => (3, 5),
                    MaskKind.Lips => (3, 7),
                    MaskKind.Teeth => (3, 8),
                    MaskKind.Hair => (3, 9),
                    MaskKind.Clothes => (3, 10),
                    _ => (1, null)
                };
                var li = new XElement(RdfNs + "li",
                    new XAttribute(CrsNs + "What", "Mask/Image"),
                    baseAttrs,
                    new XAttribute(CrsNs + "MaskSubType", subType.ToString(CultureInfo.InvariantCulture)));
                if (subCat is { } c)
                    li.SetAttributeValue(CrsNs + "MaskSubCategoryID", c.ToString(CultureInfo.InvariantCulture));
                return li;
            }
        }
    }

    public static bool Write(string photoPath, XmpMetadata meta, out string? error)
    {
        error = null;
        string? tmp = null;
        try
        {
            var path = XmpPath(photoPath);
            tmp = path + ".tmp." + Guid.NewGuid().ToString("N");
            File.WriteAllText(tmp, Serialize(meta), new UTF8Encoding(false));
            File.Move(tmp, path, overwrite: true);
            tmp = null;
            return true;
        }
        catch (Exception ex)
        {
            if (tmp != null) { try { if (File.Exists(tmp)) File.Delete(tmp); } catch { } }
            error = ex.Message;
            return false;
        }
    }
}
