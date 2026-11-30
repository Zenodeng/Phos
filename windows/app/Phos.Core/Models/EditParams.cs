using System.Text.Json;
using System.Text.Json.Serialization;

namespace Phos.Core.Models;

public static class PhosJson
{
    internal static readonly DateTimeOffset AppleReferenceDate = new(2001, 1, 1, 0, 0, 0, TimeSpan.Zero);
    internal static double NowAppleDate() => (DateTimeOffset.UtcNow - AppleReferenceDate).TotalSeconds;

    public static readonly JsonSerializerOptions SerializerOptions = CreateOptions(indented: false);
    public static readonly JsonSerializerOptions PrettyOptions = CreateOptions(indented: true);

    private static JsonSerializerOptions CreateOptions(bool indented)
    {
        var opts = new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
            PropertyNameCaseInsensitive = true,
            WriteIndented = indented,
            AllowTrailingCommas = true,
            ReadCommentHandling = JsonCommentHandling.Skip,
            DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull
        };
        opts.Converters.Add(new FilmPrintPresetJsonConverter());
        opts.Converters.Add(new RawDecoderModeJsonConverter());
        opts.Converters.Add(new JsonStringEnumConverter(JsonNamingPolicy.CamelCase));
        opts.Converters.Add(new ToneCurveJsonConverter());
        return opts;
    }

    public static T DeepClone<T>(T value)
    {
        var json = JsonSerializer.Serialize(value, SerializerOptions);
        return JsonSerializer.Deserialize<T>(json, SerializerOptions)!;
    }

    public static bool JsonEquals<T>(T a, T b)
    {
        return JsonSerializer.Serialize(a, SerializerOptions) == JsonSerializer.Serialize(b, SerializerOptions);
    }
}

public sealed class ToneCurveJsonConverter : JsonConverter<ToneCurve>
{
    public override ToneCurve Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        var curve = new ToneCurve();
        if (reader.TokenType != JsonTokenType.StartObject)
        {
            reader.Skip();
            return curve;
        }

        List<double[]>? parsedPoints = null;
        double[]? legacyYs = null;

        while (reader.Read() && reader.TokenType != JsonTokenType.EndObject)
        {
            if (reader.TokenType != JsonTokenType.PropertyName) continue;
            var prop = reader.GetString();
            reader.Read();

            if (string.Equals(prop, "points", StringComparison.OrdinalIgnoreCase) && reader.TokenType == JsonTokenType.StartArray)
            {
                parsedPoints = new List<double[]>();
                while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                {
                    if (reader.TokenType == JsonTokenType.StartArray)
                    {
                        var pair = new List<double>();
                        while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                        {
                            if (reader.TokenType == JsonTokenType.Number && reader.TryGetDouble(out var v))
                                pair.Add(Math.Clamp(v, 0.0, 1.0));
                        }
                        if (pair.Count >= 2)
                            parsedPoints.Add(new[] { pair[0], pair[1] });
                    }
                    else
                    {
                        reader.Skip();
                    }
                }
            }
            else if (string.Equals(prop, "ys", StringComparison.OrdinalIgnoreCase) && reader.TokenType == JsonTokenType.StartArray)
            {
                var ys = new List<double>();
                while (reader.Read() && reader.TokenType != JsonTokenType.EndArray)
                {
                    if (reader.TokenType == JsonTokenType.Number && reader.TryGetDouble(out var v))
                        ys.Add(Math.Clamp(v, 0.0, 1.0));
                }
                if (ys.Count == 5)
                    legacyYs = ys.ToArray();
            }
            else
            {
                reader.Skip();
            }
        }

        if (parsedPoints != null && parsedPoints.Count >= 2)
        {
            parsedPoints.Sort((a, b) => a[0].CompareTo(b[0]));
            curve.Points = parsedPoints;
        }
        else if (legacyYs != null)
        {
            double[] xs = { 0.0, 0.25, 0.5, 0.75, 1.0 };
            curve.Points = Enumerable.Range(0, 5).Select(i => new[] { xs[i], legacyYs[i] }).ToList();
        }
        return curve;
    }

    public override void Write(Utf8JsonWriter writer, ToneCurve value, JsonSerializerOptions options)
    {
        writer.WriteStartObject();
        writer.WritePropertyName("points");
        writer.WriteStartArray();
        foreach (var pt in value.Points)
        {
            writer.WriteStartArray();
            writer.WriteNumberValue(pt.Length > 0 ? pt[0] : 0.0);
            writer.WriteNumberValue(pt.Length > 1 ? pt[1] : 0.0);
            writer.WriteEndArray();
        }
        writer.WriteEndArray();
        writer.WriteEndObject();
    }
}

public sealed class ToneCurve
{
    public List<double[]> Points { get; set; } = new() { new[] { 0.0, 0.0 }, new[] { 1.0, 1.0 } };

    public ToneCurve() { }

    public ToneCurve(IEnumerable<double[]> pts)
    {
        var list = pts.Select(p => new[] { Math.Clamp(p[0], 0.0, 1.0), Math.Clamp(p[1], 0.0, 1.0) }).ToList();
        list.Sort((a, b) => a[0].CompareTo(b[0]));
        if (list.Count >= 2) Points = list;
    }

    public bool IsIdentity
    {
        get
        {
            for (int i = 0; i <= 16; i++)
            {
                double x = i / 16.0;
                if (Math.Abs(Evaluate(x) - x) > 0.002) return false;
            }
            return true;
        }
    }

    public double Evaluate(double x)
    {
        var p = Points.Count >= 2 ? Points : new List<double[]> { new[] { 0.0, 0.0 }, new[] { 1.0, 1.0 } };
        double xc = Math.Clamp(x, 0.0, 1.0);
        int n = p.Count;
        if (xc <= p[0][0]) return Math.Clamp(p[0][1], 0.0, 1.0);
        if (xc >= p[n - 1][0]) return Math.Clamp(p[n - 1][1], 0.0, 1.0);

        int k = 0;
        for (int i = 0; i < n - 1; i++)
        {
            if (xc <= p[i + 1][0]) { k = i; break; }
        }
        double h = p[k + 1][0] - p[k][0];
        if (h <= 1e-9) return Math.Clamp(p[k][1], 0.0, 1.0);

        double Secant(int i)
        {
            double dx = p[i + 1][0] - p[i][0];
            return dx > 1e-9 ? (p[i + 1][1] - p[i][1]) / dx : 0.0;
        }

        double Tangent(int i)
        {
            if (i == 0) return Secant(0);
            if (i == n - 1) return Secant(n - 2);
            double d0 = Secant(i - 1), d1 = Secant(i);
            return d0 * d1 <= 0.0 ? 0.0 : 0.5 * (d0 + d1);
        }

        double d = Secant(k);
        double m0 = Tangent(k), m1 = Tangent(k + 1);
        if (Math.Abs(d) < 1e-9)
        {
            m0 = 0.0;
            m1 = 0.0;
        }
        else
        {
            double a = m0 / d, b = m1 / d;
            double s = a * a + b * b;
            if (s > 9.0)
            {
                double scale = 3.0 / Math.Sqrt(s);
                m0 = scale * a * d;
                m1 = scale * b * d;
            }
        }

        double t = (xc - p[k][0]) / h;
        double t2 = t * t, t3 = t2 * t;
        double h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
        double h10 = t3 - 2.0 * t2 + t;
        double h01 = -2.0 * t3 + 3.0 * t2;
        double h11 = t3 - t2;
        double v = h00 * p[k][1] + h10 * h * m0 + h01 * p[k + 1][1] + h11 * h * m1;
        return Math.Clamp(v, 0.0, 1.0);
    }

    public ToneCurve Scaled(double amount)
    {
        return new ToneCurve(Points.Select(pt => new[]
        {
            pt[0],
            Math.Clamp(pt[0] + (pt[1] - pt[0]) * amount, 0.0, 1.0)
        }));
    }

    public ToneCurve Clone() => new(Points.Select(p => new[] { p[0], p[1] }));
}

public sealed class HSLBand
{
    public double Hue { get; set; }
    public double Sat { get; set; }
    public double Lum { get; set; }

    [JsonIgnore]
    public bool IsNeutral => Hue == 0.0 && Sat == 0.0 && Lum == 0.0;

    public HSLBand Clone() => new() { Hue = Hue, Sat = Sat, Lum = Lum };

    public HSLBand Scaled(double amount) => new()
    {
        Hue = Math.Clamp(Hue * amount, -60, 60),
        Sat = Math.Clamp(Sat * amount, -100, 100),
        Lum = Math.Clamp(Lum * amount, -100, 100)
    };
}

public sealed class HSLMix
{
    public static readonly string[] Names = { "红", "橙", "黄", "绿", "青", "蓝", "紫", "洋红" };

    public HSLBand Red { get; set; } = new();
    public HSLBand Orange { get; set; } = new();
    public HSLBand Yellow { get; set; } = new();
    public HSLBand Green { get; set; } = new();
    public HSLBand Aqua { get; set; } = new();
    public HSLBand Blue { get; set; } = new();
    public HSLBand Purple { get; set; } = new();
    public HSLBand Magenta { get; set; } = new();

    [JsonIgnore]
    public bool IsNeutral =>
        Red.IsNeutral && Orange.IsNeutral && Yellow.IsNeutral && Green.IsNeutral &&
        Aqua.IsNeutral && Blue.IsNeutral && Purple.IsNeutral && Magenta.IsNeutral;

    [JsonIgnore]
    public HSLBand this[int index]
    {
        get => index switch
        {
            0 => Red, 1 => Orange, 2 => Yellow, 3 => Green,
            4 => Aqua, 5 => Blue, 6 => Purple, 7 => Magenta,
            _ => throw new ArgumentOutOfRangeException(nameof(index))
        };
        set
        {
            switch (index)
            {
                case 0: Red = value; break;
                case 1: Orange = value; break;
                case 2: Yellow = value; break;
                case 3: Green = value; break;
                case 4: Aqua = value; break;
                case 5: Blue = value; break;
                case 6: Purple = value; break;
                case 7: Magenta = value; break;
                default: throw new ArgumentOutOfRangeException(nameof(index));
            }
        }
    }

    public HSLMix Clone() => new()
    {
        Red = Red.Clone(), Orange = Orange.Clone(), Yellow = Yellow.Clone(), Green = Green.Clone(),
        Aqua = Aqua.Clone(), Blue = Blue.Clone(), Purple = Purple.Clone(), Magenta = Magenta.Clone()
    };

    public HSLMix Scaled(double amount) => new()
    {
        Red = Red.Scaled(amount), Orange = Orange.Scaled(amount), Yellow = Yellow.Scaled(amount), Green = Green.Scaled(amount),
        Aqua = Aqua.Scaled(amount), Blue = Blue.Scaled(amount), Purple = Purple.Scaled(amount), Magenta = Magenta.Scaled(amount)
    };
}

public sealed class ColorGrade
{
    public double Hue { get; set; }
    public double Sat { get; set; }
    public double Lum { get; set; }

    [JsonIgnore]
    public bool IsNeutral => Sat == 0.0 && Lum == 0.0;

    public ColorGrade Clone() => new() { Hue = Hue, Sat = Sat, Lum = Lum };

    public ColorGrade Scaled(double amount) => new()
    {
        Hue = Hue,
        Sat = Math.Clamp(Sat * amount, 0, 100),
        Lum = Math.Clamp(Lum * amount, -100, 100)
    };
}

public sealed class PrimaryAdj
{
    public double Hue { get; set; }
    public double Sat { get; set; }

    [JsonIgnore]
    public bool IsNeutral => Hue == 0.0 && Sat == 0.0;

    public PrimaryAdj Clone() => new() { Hue = Hue, Sat = Sat };

    public PrimaryAdj Scaled(double amount) => new()
    {
        Hue = Math.Clamp(Hue * amount, -60, 60),
        Sat = Math.Clamp(Sat * amount, -100, 100)
    };
}

public enum ColorLabel
{
    None,
    Red,
    Yellow,
    Green,
    Blue,
    Purple
}

public static class ColorLabelExtensions
{
    public static string Label(this ColorLabel c) => c switch
    {
        ColorLabel.None => "无",
        ColorLabel.Red => "红",
        ColorLabel.Yellow => "黄",
        ColorLabel.Green => "绿",
        ColorLabel.Blue => "蓝",
        ColorLabel.Purple => "紫",
        _ => "无"
    };

    public static string XmpLabelName(this ColorLabel c) => c switch
    {
        ColorLabel.Red => "Red",
        ColorLabel.Yellow => "Yellow",
        ColorLabel.Green => "Green",
        ColorLabel.Blue => "Blue",
        ColorLabel.Purple => "Purple",
        _ => string.Empty
    };

    public static ColorLabel FromXmpLabel(string? raw)
    {
        return (raw?.Trim().ToLowerInvariant()) switch
        {
            "red" or "红" or "红色" => ColorLabel.Red,
            "yellow" or "黄" or "黄色" => ColorLabel.Yellow,
            "green" or "绿" or "绿色" => ColorLabel.Green,
            "blue" or "蓝" or "蓝色" => ColorLabel.Blue,
            "purple" or "紫" or "紫色" => ColorLabel.Purple,
            _ => ColorLabel.None
        };
    }
}

public sealed class PointColorSwatch
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "取样点";
    public double[] SampleRGB { get; set; } = { 0.5, 0.5, 0.5 };
    public double HueShift { get; set; }
    public double ChromaShift { get; set; }
    public double LumaShift { get; set; }
    public double Range { get; set; } = 0.4;
    public double HueRange { get; set; } = 0.45;
    public double ChromaRange { get; set; } = 0.6;
    public double LumaRange { get; set; } = 0.7;
    public bool Enabled { get; set; } = true;

    [JsonIgnore]
    public bool IsNeutral => !Enabled || (HueShift == 0.0 && ChromaShift == 0.0 && LumaShift == 0.0);

    public PointColorSwatch Clone() => new()
    {
        Id = Id, Name = Name, SampleRGB = (double[])SampleRGB.Clone(),
        HueShift = HueShift, ChromaShift = ChromaShift, LumaShift = LumaShift,
        Range = Range, HueRange = HueRange, ChromaRange = ChromaRange, LumaRange = LumaRange,
        Enabled = Enabled
    };
}

public enum RetouchMode
{
    Heal,
    Clone,
    Remove
}

public sealed class RetouchSpot
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public RetouchMode Mode { get; set; } = RetouchMode.Heal;
    public List<double[]> Points { get; set; } = new();
    public double Radius { get; set; } = 0.025;
    public double Feather { get; set; } = 0.5;
    public double Opacity { get; set; } = 1.0;
    public double? SourceX { get; set; }
    public double? SourceY { get; set; }
    public bool Enabled { get; set; } = true;
}

public sealed class LocalAdjust
{
    public double Exposure { get; set; }
    public double Contrast { get; set; }
    public double Saturation { get; set; }
    public double Temperature { get; set; }
    public double Tint { get; set; }
    public double Clarity { get; set; }
    public double Sharpen { get; set; }
    public double Highlights { get; set; }
    public double Shadows { get; set; }
    public double Whites { get; set; }
    public double Blacks { get; set; }
    public double Texture { get; set; }
    public double Dehaze { get; set; }
    public double Denoise { get; set; }
    public double HueShift { get; set; }
    public PointColorSwatch? PointColor { get; set; }
    public ToneCurve? Curve { get; set; }
    public string ClutName { get; set; } = string.Empty;
    public double ClutStrength { get; set; } = 1.0;

    [JsonIgnore]
    public bool IsNeutral =>
        Exposure == 0 && Contrast == 0 && Saturation == 0 && Temperature == 0 && Tint == 0 &&
        Clarity == 0 && Sharpen == 0 && Highlights == 0 && Shadows == 0 && Whites == 0 && Blacks == 0 &&
        Texture == 0 && Dehaze == 0 && Denoise == 0 && HueShift == 0 &&
        (PointColor is null || PointColor.IsNeutral) &&
        (Curve is null || Curve.IsIdentity) &&
        string.IsNullOrEmpty(ClutName);
}

public enum FilmPrintPreset
{
    None,
    NaturalNegative,
    CinePrint,
    SlideVivid,
    PastelAiry
}

public static class FilmPrintPresetExtensions
{
    public static string Label(this FilmPrintPreset preset) => preset switch
    {
        FilmPrintPreset.None => "不启用",
        FilmPrintPreset.NaturalNegative => "日常人像负片",
        FilmPrintPreset.CinePrint => "电影印片",
        FilmPrintPreset.SlideVivid => "反转正片",
        FilmPrintPreset.PastelAiry => "柔调日系",
        _ => "不启用"
    };

    public static string WireValue(this FilmPrintPreset preset) => preset switch
    {
        FilmPrintPreset.NaturalNegative => "naturalNegative",
        FilmPrintPreset.CinePrint => "cinePrint",
        FilmPrintPreset.SlideVivid => "slideVivid",
        FilmPrintPreset.PastelAiry => "pastelAiry",
        _ => ""
    };

    public static FilmPrintPreset ParseWire(string? value) => (value?.Trim()) switch
    {
        "naturalNegative" or "NaturalNegative" => FilmPrintPreset.NaturalNegative,
        "cinePrint" or "CinePrint" => FilmPrintPreset.CinePrint,
        "slideVivid" or "SlideVivid" => FilmPrintPreset.SlideVivid,
        "pastelAiry" or "PastelAiry" => FilmPrintPreset.PastelAiry,
        _ => FilmPrintPreset.None
    };
}

public sealed class FilmPrintPresetJsonConverter : JsonConverter<FilmPrintPreset>
{
    public override FilmPrintPreset Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String)
            return FilmPrintPresetExtensions.ParseWire(reader.GetString());
        if (reader.TokenType == JsonTokenType.Number && reader.TryGetInt32(out int v) && Enum.IsDefined(typeof(FilmPrintPreset), v))
            return (FilmPrintPreset)v;
        reader.Skip();
        return FilmPrintPreset.None;
    }

    public override void Write(Utf8JsonWriter writer, FilmPrintPreset value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.WireValue());
}

public enum RawDecoderMode
{
    Auto,
    AppleRaw,
    LibRaw
}

public static class RawDecoderModeExtensions
{
    public static string WireValue(this RawDecoderMode mode) => mode switch
    {
        RawDecoderMode.AppleRaw => "appleRAW",
        RawDecoderMode.LibRaw => "libRaw",
        _ => "auto"
    };

    public static RawDecoderMode ParseWire(string? value) => (value?.Trim().ToLowerInvariant()) switch
    {
        "appleraw" => RawDecoderMode.AppleRaw,
        "libraw" => RawDecoderMode.LibRaw,
        _ => RawDecoderMode.Auto
    };
}

public sealed class RawDecoderModeJsonConverter : JsonConverter<RawDecoderMode>
{
    public override RawDecoderMode Read(ref Utf8JsonReader reader, Type typeToConvert, JsonSerializerOptions options)
    {
        if (reader.TokenType == JsonTokenType.String)
            return RawDecoderModeExtensions.ParseWire(reader.GetString());
        if (reader.TokenType == JsonTokenType.Number && reader.TryGetInt32(out int v) && Enum.IsDefined(typeof(RawDecoderMode), v))
            return (RawDecoderMode)v;
        reader.Skip();
        return RawDecoderMode.Auto;
    }

    public override void Write(Utf8JsonWriter writer, RawDecoderMode value, JsonSerializerOptions options) =>
        writer.WriteStringValue(value.WireValue());
}

public sealed class UprightGuide
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public double X0 { get; set; }
    public double Y0 { get; set; }
    public double X1 { get; set; }
    public double Y1 { get; set; }

    [JsonIgnore]
    public bool IsHorizontal => Math.Abs(X1 - X0) >= Math.Abs(Y1 - Y0);

    public UprightGuide Clone() => new() { Id = Id, X0 = X0, Y0 = Y0, X1 = X1, Y1 = Y1 };
}

public enum MaskBoolOp
{
    Add,
    Subtract,
    Intersect
}

public enum MaskKind
{
    Linear,
    Radial,
    Brush,
    ColorRange,
    LuminanceRange,
    Subject,
    Person,
    Foreground,
    Sky,
    Background,
    FaceSkin,
    BodySkin,
    Eyes,
    Eyebrows,
    Lips,
    Teeth,
    Hair,
    Clothes,
    Depth
}

public static class MaskKindExtensions
{
    public static bool UsesVision(this MaskKind kind) => kind is
        MaskKind.Subject or MaskKind.Person or MaskKind.Foreground or MaskKind.Sky or MaskKind.Background or
        MaskKind.FaceSkin or MaskKind.BodySkin or MaskKind.Eyes or MaskKind.Eyebrows or
        MaskKind.Lips or MaskKind.Teeth or MaskKind.Hair or MaskKind.Clothes;

    public static string Label(this MaskKind kind) => kind switch
    {
        MaskKind.Linear => "线性渐变",
        MaskKind.Radial => "径向渐变",
        MaskKind.Brush => "画笔",
        MaskKind.ColorRange => "颜色范围",
        MaskKind.LuminanceRange => "亮度范围",
        MaskKind.Subject => "选择主体",
        MaskKind.Person => "选择人物",
        MaskKind.Foreground => "抠出前景（导出可透明）",
        MaskKind.Sky => "选择天空",
        MaskKind.Background => "选择背景",
        MaskKind.FaceSkin => "面部皮肤",
        MaskKind.BodySkin => "身体皮肤",
        MaskKind.Eyes => "眼睛",
        MaskKind.Eyebrows => "眉毛",
        MaskKind.Lips => "嘴唇",
        MaskKind.Teeth => "牙齿",
        MaskKind.Hair => "头发",
        MaskKind.Clothes => "服装",
        MaskKind.Depth => "散景深度画笔",
        _ => kind.ToString()
    };
}

public sealed class Stroke
{
    public List<double[]> Pts { get; set; } = new();
    public double Radius { get; set; } = 0.05;
    public double Feather { get; set; } = 0.5;
    public bool Erasing { get; set; }
    public List<double> Pressures { get; set; } = new();
    public bool AutoMask { get; set; }
    public double AutoMaskTolerance { get; set; } = 0.16;
    public double[]? SampleRGB { get; set; }
}

public sealed class MaskComponent
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public MaskBoolOp Op { get; set; } = MaskBoolOp.Add;
    public MaskKind Kind { get; set; } = MaskKind.Linear;
    public bool Enabled { get; set; } = true;
    public bool Inverted { get; set; }

    public double X0 { get; set; } = 0.3;
    public double Y0 { get; set; } = 0.2;
    public double X1 { get; set; } = 0.7;
    public double Y1 { get; set; } = 0.8;

    public double Radius { get; set; } = 0.3;
    public double? RadiusX { get; set; }
    public double? RadiusY { get; set; }
    public double RadialAngle { get; set; }
    public double Feather { get; set; } = 0.6;
    public int? GradientVersion { get; set; } = 1;

    public List<Stroke> Strokes { get; set; } = new();
    public double[] SampleRGB { get; set; } = { 0.5, 0.5, 0.5 };
    public double Tolerance { get; set; } = 0.25;
    public double LumLow { get; set; } = 0.2;
    public double LumHigh { get; set; } = 0.8;
    public double LumSoft { get; set; } = 0.15;
}

public sealed class Mask
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "蒙版";
    public MaskKind Kind { get; set; } = MaskKind.Linear;
    public bool Enabled { get; set; } = true;
    public bool Inverted { get; set; }

    public double X0 { get; set; } = 0.3;
    public double Y0 { get; set; } = 0.2;
    public double X1 { get; set; } = 0.7;
    public double Y1 { get; set; } = 0.8;

    public double Radius { get; set; } = 0.3;
    public double? RadiusX { get; set; }
    public double? RadiusY { get; set; }
    public double RadialAngle { get; set; }
    public double Feather { get; set; } = 0.6;
    public int? GradientVersion { get; set; }

    public List<Stroke> Strokes { get; set; } = new();
    public double[] SampleRGB { get; set; } = { 0.5, 0.5, 0.5 };
    public double Tolerance { get; set; } = 0.25;
    public double LumLow { get; set; } = 0.2;
    public double LumHigh { get; set; } = 0.8;
    public double LumSoft { get; set; } = 0.15;
    public bool RefineEdges { get; set; } = true;
    public List<Stroke> Refinements { get; set; } = new();
    public List<MaskComponent> Components { get; set; } = new();
    public LocalAdjust Adjust { get; set; } = new();
}

public sealed class LensCalibration : IJsonOnDeserialized
{
    public string Model { get; set; } = string.Empty;
    public double Focal { get; set; }
    public double Aperture { get; set; }
    public double Distance { get; set; }
    public double Crop { get; set; } = 1;
    public double Aspect { get; set; } = 1.5;
    public double[] Coefficients { get; set; } = [];

    [JsonExtensionData]
    public Dictionary<string, JsonElement>? LegacyCoefficients { get; set; }

    void IJsonOnDeserialized.OnDeserialized()
    {
        var legacy = LegacyCoefficients;
        LegacyCoefficients = null;
        if (legacy is null || Coefficients.Length > 0) return;

        double Read(string key, double fallback = 0) =>
            legacy.TryGetValue(key, out var value) && value.ValueKind == JsonValueKind.Number
                && value.TryGetDouble(out double number) ? number : fallback;

        double k1 = Read("k1");
        switch (Model)
        {
            case "poly3" when legacy.ContainsKey("vr"):
                Model = "tca";
                Coefficients = [Read("br"), Read("cr"), Read("vr", 1), Read("bb"), Read("cb"), Read("vb", 1)];
                break;
            case "poly3":
                Model = "ptlens";
                Coefficients = [0, k1, 0, 1 - k1];
                break;
            case "ptlens":
                double a = Read("a"), b = Read("b"), c = Read("c");
                Coefficients = [a, b, c, 1 - a - b - c];
                break;
            case "poly5":
                Coefficients = [Read("k2"), k1, 0, 1];
                break;
            case "linear":
                Model = "tca";
                Coefficients = [0, 0, Read("kr", 1), 0, 0, Read("kb", 1)];
                break;
            case "pa":
                Coefficients = [k1, Read("k2"), Read("k3"), 1];
                break;
        }
    }
}

public sealed class LensCorrection
{
    public string Name { get; set; } = string.Empty;
    public string? ProfileID { get; set; }
    public string? SelectionMethod { get; set; }
    public double? CaptureFocal { get; set; }
    public double? CaptureAperture { get; set; }
    public double? CaptureDistance { get; set; }
    public double CameraCrop { get; set; } = 1.0;
    public bool Enabled { get; set; } = true;
    public bool CorrectDistortion { get; set; } = true;
    public bool CorrectTCA { get; set; } = true;
    public bool CorrectVignetting { get; set; }
    public bool AutoCrop { get; set; } = true;
    public LensCalibration? Distortion { get; set; }
    public LensCalibration? Tca { get; set; }
    public LensCalibration? Vignetting { get; set; }
}

public sealed class EditParams : IEquatable<EditParams>
{
    public double Temperature { get; set; }
    public double Tint { get; set; }
    public double[] WhiteBalanceGains { get; set; } = { 1.0, 1.0, 1.0 };

    public double Exposure { get; set; }
    public double Contrast { get; set; }
    public double ContrastPivot { get; set; }
    public double HighlightRolloff { get; set; }
    public double Highlights { get; set; }
    public double Shadows { get; set; }
    public double Whites { get; set; }
    public double Blacks { get; set; }
    public double Clarity { get; set; }
    public double Texture { get; set; }
    public double Dehaze { get; set; }
    public bool HdrMode { get; set; }
    public double HdrLimit { get; set; } = 50.0;
    public double Vibrance { get; set; }
    public double Saturation { get; set; }

    public ToneCurve Curve { get; set; } = new();
    public ToneCurve LumaCurve { get; set; } = new();
    public ToneCurve CurveR { get; set; } = new();
    public ToneCurve CurveG { get; set; } = new();
    public ToneCurve CurveB { get; set; } = new();
    public double RefineSat { get; set; }

    public HSLMix Hsl { get; set; } = new();
    public List<PointColorSwatch> PointColors { get; set; } = new();

    public ColorGrade GradeShadow { get; set; } = new();
    public ColorGrade GradeMid { get; set; } = new();
    public ColorGrade GradeHigh { get; set; } = new();
    public double GradeBlend { get; set; } = 50.0;
    public double GradeBalance { get; set; }

    public bool Mono { get; set; }
    public double MonoRed { get; set; } = 0.4;
    public double MonoGreen { get; set; } = 0.4;
    public double MonoBlue { get; set; } = 0.2;

    public double Sharpen { get; set; } = 0.35;
    public double SharpenRadius { get; set; } = 1.0;
    public double SharpenDetail { get; set; } = 0.5;
    public double SharpenMask { get; set; }
    public double Denoise { get; set; }
    public double DenoiseColor { get; set; }
    public double AiDenoise { get; set; }
    public double AiDenoiseDetail { get; set; } = 50.0;
    public bool SuperResolution { get; set; }
    public double Grain { get; set; }
    public double GrainSize { get; set; } = 0.6;
    public double GrainRoughness { get; set; } = 0.5;

    public double Vignette { get; set; }
    public double VignetteStart { get; set; } = 0.6;
    public double Halation { get; set; }
    public double HalationThreshold { get; set; } = 60.0;
    public double HalationRadius { get; set; } = 0.33;

    public double BokehAmount { get; set; }
    public double BokehFocusDepth { get; set; } = 0.12;
    public double BokehFocusRange { get; set; } = 0.20;
    public int BokehBlades { get; set; }
    public double BokehHighlightBoost { get; set; } = 35.0;
    public double BokehCatEye { get; set; } = 20.0;
    public bool BokehAutoDepth { get; set; } = true;

    public bool RawEmbeddedLensCorrection { get; set; } = true;
    public LensCorrection? LensCorrection { get; set; }
    public double CaAmount { get; set; }
    public double PurpleFringe { get; set; }

    public bool PerspectiveAuto { get; set; }
    public double PerspectiveV { get; set; }
    public double PerspectiveH { get; set; }
    public List<UprightGuide> UprightGuides { get; set; } = new();
    public bool UprightConstrainCrop { get; set; } = true;

    public RawDecoderMode RawDecoderMode { get; set; } = RawDecoderMode.Auto;
    public int LibRawHighlightMode { get; set; } = 5;
    public string CameraProfileName { get; set; } = string.Empty;
    public double CameraProfileAmount { get; set; } = 1.0;

    public PrimaryAdj PrimRed { get; set; } = new();
    public PrimaryAdj PrimGreen { get; set; } = new();
    public PrimaryAdj PrimBlue { get; set; } = new();
    public double CalibShadowTint { get; set; }

    public string ClutName { get; set; } = string.Empty;
    public double ClutStrength { get; set; } = 1.0;
    public bool ClutHighlightProtect { get; set; } = true;
    public FilmPrintPreset FilmPrintPreset { get; set; } = FilmPrintPreset.None;
    public double FilmPrintStrength { get; set; } = 1.0;
    public double FilmPrintLatitude { get; set; }
    [JsonPropertyName("filmPrintDIR")]
    public double FilmPrintDIR { get; set; }
    public double FilmPrintPreFlash { get; set; }
    public double FilmPrintWarmth { get; set; }

    public int Rotation { get; set; }
    public bool Flipped { get; set; }
    public double Straighten { get; set; }
    public double CropX { get; set; }
    public double CropY { get; set; }
    public double CropW { get; set; } = 1.0;
    public double CropH { get; set; } = 1.0;

    public List<RetouchSpot> RetouchSpots { get; set; } = new();
    public List<Mask> Masks { get; set; } = new();

    public EditParams Clone() => PhosJson.DeepClone(this);

    /// <summary>Scales preset tone/color/detail strength (0.0 to 2.0, matching macOS EditParams.scaled(by:)).</summary>
    public EditParams Scaled(double amount)
    {
        if (Math.Abs(amount - 1.0) < 1e-6) return Clone();
        var s = Clone();
        var def = new EditParams();

        s.Temperature = Math.Clamp(Temperature * amount, -100, 100);
        s.Tint = Math.Clamp(Tint * amount, -100, 100);
        s.WhiteBalanceGains = new[]
        {
            Math.Clamp(1.0 + (WhiteBalanceGains[0] - 1.0) * amount, 0.25, 4.0),
            Math.Clamp(1.0 + (WhiteBalanceGains[1] - 1.0) * amount, 0.25, 4.0),
            Math.Clamp(1.0 + (WhiteBalanceGains[2] - 1.0) * amount, 0.25, 4.0)
        };
        s.Exposure = Math.Clamp(Exposure * amount, -5, 5);
        s.Contrast = Math.Clamp(Contrast * amount, -100, 100);
        s.ContrastPivot = Math.Clamp(ContrastPivot * amount, -1, 1);
        s.HighlightRolloff = Math.Clamp(HighlightRolloff * amount, 0, 100);
        s.Highlights = Math.Clamp(Highlights * amount, -100, 100);
        s.Shadows = Math.Clamp(Shadows * amount, -100, 100);
        s.Whites = Math.Clamp(Whites * amount, -100, 100);
        s.Blacks = Math.Clamp(Blacks * amount, -100, 100);
        s.Clarity = Math.Clamp(Clarity * amount, -100, 100);
        s.Texture = Math.Clamp(Texture * amount, -100, 100);
        s.Dehaze = Math.Clamp(Dehaze * amount, -100, 100);
        s.HdrMode = amount > 0 && HdrMode;
        s.HdrLimit = HdrLimit;
        s.Vibrance = Math.Clamp(Vibrance * amount, -100, 100);
        s.Saturation = Math.Clamp(Saturation * amount, -100, 100);

        s.Curve = Curve.Scaled(amount);
        s.LumaCurve = LumaCurve.Scaled(amount);
        s.CurveR = CurveR.Scaled(amount);
        s.CurveG = CurveG.Scaled(amount);
        s.CurveB = CurveB.Scaled(amount);
        s.RefineSat = Math.Clamp(RefineSat * amount, 0, 100);

        s.Hsl = Hsl.Scaled(amount);
        foreach (var pc in s.PointColors)
        {
            pc.HueShift = Math.Clamp(pc.HueShift * amount, -180, 180);
            pc.ChromaShift = Math.Clamp(pc.ChromaShift * amount, -100, 100);
            pc.LumaShift = Math.Clamp(pc.LumaShift * amount, -100, 100);
        }

        s.GradeShadow = GradeShadow.Scaled(amount);
        s.GradeMid = GradeMid.Scaled(amount);
        s.GradeHigh = GradeHigh.Scaled(amount);
        s.GradeBalance = Math.Clamp(GradeBalance * amount, -100, 100);
        s.GradeBlend = amount <= 0 ? def.GradeBlend : GradeBlend;

        s.Mono = amount >= 0.5 && Mono;
        if (!s.Mono) { s.MonoRed = def.MonoRed; s.MonoGreen = def.MonoGreen; s.MonoBlue = def.MonoBlue; }

        s.Sharpen = Math.Clamp(def.Sharpen + (Sharpen - def.Sharpen) * amount, 0, 2);
        s.Denoise = Math.Clamp(Denoise * amount, 0, 100);
        s.DenoiseColor = Math.Clamp(DenoiseColor * amount, 0, 100);
        s.AiDenoise = Math.Clamp(AiDenoise * amount, 0, 100);
        s.Grain = Math.Clamp(Grain * amount, 0, 100);

        s.Vignette = Math.Clamp(Vignette * amount, -100, 100);
        s.Halation = Math.Clamp(Halation * amount, 0, 100);

        s.PrimRed = PrimRed.Scaled(amount);
        s.PrimGreen = PrimGreen.Scaled(amount);
        s.PrimBlue = PrimBlue.Scaled(amount);
        s.CalibShadowTint = Math.Clamp(CalibShadowTint * amount, -100, 100);

        if (!string.IsNullOrEmpty(s.ClutName))
        {
            s.ClutStrength = Math.Clamp(ClutStrength * amount, 0, 1);
            if (s.ClutStrength <= 0.0001) s.ClutName = string.Empty;
        }
        s.FilmPrintStrength = Math.Clamp(FilmPrintStrength * amount, 0, 1);
        if (s.FilmPrintStrength <= 0.0001) s.FilmPrintPreset = FilmPrintPreset.None;
        s.FilmPrintLatitude = Math.Clamp(FilmPrintLatitude * amount, -100, 100);
        s.FilmPrintDIR = Math.Clamp(FilmPrintDIR * amount, -100, 100);
        s.FilmPrintPreFlash = Math.Clamp(FilmPrintPreFlash * amount, -100, 100);
        s.FilmPrintWarmth = Math.Clamp(FilmPrintWarmth * amount, -100, 100);

        return s;
    }

    public string ToJson() => JsonSerializer.Serialize(this, PhosJson.SerializerOptions);

    public static EditParams FromJson(string json) =>
        JsonSerializer.Deserialize<EditParams>(json, PhosJson.SerializerOptions) ?? new EditParams();

    public bool Equals(EditParams? other) =>
        other is not null && (ReferenceEquals(this, other) || PhosJson.JsonEquals(this, other));

    public override bool Equals(object? obj) => obj is EditParams other && Equals(other);
    public override int GetHashCode() => ToJson().GetHashCode();
}
