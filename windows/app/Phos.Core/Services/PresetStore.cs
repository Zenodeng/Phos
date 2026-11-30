using Phos.Core.Models;
using System.Text;
using System.Text.Json;

namespace Phos.Core.Services;

public sealed record PresetLoadResult(IReadOnlyList<Preset> Presets, string? ErrorMessage);

public static class PresetStore
{
    public static IReadOnlyList<Preset> DefaultPresets()
    {
        var a = new EditParams { Contrast = 12, Clarity = 15, Vibrance = 12 };
        var b = new EditParams { Mono = true, Contrast = 18, Clarity = 20 };
        var c = new EditParams { Shadows = 35, Blacks = -10, Clarity = 10 };
        return new[]
        {
            new Preset { Name = "通透", Params = a, Builtin = true },
            new Preset { Name = "黑白", Params = b, Builtin = true },
            new Preset { Name = "提亮暗部", Params = c, Builtin = true }
        };
    }

    public static PresetLoadResult Load(string? filePath = null)
    {
        var path = filePath ?? AppPaths.PresetsFilePath;
        if (!File.Exists(path))
            return new PresetLoadResult(DefaultPresets(), null);

        try
        {
            var json = File.ReadAllText(path, Encoding.UTF8);
            var list = JsonSerializer.Deserialize<List<Preset>>(json, PhosJson.SerializerOptions);
            if (list is null)
                return new PresetLoadResult(DefaultPresets(), "预设文件无法读取，已保留原文件。可使用内置预设。");
            return new PresetLoadResult(list, null);
        }
        catch
        {
            return new PresetLoadResult(DefaultPresets(), "预设文件无法读取，已保留原文件。可使用内置预设。");
        }
    }

    public static bool Save(IEnumerable<Preset> presets, out string? error, string? filePath = null)
    {
        error = null;
        var path = filePath ?? AppPaths.PresetsFilePath;
        try
        {
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var json = JsonSerializer.Serialize(presets.ToList(), PhosJson.PrettyOptions);
            var tmp = path + ".tmp." + Guid.NewGuid().ToString("N");
            File.WriteAllText(tmp, json, new UTF8Encoding(false));
            File.Move(tmp, path, overwrite: true);
            return true;
        }
        catch (Exception ex)
        {
            error = ex.Message;
            return false;
        }
    }
}
