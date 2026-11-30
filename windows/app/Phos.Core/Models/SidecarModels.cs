using System.Text.Json.Serialization;

namespace Phos.Core.Models;

public sealed class Preset
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = string.Empty;
    public EditParams Params { get; set; } = new();
    public bool Builtin { get; set; }
}

public enum ExportFormat
{
    Jpeg,
    Heic,
    Tiff,
    Png
}

public enum ExportColorSpace
{
    SRGB,
    DisplayP3,
    AdobeRGB
}

public sealed class ExportSettings
{
    public ExportFormat Format { get; set; } = ExportFormat.Jpeg;
    public double Quality { get; set; } = 0.95;
    public ExportColorSpace ColorSpace { get; set; } = ExportColorSpace.DisplayP3;
    [JsonPropertyName("customICCProfilePath")]
    public string CustomICCProfilePath { get; set; } = string.Empty;
    public int MaxEdge { get; set; }
    public int Depth { get; set; } = 16;
    public bool PreserveMetadata { get; set; } = true;
    public bool StripGPS { get; set; } = true;
    public bool SharpenForOutput { get; set; }
    public string CopyrightText { get; set; } = string.Empty;
    public bool ExportHDR { get; set; }
    public bool TransparentBackground { get; set; }
    public bool ForegroundCutout { get; set; }
    public string Suffix { get; set; } = "_out";

    public bool WatermarkEnabled { get; set; }
    public string WatermarkKind { get; set; } = "text";
    public string WatermarkText { get; set; } = string.Empty;
    public bool WatermarkDarkText { get; set; }
    public string WatermarkImagePath { get; set; } = string.Empty;
    public string WatermarkPosition { get; set; } = "bottomRight";
    public double WatermarkScale { get; set; } = 0.05;
    public double WatermarkOpacity { get; set; } = 0.65;
    public double WatermarkMargin { get; set; } = 0.03;
    public double WatermarkRotation { get; set; }
}

public enum PanoramaProjection
{
    Cylindrical,
    Planar,
    Spherical
}

public static class PanoramaProjectionExtensions
{
    public static string Label(this PanoramaProjection p) => p switch
    {
        PanoramaProjection.Cylindrical => "柱面投影",
        PanoramaProjection.Planar => "平面透视",
        PanoramaProjection.Spherical => "球面投影",
        _ => p.ToString()
    };

    public static string Hint(this PanoramaProjection p) => p switch
    {
        PanoramaProjection.Cylindrical => "最适合水平广角/多张接片，保持垂直线条笔直",
        PanoramaProjection.Planar => "适合 2–4 张建筑正立面或小视场拼接，保留直线几何",
        PanoramaProjection.Spherical => "适合超广角或多排全景，兼顾水平与垂直大视角",
        _ => string.Empty
    };
}

public enum MergeMode
{
    Fusion,
    Hdr,
    Denoise,
    LongExp,
    Panorama
}

public static class MergeModeExtensions
{
    public static string Label(this MergeMode m) => m switch
    {
        MergeMode.Fusion => "细节融合",
        MergeMode.Hdr => "高动态扩展",
        MergeMode.Denoise => "超低噪点",
        MergeMode.LongExp => "丝滑慢门",
        MergeMode.Panorama => "全景拼接",
        _ => m.ToString()
    };

    public static string Hint(this MergeMode m) => m switch
    {
        MergeMode.Fusion => "压住高光、保住暗部，画面干净自然（日常最稳）",
        MergeMode.Hdr => "按真实曝光差异合成 16 位 HDR（适合大光比）",
        MergeMode.Denoise => "自动对齐多张相同曝光，随机噪点大幅压低",
        MergeMode.LongExp => "多张直接平均，流水变丝、行人变淡（建议三脚架）",
        MergeMode.Panorama => "柱面/球面/平面投影 + 粗到精重叠配准 + 曝光均衡 + 拉普拉斯多频段融合，输出 16 位全景 TIFF",
        _ => string.Empty
    };
}

public enum AlignMethod
{
    Translation,
    Perspective
}

public static class AlignMethodExtensions
{
    public static string Label(this AlignMethod m) => m switch
    {
        AlignMethod.Translation => "平移",
        AlignMethod.Perspective => "透视",
        _ => m.ToString()
    };
}

public sealed class VirtualCopy
{
    public double Created { get; set; } = PhosJson.NowAppleDate();
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = "副本 1";
    public int Rating { get; set; }
    public bool Picked { get; set; }
    public ColorLabel ColorLabel { get; set; } = ColorLabel.None;
    public bool Rejected { get; set; }
    public List<string> Keywords { get; set; } = new();
    public EditParams Params { get; set; } = new();
    public List<EditSnapshot> Snapshots { get; set; } = new();
}

public sealed class EditSnapshot
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string Name { get; set; } = string.Empty;
    public EditParams Params { get; set; } = new();
    public double Created { get; set; } = PhosJson.NowAppleDate();

    [JsonIgnore]
    public DateTimeOffset CreatedAt => PhosJson.AppleReferenceDate.AddSeconds(Created);

    [JsonPropertyName("createdAt")]
    [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
    public double? LegacyUnixDate
    {
        get => null;
        set
        {
            if (value is { } seconds)
                Created = seconds - PhosJson.AppleReferenceDate.ToUnixTimeSeconds();
        }
    }
}

public sealed class Sidecar
{
    public int Version { get; set; } = 2;
    public string App { get; set; } = PhosAppInfo.AppName;
    public int Rating { get; set; }
    public bool Picked { get; set; }
    public ColorLabel ColorLabel { get; set; } = ColorLabel.None;
    public bool Rejected { get; set; }
    public List<string> Keywords { get; set; } = new();
    public EditParams Params { get; set; } = new();
    public List<EditSnapshot> Snapshots { get; set; } = new();
    public List<VirtualCopy> VirtualCopies { get; set; } = new();
}

public sealed class HistoryStack
{
    private readonly List<EditParams> _stack = new();
    private int _index = -1;

    public bool CanUndo => _index > 0;
    public bool CanRedo => _index >= 0 && _index < _stack.Count - 1;
    public int Count => _stack.Count;

    public event Action? Changed;

    public void Reset(EditParams initial)
    {
        _stack.Clear();
        _stack.Add(initial.Clone());
        _index = 0;
        Changed?.Invoke();
    }

    public void Push(EditParams p)
    {
        if (_index >= 0 && _stack[_index].Equals(p)) return;
        if (_index < _stack.Count - 1)
            _stack.RemoveRange(_index + 1, _stack.Count - (_index + 1));
        _stack.Add(p.Clone());
        _index = _stack.Count - 1;
        if (_stack.Count > 60)
        {
            int overflow = _stack.Count - 60;
            _stack.RemoveRange(0, overflow);
            _index -= overflow;
        }
        Changed?.Invoke();
    }

    public EditParams? Undo()
    {
        if (!CanUndo) return null;
        _index--;
        Changed?.Invoke();
        return _stack[_index].Clone();
    }

    public EditParams? Redo()
    {
        if (!CanRedo) return null;
        _index++;
        Changed?.Invoke();
        return _stack[_index].Clone();
    }
}
