using Phos.Core.Models;

namespace Phos.Core.Services;

public static class NativePhotoPlanner
{
    public sealed record PlanResult(
        EditParams Edits,
        string Summary,
        IReadOnlyList<string> ChangedParameters,
        string Source = "offline-planner");

    public static PlanResult Suggest(string instruction, EditParams baseline, IReadOnlyList<string>? detectedTags = null)
    {
        var edits = baseline.Clone();
        var changed = new List<string>();
        var notes = new List<string>();
        var text = instruction.Trim();

        bool Has(params string[] needles) =>
            needles.Any(n => text.Contains(n, StringComparison.OrdinalIgnoreCase));

        void Mark(string id)
        {
            if (!changed.Contains(id)) changed.Add(id);
        }

        if (Has("提亮", "亮一点", "太暗", "bright", "brighten", "exposure up"))
        {
            edits.Exposure = Math.Clamp(edits.Exposure + 0.55, -5, 5);
            Mark("exposure");
            notes.Add("提高曝光 +0.55 EV");
        }
        else if (Has("压暗", "暗一点", "太亮", "过曝", "darken", "exposure down"))
        {
            edits.Exposure = Math.Clamp(edits.Exposure - 0.50, -5, 5);
            Mark("exposure");
            notes.Add("压低曝光 -0.50 EV");
        }

        if (Has("高光", "过曝细节", "recover highlight", "highlights"))
        {
            edits.Highlights = Math.Clamp(edits.Highlights - 42, -100, 100);
            Mark("highlights");
            notes.Add("压回高光细节");
        }

        if (Has("阴影", "暗部", "提暗", "shadow", "lift"))
        {
            edits.Shadows = Math.Clamp(edits.Shadows + 36, -100, 100);
            Mark("shadows");
            notes.Add("提亮暗部细节");
        }

        if (Has("通透", "层次", "对比", "clarity", "contrast", "punch"))
        {
            edits.Contrast = Math.Clamp(edits.Contrast + 16, -100, 100);
            edits.Clarity = Math.Clamp(edits.Clarity + 18, -100, 100);
            edits.Dehaze = Math.Clamp(edits.Dehaze + 12, -100, 100);
            Mark("contrast");
            Mark("clarity");
            Mark("dehaze");
            notes.Add("增强通透度与反差");
        }

        if (Has("暖", "黄昏", "夕阳", "warm", "golden", "sunset"))
        {
            edits.Temperature = Math.Clamp(edits.Temperature + 14, -100, 100);
            edits.Vibrance = Math.Clamp(edits.Vibrance + 14, -100, 100);
            Mark("temperature");
            Mark("vibrance");
            notes.Add("渲染暖金夕阳氛围");
        }
        else if (Has("冷", "清冷", "蓝调", "cool", "cold", "teal"))
        {
            edits.Temperature = Math.Clamp(edits.Temperature - 14, -100, 100);
            Mark("temperature");
            notes.Add("调整为冷峻清冽色调");
        }

        if (Has("胶片", "复古", "日系", "电影", "film", "retro", "vintage", "kodak", "fuji"))
        {
            edits.Blacks = Math.Clamp(edits.Blacks + 14, -100, 100);
            edits.Grain = Math.Clamp(Math.Max(edits.Grain, 22), 0, 100);
            edits.GradeShadow = new ColorGrade { Hue = 215, Sat = 12 };
            edits.GradeHigh = new ColorGrade { Hue = 44, Sat = 16 };
            Mark("blacks");
            Mark("grain");
            notes.Add("加入胶片微颗粒与柔和暗角");
        }

        if (Has("黑白", "单色", "monochrome", "black and white", "b&w", "bw"))
        {
            edits.Mono = true;
            edits.Saturation = -100;
            edits.Contrast = Math.Clamp(edits.Contrast + 22, -100, 100);
            Mark("mono");
            Mark("saturation");
            Mark("contrast");
            notes.Add("转为高反差黑白摄影");
        }

        if (Has("人像", "肤色", "美颜", "皮肤", "portrait", "skin"))
        {
            edits.Shadows = Math.Clamp(edits.Shadows + 16, -100, 100);
            edits.Vibrance = Math.Clamp(edits.Vibrance + 10, -100, 100);
            Mark("shadows");
            Mark("vibrance");
            if (!edits.Masks.Any(m => m.Kind == MaskKind.FaceSkin))
            {
                edits.Masks.Add(new Mask
                {
                    Name = MaskKind.FaceSkin.Label(),
                    Kind = MaskKind.FaceSkin,
                    Adjust = new LocalAdjust
                    {
                        Exposure = 0.22,
                        Clarity = -18,
                        Temperature = 4
                    }
                });
                Mark("masks");
            }
            notes.Add("新建面部皮肤局部蒙版：柔肤提亮");
        }

        if (Has("蓝天", "天空", "云", "sky"))
        {
            if (!edits.Masks.Any(m => m.Kind == MaskKind.Sky))
            {
                edits.Masks.Add(new Mask
                {
                    Name = MaskKind.Sky.Label(),
                    Kind = MaskKind.Sky,
                    Adjust = new LocalAdjust
                    {
                        Exposure = -0.35,
                        Saturation = 16,
                        Dehaze = 14
                    }
                });
                Mark("masks");
            }
            notes.Add("新建天空蒙版：压暗增蓝与层次");
        }

        if (Has("夜景", "降噪", "高感", "噪点", "night", "denoise", "noise"))
        {
            edits.AiDenoise = Math.Clamp(Math.Max(edits.AiDenoise, 48), 0, 100);
            edits.AiDenoiseDetail = 55;
            Mark("aiDenoise");
            notes.Add("开启 AI 降噪 48");
        }

        if (Has("锐", "清晰", "sharp", "crisp", "detail"))
        {
            edits.Texture = Math.Clamp(edits.Texture + 18, -100, 100);
            edits.Sharpen = Math.Clamp(Math.Max(edits.Sharpen, 0.85), 0, 2);
            Mark("texture");
            Mark("sharpen");
            notes.Add("增强纹理清晰度与锐化");
        }

        if (changed.Count == 0)
        {
            bool isPortraitTag = detectedTags?.Any(t => t.Contains("portrait", StringComparison.OrdinalIgnoreCase) || t.Contains("人像", StringComparison.OrdinalIgnoreCase)) == true;
            edits.Exposure = Math.Clamp(edits.Exposure + 0.15, -5, 5);
            edits.Highlights = Math.Clamp(edits.Highlights - 18, -100, 100);
            edits.Shadows = Math.Clamp(edits.Shadows + 18, -100, 100);
            edits.Vibrance = Math.Clamp(edits.Vibrance + (isPortraitTag ? 8 : 14), -100, 100);
            Mark("exposure");
            Mark("highlights");
            Mark("shadows");
            Mark("vibrance");
            notes.Add("执行通用均衡优化：动态范围与自然饱和度");
        }

        string summary = string.Join("；", notes);
        return new PlanResult(edits, summary, changed);
    }
}
