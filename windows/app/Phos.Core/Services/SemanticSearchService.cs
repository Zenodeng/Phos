using Phos.Core.Models;
using System.Globalization;
using System.Numerics;

namespace Phos.Core.Services;

public static class SemanticSearchService
{
    public static readonly string[][] ConceptClusters =
    [
        ["person", "portrait", "human", "face", "people", "girl", "boy", "man", "woman", "人", "人像", "人物", "人脸", "肖像", "美女", "帅哥"],
        ["landscape", "scenery", "nature", "view", "vista", "风景", "风光", "自然", "山水", "景色"],
        ["mountain", "peak", "hill", "alpine", "summit", "山", "山峰", "雪山", "高原"],
        ["sea", "ocean", "beach", "coast", "wave", "lake", "river", "water", "海", "海洋", "海边", "沙滩", "湖", "河", "水面"],
        ["sky", "cloud", "blue", "heaven", "天空", "蓝天", "白云", "云"],
        ["sunset", "sunrise", "dusk", "dawn", "golden", "日落", "晚霞", "夕阳", "日出", "朝霞", "黄昏"],
        ["night", "dark", "star", "moon", "neon", "夜晚", "夜景", "夜色", "星空", "霓虹"],
        ["city", "urban", "skyline", "building", "skyscraper", "城市", "都市", "高楼", "建筑"],
        ["street", "alley", "road", "traffic", "crosswalk", "街拍", "街道", "街头", "马路"],
        ["architecture", "bridge", "temple", "church", "tower", "建筑", "桥梁", "古建", "寺庙", "教堂"],
        ["food", "meal", "dish", "dinner", "lunch", "breakfast", "dessert", "cake", "美食", "食物", "餐饮", "甜点", "蛋糕"],
        ["coffee", "cafe", "tea", "drink", "latte", "杯", "咖啡", "咖啡馆", "茶", "饮品"],
        ["pet", "cat", "dog", "animal", "bird", "puppy", "kitten", "宠物", "猫", "猫咪", "狗", "狗狗", "动物", "鸟"],
        ["flower", "plant", "tree", "forest", "leaf", "blossom", "sakura", "花", "鲜花", "植物", "树", "森林", "樱花"],
        ["car", "vehicle", "train", "plane", "bike", "motorcycle", "汽车", "车", "火车", "飞机", "摩托车"],
        ["snow", "winter", "ice", "frost", "cold", "雪", "雪景", "冬天", "冬季", "冰"],
        ["rain", "wet", "umbrella", "puddle", "storm", "雨", "雨天", "雨中", "伞", "水洼"],
        ["indoor", "room", "home", "window", "interior", "室内", "房间", "家居", "窗户"],
        ["vintage", "retro", "film", "classic", "nostalgic", "复古", "胶片", "怀旧", "老照片"],
        ["bw", "monochrome", "black", "white", "grayscale", "黑白", "单色"],
        ["warm", "golden", "amber", "sunlight", "暖调", "暖色", "阳光", "金黄"],
        ["cool", "cold", "blue", "teal", "cyan", "冷调", "冷色", "青色", "忧郁"],
        ["bright", "airy", "highkey", "white", "明亮", "通透", "小清新", "日系"],
        ["dark", "moody", "shadow", "lowkey", "暗调", "情绪", "低调", "暗部"],
        ["macro", "closeup", "detail", "insect", "微距", "特写", "细节"],
        ["sport", "action", "run", "jump", "motion", "运动", "抓拍", "动作", "奔跑"],
        ["wedding", "bride", "couple", "love", "ring", "婚礼", "新娘", "情侣", "婚纱"],
        ["document", "text", "sign", "book", "menu", "receipt", "文档", "文字", "招牌", "书本", "菜单"]
    ];

    private static readonly HashSet<string> StopWords = new(StringComparer.OrdinalIgnoreCase)
    {
        "a", "an", "the", "of", "in", "on", "at", "with", "and", "or", "for", "to", "photo", "image", "picture",
        "的", "了", "在", "和", "与", "里", "中", "一张", "照片", "图片"
    };

    public static IReadOnlyList<string[]> ExpandQueryGroups(string query)
    {
        if (string.IsNullOrWhiteSpace(query)) return Array.Empty<string[]>();
        var rawTokens = query.Trim()
            .Split([' ', '\t', ',', '，', '、', ';', '；', '+', '/'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            .Where(t => t.Length > 0 && !StopWords.Contains(t))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .ToArray();

        if (rawTokens.Length == 0)
            rawTokens = [query.Trim()];

        var groups = new List<string[]>(rawTokens.Length);
        foreach (var token in rawTokens)
        {
            var expanded = new HashSet<string>(StringComparer.OrdinalIgnoreCase) { token };
            foreach (var cluster in ConceptClusters)
            {
                bool hit = cluster.Any(term =>
                    term.Equals(token, StringComparison.OrdinalIgnoreCase) ||
                    (token.Length >= 2 && term.Contains(token, StringComparison.OrdinalIgnoreCase)) ||
                    (term.Length >= 2 && token.Contains(term, StringComparison.OrdinalIgnoreCase)));
                if (hit)
                {
                    foreach (var term in cluster)
                        expanded.Add(term);
                }
            }
            groups.Add(expanded.ToArray());
        }
        return groups;
    }

    public static bool Matches(PhotoItem item, PhotoCullMetrics? metrics, string query) =>
        Matches(item, metrics, ExpandQueryGroups(query));

    public static bool Matches(PhotoItem item, PhotoCullMetrics? metrics, IReadOnlyList<string[]> groups)
    {
        if (groups.Count == 0) return true;

        foreach (var group in groups)
        {
            bool groupMatched = false;
            foreach (var term in group)
            {
                if (item.FileName.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                    (item.VirtualCopyName?.Contains(term, StringComparison.OrdinalIgnoreCase) ?? false) ||
                    item.CameraModel.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                    item.LensModel.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                    item.Keywords.Any(k => k.Contains(term, StringComparison.OrdinalIgnoreCase)) ||
                    (metrics?.Tags.Any(t => t.Contains(term, StringComparison.OrdinalIgnoreCase)) ?? false) ||
                    (!string.IsNullOrEmpty(metrics?.OcrText) && metrics.OcrText.Contains(term, StringComparison.OrdinalIgnoreCase)))
                {
                    groupMatched = true;
                    break;
                }
            }
            if (!groupMatched) return false;
        }
        return true;
    }

    public static int HammingDistanceHex(string hexA, string hexB)
    {
        if (string.IsNullOrWhiteSpace(hexA) || string.IsNullOrWhiteSpace(hexB)) return int.MaxValue;
        if (!ulong.TryParse(hexA, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out ulong a) ||
            !ulong.TryParse(hexB, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out ulong b))
            return int.MaxValue;
        return BitOperations.PopCount(a ^ b);
    }

    public static void MarkBurstBest(IReadOnlyList<PhotoItem> items, IReadOnlyDictionary<Guid, PhotoCullMetrics> metrics)
    {
        var candidates = items
            .Where(p => !p.IsVirtualCopy && metrics.TryGetValue(p.Id, out var m) && !string.IsNullOrEmpty(m.FeatureHex))
            .ToList();

        foreach (var m in metrics.Values) m.IsBurstBest = false;
        if (candidates.Count < 2) return;

        var visited = new HashSet<Guid>();
        for (int i = 0; i < candidates.Count; i++)
        {
            var anchor = candidates[i];
            if (!visited.Add(anchor.Id)) continue;
            var group = new List<PhotoItem> { anchor };
            var anchorHex = metrics[anchor.Id].FeatureHex;

            for (int j = i + 1; j < candidates.Count; j++)
            {
                var other = candidates[j];
                if (visited.Contains(other.Id)) continue;
                if (HammingDistanceHex(anchorHex, metrics[other.Id].FeatureHex) <= 10)
                {
                    visited.Add(other.Id);
                    group.Add(other);
                }
            }

            if (group.Count >= 2)
            {
                var best = group
                    .OrderByDescending(p => metrics[p.Id].EyesClosed ? -1000 : 0)
                    .ThenByDescending(p => metrics[p.Id].OverallScore)
                    .First();
                metrics[best.Id].IsBurstBest = true;
            }
        }
    }

    public static async Task<string> ExtractOcrTextAsync(string filePath, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(filePath) || !File.Exists(filePath)) return string.Empty;
        try
        {
            var engine = Windows.Media.Ocr.OcrEngine.TryCreateFromUserProfileLanguages();
            if (engine is null) return string.Empty;
            using var stream = File.OpenRead(filePath);
            using var ras = stream.AsRandomAccessStream();
            var decoder = await Windows.Graphics.Imaging.BitmapDecoder.CreateAsync(ras).AsTask(cancellationToken);
            uint maxDim = Math.Min(Windows.Media.Ocr.OcrEngine.MaxImageDimension, 2048u);
            var transform = new Windows.Graphics.Imaging.BitmapTransform();
            uint pw = decoder.PixelWidth;
            uint ph = decoder.PixelHeight;
            if (pw > maxDim || ph > maxDim)
            {
                double scale = (double)maxDim / Math.Max(pw, ph);
                transform.ScaledWidth = Math.Max(1u, (uint)Math.Round(pw * scale));
                transform.ScaledHeight = Math.Max(1u, (uint)Math.Round(ph * scale));
                transform.InterpolationMode = Windows.Graphics.Imaging.BitmapInterpolationMode.Linear;
            }
            var softwareBitmap = await decoder.GetSoftwareBitmapAsync(
                Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,
                Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,
                transform,
                Windows.Graphics.Imaging.ExifOrientationMode.RespectExifOrientation,
                Windows.Graphics.Imaging.ColorManagementMode.DoNotColorManage).AsTask(cancellationToken);
            using (softwareBitmap)
            {
                var result = await engine.RecognizeAsync(softwareBitmap).AsTask(cancellationToken);
                return result?.Text?.Trim() ?? string.Empty;
            }
        }
        catch
        {
            return string.Empty;
        }
    }
}
