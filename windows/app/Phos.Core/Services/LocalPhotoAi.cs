using System.ComponentModel;
using System.Diagnostics;
using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Net.Sockets;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Phos.Core.Models;

namespace Phos.Core.Services;

public static class LocalPhotoAi
{
    public sealed record AdapterResolution(
        string? AdapterPath,
        string Source,
        string DisplayName,
        string? Version,
        bool Verified);

    private sealed record PreparedModel(string BaseModel, string Projector, string? Adapter, AdapterResolution AdapterInfo);
    public sealed record Suggestion(string Summary, EditParams Edits, IReadOnlyList<string> ChangedParameters, string Detail = "");

    private static readonly HashSet<string> ExcludedGlobalKeys = new(StringComparer.Ordinal)
    {
        "cropX", "cropY", "cropW", "cropH", "straighten", "perspectiveV", "perspectiveH",
        "bokehAmount", "bokehFocusDepth", "bokehFocusRange", "bokehHighlightBoost", "bokehCatEye",
        "clutStrength", "monoRed", "monoGreen", "monoBlue", "cameraProfileAmount",
        "filmPrintStrength", "filmPrintLatitude", "filmPrintDIR", "filmPrintPreFlash", "filmPrintWarmth"
    };

    private static readonly string[] GlobalKeys = ParameterDescriptor.All
        .Where(d => !ExcludedGlobalKeys.Contains(d.Id))
        .Select(d => d.Id)
        .ToArray();

    private static readonly Dictionary<string, (double Min, double Max, Action<LocalAdjust, double> Set)> LocalKeys = new(StringComparer.Ordinal)
    {
        ["exposure"] = (-4, 4, (a, v) => a.Exposure = v),
        ["contrast"] = (-100, 100, (a, v) => a.Contrast = v),
        ["highlights"] = (-100, 100, (a, v) => a.Highlights = v),
        ["shadows"] = (-100, 100, (a, v) => a.Shadows = v),
        ["whites"] = (-100, 100, (a, v) => a.Whites = v),
        ["blacks"] = (-100, 100, (a, v) => a.Blacks = v),
        ["temperature"] = (-100, 100, (a, v) => a.Temperature = v),
        ["tint"] = (-100, 100, (a, v) => a.Tint = v),
        ["saturation"] = (-100, 100, (a, v) => a.Saturation = v),
        ["texture"] = (-100, 100, (a, v) => a.Texture = v),
        ["clarity"] = (0, 100, (a, v) => a.Clarity = v),
        ["dehaze"] = (-100, 100, (a, v) => a.Dehaze = v),
        ["sharpen"] = (0, 100, (a, v) => a.Sharpen = v),
        ["denoise"] = (0, 100, (a, v) => a.Denoise = v)
    };

    private static readonly string[] HslBands = ["red", "orange", "yellow", "green", "aqua", "blue", "purple", "magenta"];
    private static readonly string[] CurveKeys = ["rgb", "luma", "red", "green", "blue"];
    private static readonly string[] GradeKeys = ["shadows", "midtones", "highlights"];
    private static readonly HashSet<string> BrightnessLocalKeys = new(StringComparer.Ordinal)
    {
        "exposure", "highlights", "shadows", "whites", "blacks"
    };

    private static string RuntimePath =>
        Path.Combine(AppContext.BaseDirectory, "ai-tools", "runtime", "llama-server.exe");

    private static readonly object ShaCacheLock = new();
    private static readonly Dictionary<string, (long Length, long LastWriteTicks, string Sha256)> ShaCache = new(StringComparer.OrdinalIgnoreCase);

    public static bool IsReady
    {
        get
        {
            try { return File.Exists(RuntimePath) && FindPrepared() != null; }
            catch { return false; }
        }
    }

    /// <summary>
    /// v4.9.1 Hot-Load Priority (mirroring LocalPhotoAI.swift):
    /// 1) PHOS_PHOTO_AI_ADAPTER env var (file or directory)
    /// 2) %LOCALAPPDATA%\Phos\AI\Adapter\ (user hot-loaded 36-layer QAT GGUF adapter)
    /// 3) %LOCALAPPDATA%\Phos\AI\Prepared\ (phos-e1-qat.gguf -> phos-p2-f32.gguf)
    /// 4) Bundled assets\PhotoAIAdapter\ (if GGUF adapter present)
    /// </summary>
    public static AdapterResolution ResolveAdapter(string? envOverridePath = null, string? userAdapterDir = null, string? preparedDir = null, string? bundledDir = null)
    {
        string? envRaw = envOverridePath ?? Environment.GetEnvironmentVariable("PHOS_PHOTO_AI_ADAPTER");
        string userDir = userAdapterDir ?? AppPaths.AiUserAdapterDirectory;
        string prepDir = preparedDir ?? AppPaths.AiPreparedDirectory;
        string bundDir = bundledDir ?? AppPaths.BundledPhotoAiAdapterDirectory;

        var candidates = new List<(string Path, string Source)>();
        if (!string.IsNullOrWhiteSpace(envRaw))
            candidates.Add((envRaw.Trim(), "env"));
        candidates.Add((userDir, "user"));
        candidates.Add((prepDir, "prepared"));
        candidates.Add((bundDir, "bundled"));

        foreach (var (candidate, source) in candidates)
        {
            if (File.Exists(candidate) && candidate.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase))
            {
                var dir = Path.GetDirectoryName(candidate)!;
                ValidateManifestIfPresent(dir, candidate, out string name, out string? version, out bool verified);
                return new AdapterResolution(candidate, source, string.IsNullOrEmpty(name) ? Path.GetFileName(candidate) : name, version, verified);
            }
            if (!Directory.Exists(candidate)) continue;

            string? gguf = FindGgufAdapterInDirectory(candidate);
            if (gguf is null) continue;

            ValidateManifestIfPresent(candidate, gguf, out string displayName, out string? ver, out bool ok);
            return new AdapterResolution(gguf, source, string.IsNullOrEmpty(displayName) ? Path.GetFileName(gguf) : displayName, ver, ok);
        }

        return new AdapterResolution(null, "none", "未安装", null, false);
    }

    private static string? FindGgufAdapterInDirectory(string dir)
    {
        string[] preferred = ["phos-e1-qat.gguf", "adapter.gguf", "phos-adapter.gguf", "phos-p2-f32.gguf"];
        foreach (var name in preferred)
        {
            var full = Path.Combine(dir, name);
            if (File.Exists(full)) return full;
        }
        return Directory.EnumerateFiles(dir, "*.gguf", SearchOption.TopDirectoryOnly)
            .FirstOrDefault(f =>
            {
                var fn = Path.GetFileName(f);
                return !fn.StartsWith("qwen", StringComparison.OrdinalIgnoreCase) &&
                       !fn.StartsWith("mmproj", StringComparison.OrdinalIgnoreCase);
            });
    }

    private static void ValidateManifestIfPresent(string dir, string ggufPath, out string name, out string? version, out bool verified)
    {
        name = string.Empty;
        version = null;
        verified = false;
        string manifestPath = Path.Combine(dir, "manifest.json");
        if (!File.Exists(manifestPath)) return;

        using var doc = JsonDocument.Parse(File.ReadAllText(manifestPath, Encoding.UTF8));
        var root = doc.RootElement;
        if (root.TryGetProperty("productionEligible", out var pe) && pe.ValueKind == JsonValueKind.False)
            throw new InvalidOperationException("该研究权重只输出修图方向，不能作为正式参数适配器加载。");

        if (root.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String)
            name = nEl.GetString() ?? string.Empty;
        if (root.TryGetProperty("version", out var vEl) && vEl.ValueKind == JsonValueKind.String)
            version = vEl.GetString();

        string? expectedSha = null;
        if (root.TryGetProperty("adapterGgufSHA256", out var gSha) && gSha.ValueKind == JsonValueKind.String)
            expectedSha = gSha.GetString();
        else if (root.TryGetProperty("ggufSHA256", out var gSha2) && gSha2.ValueKind == JsonValueKind.String)
            expectedSha = gSha2.GetString();

        if (!string.IsNullOrWhiteSpace(expectedSha))
        {
            var fi = new FileInfo(ggufPath);
            string fullPath = fi.FullName;
            string actual;
            lock (ShaCacheLock)
            {
                if (ShaCache.TryGetValue(fullPath, out var cached) &&
                    cached.Length == fi.Length &&
                    cached.LastWriteTicks == fi.LastWriteTimeUtc.Ticks)
                {
                    actual = cached.Sha256;
                }
                else
                {
                    using var fs = File.OpenRead(ggufPath);
                    actual = Convert.ToHexString(SHA256.HashData(fs));
                    ShaCache[fullPath] = (fi.Length, fi.LastWriteTimeUtc.Ticks, actual);
                }
            }
            if (!string.Equals(actual, expectedSha.Trim(), StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("微调适配器 GGUF 校验失败（SHA-256 不匹配），请重新运行更新脚本。");
            verified = true;
        }
    }

    private static PreparedModel? FindPrepared()
    {
        string root = AppPaths.AiPreparedDirectory;
        string baseModel = Path.Combine(root, "qwen3vl-4b-q4km.gguf");
        string projector = Path.Combine(root, "mmproj-f16.gguf");
        if (!File.Exists(baseModel) || !File.Exists(projector)) return null;
        var adapter = ResolveAdapter();
        return new PreparedModel(baseModel, projector, adapter.AdapterPath, adapter);
    }

    // =========================================================================
    // v4.9.1 Intent Policy & Protected-Parameter Guardrails
    // =========================================================================

    public static void ValidateCapabilityRequest(string instruction)
    {
        var clauses = SplitClauses(instruction);
        string[] negPrefixes = ["不要", "不需要", "不使用", "禁止", "别用"];
        string[] forbiddenPatterns =
        [
            "生成式填充",
            "生成式扩图",
            "(?:替换|换成|换掉).{0,10}(?:天空|星空|背景)",
            "(?:天空|星空|背景).{0,6}(?:替换|换成|换掉)",
            "添加原图不存在",
            "(?:移除|删除|去掉).{0,12}(?:路人|人物|物体).{0,12}(?:补齐|补全|填充)"
        ];

        foreach (var raw in clauses)
        {
            var clause = raw.Trim();
            if (negPrefixes.Any(p => clause.StartsWith(p, StringComparison.OrdinalIgnoreCase))) continue;
            if (forbiddenPatterns.Any(pat => Regex.IsMatch(clause, pat, RegexOptions.IgnoreCase)))
                throw new InvalidOperationException("Phos 仅支持参数修图，不支持生成式填充、移除并重绘或添加物体。已保留原图与现有编辑，请改为描述光线、色彩或构图方向。");
        }
    }

    public static void ValidateExplicitNumericRequest(string instruction)
    {
        var rx = new Regex(@"曝光\s*(?:严格\s*)?(?:设置为|设为|设到|调至|调到)\s*([+\-−]?[0-9]+(?:\.[0-9]+)?)\s*(?:EV)?", RegexOptions.IgnoreCase);
        foreach (Match m in rx.Matches(instruction))
        {
            string numText = m.Groups[1].Value.Replace('−', '-');
            if (!double.TryParse(numText, NumberStyles.Float, CultureInfo.InvariantCulture, out double value)) continue;
            string before = instruction[..m.Index];
            string prefix = SplitClauses(before).LastOrDefault() ?? string.Empty;
            if (new[] { "不要", "避免", "别把", "不必", "不需要" }.Any(n => prefix.Contains(n, StringComparison.Ordinal))) continue;
            bool isLocal = prefix.Contains("局部", StringComparison.Ordinal);
            double min = isLocal ? -4.0 : -5.0, max = isLocal ? 4.0 : 5.0;
            if (value < min || value > max)
                throw new InvalidOperationException($"曝光 {value} EV 超出支持范围 {min}…{max} EV，未修改任何参数。");
        }
    }

    public static string? ExclusiveSlider(string instruction)
    {
        var clauses = SplitClauses(instruction).Select(c => c.Trim()).Where(c => c.Length > 0).ToList();
        foreach (var id in GlobalKeys)
        {
            var d = ParameterDescriptor.Named(id);
            string pat = $"(?:只把|仅把|只将|仅将)(?:全局|整体)?{Regex.Escape(d.Label)}(?:设置为|设为|调到|调至)\\s*[-+]?\\d+(?:\\.\\d+)?(?:\\s*EV)?\\s*$";
            int idx = clauses.FindIndex(c => Regex.IsMatch(c, pat, RegexOptions.IgnoreCase));
            if (idx >= 0)
            {
                bool allRestPreserve = true;
                for (int i = 0; i < clauses.Count; i++)
                {
                    if (i == idx) continue;
                    string c = clauses[i];
                    if (!(c.Contains("保持不变") || c.Contains("保持原样") || c.Contains("全部保持") ||
                          c.Contains("不要新增蒙版") || c.Contains("不加蒙版")))
                    {
                        allRestPreserve = false;
                        break;
                    }
                }
                if (allRestPreserve) return id;
            }
        }
        return null;
    }

    public static HashSet<string> PreservedGlobalSliders(string instruction)
    {
        var locked = new HashSet<string>(StringComparer.Ordinal);
        string[] lockWords = ["不变", "不改变", "不调整", "不要修改", "别动", "不要动", "保持原样", "保持现有", "保留原有", "保留当前", "保留已有"];
        foreach (var c in SplitClauses(instruction))
        {
            if (!lockWords.Any(w => c.Contains(w, StringComparison.OrdinalIgnoreCase))) continue;
            if (c.Contains("白平衡", StringComparison.Ordinal) || c.Contains("white balance", StringComparison.OrdinalIgnoreCase))
            {
                locked.Add("temperature");
                locked.Add("tint");
            }
            foreach (var id in GlobalKeys)
            {
                var d = ParameterDescriptor.Named(id);
                if (c.Contains(d.Label, StringComparison.OrdinalIgnoreCase) || c.Contains(d.Id, StringComparison.OrdinalIgnoreCase))
                    locked.Add(id);
            }
        }
        return locked;
    }

    public static Dictionary<string, HashSet<string>> PreservedAdvancedFields(string instruction)
    {
        var locks = new Dictionary<string, HashSet<string>>(StringComparer.Ordinal);
        string[] lockWords = ["不变", "不改变", "不调整", "不要修改", "别动", "不要动", "不使用", "禁用"];
        var groups = new (string Key, string Word, (string Field, string Label)[] Names)[]
        {
            ("curves", "曲线", [("luma", "亮度曲线"), ("rgb", "RGB曲线"), ("red", "红色曲线"), ("green", "绿色曲线"), ("blue", "蓝色曲线")]),
            ("hsl", "HSL", [("red", "红色"), ("orange", "橙色"), ("yellow", "黄色"), ("green", "绿色"), ("aqua", "青色"), ("blue", "蓝色"), ("purple", "紫色"), ("magenta", "洋红")]),
            ("grading", "分级", [("shadows", "阴影"), ("midtones", "中间调"), ("highlights", "高光")])
        };

        foreach (var c in SplitClauses(instruction))
        {
            if (!lockWords.Any(w => c.Contains(w, StringComparison.OrdinalIgnoreCase))) continue;
            foreach (var (key, word, names) in groups)
            {
                if (!c.Contains(word, StringComparison.OrdinalIgnoreCase)) continue;
                var selected = names.Where(n => c.Contains(n.Label, StringComparison.OrdinalIgnoreCase)).Select(n => n.Field).ToList();
                if (!locks.TryGetValue(key, out var set)) locks[key] = set = new HashSet<string>(StringComparer.Ordinal);
                foreach (var f in selected.Count > 0 ? selected : names.Select(n => n.Field)) set.Add(f);
            }
        }
        return locks;
    }

    private static string[] SplitClauses(string instruction) =>
        instruction.Split(['，', ',', '；', ';', '。', '\n', '\r'], StringSplitOptions.RemoveEmptyEntries);

    public static async Task<Suggestion> SuggestAsync(byte[] jpeg, string instruction, EditParams baseline, CancellationToken cancellation)
    {
        ValidateCapabilityRequest(instruction);
        ValidateExplicitNumericRequest(instruction);

        if (FindPrepared() is not { } model || !File.Exists(RuntimePath))
            throw new InvalidOperationException("The local Qwen3-VL model or projector is missing.");
        if (jpeg.Length is 0 or > 2_000_000 || string.IsNullOrWhiteSpace(instruction) || instruction.Length > 2000)
            throw new InvalidOperationException("The photo or instruction exceeds the supported size.");

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        timeout.CancelAfter(TimeSpan.FromMinutes(3));
        var token = timeout.Token;
        int port = FindLocalPort();
        string key = Convert.ToHexString(RandomNumberGenerator.GetBytes(24));
        using var process = Process.Start(ServerOptions(model, port, key))
            ?? throw new InvalidOperationException("Could not start the local photo model.");
        using var processLifetime = token.Register(() => Stop(process));
        process.ErrorDataReceived += (_, _) => { };
        process.OutputDataReceived += (_, _) => { };
        process.BeginErrorReadLine();
        process.BeginOutputReadLine();

        try
        {
            using var client = new HttpClient(new SocketsHttpHandler { UseProxy = false, AllowAutoRedirect = false })
            {
                BaseAddress = new Uri($"http://127.0.0.1:{port}/"),
                Timeout = Timeout.InfiniteTimeSpan
            };
            client.DefaultRequestHeaders.Authorization = new AuthenticationHeaderValue("Bearer", key);
            await WaitForServerAsync(client, process, token).ConfigureAwait(false);

            var schema = BuildScopedSchema(instruction);
            string prompt = BuildPrompt(instruction, baseline);
            string feedback = string.Empty;
            Exception? lastError = null;

            // 2-attempt validation & self-repair budget (matching v4.9.1 PhotoAIRequestBudget)
            for (int attempt = 0; attempt < 2; attempt++)
            {
                var body = new
                {
                    model = "phos-local",
                    messages = new[]
                    {
                        new
                        {
                            role = "user",
                            content = new object[]
                            {
                                new { type = "text", text = prompt + feedback },
                                new { type = "image_url", image_url = new { url = "data:image/jpeg;base64," + Convert.ToBase64String(jpeg) } }
                            }
                        }
                    },
                    temperature = 0,
                    max_tokens = 1400,
                    response_format = new
                    {
                        type = "json_schema",
                        json_schema = new { name = "phos_edit", schema, strict = true }
                    }
                };
                using var response = await client.PostAsJsonAsync("v1/chat/completions", body, token).ConfigureAwait(false);
                response.EnsureSuccessStatusCode();
                await using var stream = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
                using var json = await JsonDocument.ParseAsync(stream, cancellationToken: token).ConfigureAwait(false);
                var choices = json.RootElement.GetProperty("choices");
                if (choices.GetArrayLength() == 0 || choices[0].GetProperty("message").GetProperty("content").GetString() is not { } responseText)
                    throw new InvalidOperationException("The local model returned no edit suggestion.");

                try
                {
                    return ParseSuggestion(responseText, baseline, instruction);
                }
                catch (InvalidOperationException ex)
                {
                    lastError = ex;
                    feedback = $"\nYour previous output failed validation: {ex.Message} Return a corrected complete JSON plan without touching protected parameters.";
                }
            }
            throw lastError ?? new InvalidOperationException("模型建议未通过校验。");
        }
        finally
        {
            Stop(process);
        }
    }

    private static int FindLocalPort()
    {
        var listener = new TcpListener(IPAddress.Loopback, 0);
        listener.Start();
        try { return ((IPEndPoint)listener.LocalEndpoint).Port; }
        finally { listener.Stop(); }
    }

    private static ProcessStartInfo ServerOptions(PreparedModel model, int port, string key)
    {
        var result = new ProcessStartInfo
        {
            FileName = RuntimePath,
            WorkingDirectory = Path.GetDirectoryName(RuntimePath)!,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardError = true,
            RedirectStandardOutput = true
        };
        foreach (string name in result.Environment.Keys.Where(name => name.StartsWith("LLAMA_", StringComparison.OrdinalIgnoreCase)).ToArray())
            result.Environment.Remove(name);
        string threads = Math.Clamp(Environment.ProcessorCount / 2, 2, 8).ToString(CultureInfo.InvariantCulture);
        var args = new List<string>
        {
            "--host", "127.0.0.1", "--port", port.ToString(CultureInfo.InvariantCulture),
            "--api-key", key, "--model", model.BaseModel, "--mmproj", model.Projector
        };
        if (!string.IsNullOrEmpty(model.Adapter))
        {
            args.Add("--lora");
            args.Add(model.Adapter);
        }
        args.AddRange([
            "--alias", "phos-local", "--reasoning", "off", "--no-webui", "--gpu-layers", "0", "--parallel", "1",
            "--ctx-size", "4096", "--threads", threads, "--image-min-tokens", "64", "--image-max-tokens", "256", "--no-warmup"
        ]);
        foreach (string arg in args) result.ArgumentList.Add(arg);
        return result;
    }

    private static async Task WaitForServerAsync(HttpClient client, Process process, CancellationToken cancellation)
    {
        var timer = Stopwatch.StartNew();
        while (timer.Elapsed < TimeSpan.FromSeconds(70))
        {
            cancellation.ThrowIfCancellationRequested();
            if (process.HasExited) throw new InvalidOperationException("The local model could not load the prepared GGUF files.");
            try
            {
                using var pingTimeout = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
                pingTimeout.CancelAfter(TimeSpan.FromSeconds(2));
                using var response = await client.GetAsync("health", pingTimeout.Token).ConfigureAwait(false);
                if (response.IsSuccessStatusCode && !process.HasExited) return;
            }
            catch (HttpRequestException) { }
            catch (OperationCanceledException) when (!cancellation.IsCancellationRequested) { }
            await Task.Delay(400, cancellation).ConfigureAwait(false);
        }
        throw new InvalidOperationException("The local model took too long to start.");
    }

    private static void Stop(Process process)
    {
        try
        {
            if (!process.HasExited)
            {
                process.Kill(entireProcessTree: true);
                process.WaitForExit(2000);
            }
        }
        catch (InvalidOperationException) { }
        catch (Win32Exception) { }
    }

    private static string BuildPrompt(string instruction, EditParams baseline)
    {
        var existing = GlobalKeys.ToDictionary(id => id, id => ParameterDescriptor.Named(id).Get(baseline));
        var locked = PreservedGlobalSliders(instruction);
        string lockNote = locked.Count > 0 ? $"Protected sliders (DO NOT modify): {string.Join(", ", locked)}.\n" : string.Empty;
        return $"""
            You are Phos, a local photo editor. Study the supplied image and the user's request.
            Return JSON with a brief summary in the user's language, absolute slider values in "adjustments", optional "masks" (max 4), and optional "curves", "hsl", "grading".
            Only include supported sliders that should change. Preserve all other existing photo edits.
            {lockNote}Exposure is in EV. Do not claim to have changed pixels.
            Current values: {JsonSerializer.Serialize(existing)}
            User request: {instruction.Trim()}
            """;
    }

    internal static Dictionary<string, object> BuildScopedSchema(string instruction)
    {
        var exclusive = ExclusiveSlider(instruction);
        var lockedSliders = PreservedGlobalSliders(instruction);
        var lockedAdv = PreservedAdvancedFields(instruction);
        bool forbidMasks = instruction.Contains("不要新增蒙版", StringComparison.Ordinal) ||
                           instruction.Contains("不加蒙版", StringComparison.Ordinal) ||
                           exclusive is not null;

        IEnumerable<string> allowedGlobal = exclusive is not null
            ? [exclusive]
            : GlobalKeys.Where(k => !lockedSliders.Contains(k));

        var adjProps = allowedGlobal.ToDictionary(id => id, id =>
        {
            var d = ParameterDescriptor.Named(id);
            return (object)new { type = "number", minimum = d.Min, maximum = d.Max };
        });

        var localAdjProps = LocalKeys.ToDictionary(kv => kv.Key, kv =>
            (object)new { type = "number", minimum = kv.Value.Min, maximum = kv.Value.Max });

        var properties = new Dictionary<string, object>
        {
            ["summary"] = new { type = "string", maxLength = 200 },
            ["adjustments"] = new { type = "object", properties = adjProps, additionalProperties = false },
            ["masks"] = new
            {
                type = "array",
                maxItems = forbidMasks ? 0 : 4,
                items = new
                {
                    type = "object",
                    properties = new Dictionary<string, object>
                    {
                        ["kind"] = new { type = "string", @enum = new[] { "person", "subject", "foreground", "linear", "radial", "luminanceRange" } },
                        ["name"] = new { type = "string", maxLength = 80 },
                        ["target"] = new { type = "string", @enum = new[] { "subject", "background", "highlights", "shadows", "region" } },
                        ["brightness"] = new { type = "string", @enum = new[] { "brighten", "darken", "unchanged" } },
                        ["inverted"] = new { type = "boolean" },
                        ["geometry"] = new
                        {
                            type = "object",
                            additionalProperties = new { type = "number", minimum = 0, maximum = 1 }
                        },
                        ["adjustments"] = new { type = "object", properties = localAdjProps, additionalProperties = false }
                    },
                    required = new[] { "kind", "adjustments" },
                    additionalProperties = false
                }
            }
        };

        if (exclusive is null)
        {
            var hslAllowed = HslBands.Where(b => !(lockedAdv.TryGetValue("hsl", out var hs) && hs.Contains(b))).ToArray();
            if (hslAllowed.Length > 0)
            {
                var bandObj = new
                {
                    type = "object",
                    properties = new
                    {
                        hue = new { type = "number", minimum = -60, maximum = 60 },
                        sat = new { type = "number", minimum = -100, maximum = 100 },
                        lum = new { type = "number", minimum = -100, maximum = 100 }
                    },
                    additionalProperties = false
                };
                properties["hsl"] = new
                {
                    type = "object",
                    properties = hslAllowed.ToDictionary(b => b, _ => (object)bandObj),
                    additionalProperties = false
                };
            }

            var gradeAllowed = GradeKeys.Where(g => !(lockedAdv.TryGetValue("grading", out var gs) && gs.Contains(g))).ToArray();
            if (gradeAllowed.Length > 0)
            {
                var gradeObj = new
                {
                    type = "object",
                    properties = new
                    {
                        hue = new { type = "number", minimum = 0, maximum = 360 },
                        sat = new { type = "number", minimum = 0, maximum = 100 },
                        lum = new { type = "number", minimum = -100, maximum = 100 }
                    },
                    additionalProperties = false
                };
                properties["grading"] = new
                {
                    type = "object",
                    properties = gradeAllowed.ToDictionary(g => g, _ => (object)gradeObj),
                    additionalProperties = false
                };
            }

            var curveAllowed = CurveKeys.Where(c => !(lockedAdv.TryGetValue("curves", out var cs) && cs.Contains(c))).ToArray();
            if (curveAllowed.Length > 0)
            {
                var curveArr = new
                {
                    type = "array",
                    minItems = 2,
                    maxItems = 9,
                    items = new { type = "array", minItems = 2, maxItems = 2, items = new { type = "number", minimum = 0, maximum = 1 } }
                };
                properties["curves"] = new
                {
                    type = "object",
                    properties = curveAllowed.ToDictionary(c => c, _ => (object)curveArr),
                    additionalProperties = false
                };
            }
        }

        return new Dictionary<string, object>
        {
            ["type"] = "object",
            ["properties"] = properties,
            ["required"] = new[] { "summary", "adjustments" },
            ["additionalProperties"] = false
        };
    }

    public static Suggestion ParseSuggestion(string text, EditParams baseline, string instruction = "")
    {
        if (Encoding.UTF8.GetByteCount(text) > 40_000)
            throw new InvalidOperationException("The model returned an oversized suggestion.");

        string cleaned = text.Trim();
        if (cleaned.StartsWith("```", StringComparison.Ordinal))
        {
            int firstNl = cleaned.IndexOf('\n');
            int lastFence = cleaned.LastIndexOf("```", StringComparison.Ordinal);
            if (firstNl > 0 && lastFence > firstNl)
                cleaned = cleaned[(firstNl + 1)..lastFence].Trim();
        }

        using var json = JsonDocument.Parse(cleaned);
        var root = json.RootElement;
        string? summary = root.GetProperty("summary").GetString();
        if (string.IsNullOrWhiteSpace(summary) || summary.Length > 1000)
            throw new InvalidOperationException("The model returned an invalid summary.");

        var exclusive = string.IsNullOrWhiteSpace(instruction) ? null : ExclusiveSlider(instruction);
        var lockedSliders = string.IsNullOrWhiteSpace(instruction) ? new HashSet<string>() : PreservedGlobalSliders(instruction);
        var lockedAdv = string.IsNullOrWhiteSpace(instruction) ? new Dictionary<string, HashSet<string>>() : PreservedAdvancedFields(instruction);
        bool forbidMasks = !string.IsNullOrWhiteSpace(instruction) &&
                           (instruction.Contains("不要新增蒙版", StringComparison.Ordinal) || instruction.Contains("不加蒙版", StringComparison.Ordinal));

        var edits = baseline.Clone();
        var changed = new List<string>();
        var details = new List<string>();

        // 1. Global slider adjustments
        if (root.TryGetProperty("adjustments", out var adjEl) && adjEl.ValueKind == JsonValueKind.Object)
        {
            foreach (var adjustment in adjEl.EnumerateObject())
            {
                if (!GlobalKeys.Contains(adjustment.Name, StringComparer.Ordinal))
                    throw new InvalidOperationException($"Unsupported slider: {adjustment.Name}");
                var descriptor = ParameterDescriptor.Named(adjustment.Name);
                if (!adjustment.Value.TryGetDouble(out double value) || !double.IsFinite(value) ||
                    value < descriptor.Min || value > descriptor.Max)
                    throw new InvalidOperationException($"Out-of-range slider: {adjustment.Name}");
                double cur = descriptor.Get(edits);
                if (Math.Abs(value - cur) <= 1e-8) continue;
                if (exclusive is not null && !string.Equals(adjustment.Name, exclusive, StringComparison.Ordinal))
                    throw new InvalidOperationException($"本次明确只允许调整 {exclusive}，禁止修改 {adjustment.Name}。");
                if (lockedSliders.Contains(adjustment.Name))
                    throw new InvalidOperationException($"用户要求保持 {descriptor.Label} 不变。");
                descriptor.Set(edits, value);
                changed.Add(descriptor.Label);
            }
        }

        // 2. Curves
        if (root.TryGetProperty("curves", out var curvesEl) && curvesEl.ValueKind == JsonValueKind.Object)
        {
            var touchedCurves = new List<string>();
            foreach (var chProp in curvesEl.EnumerateObject())
            {
                if (!CurveKeys.Contains(chProp.Name, StringComparer.Ordinal))
                    throw new InvalidOperationException($"Unsupported curve channel: {chProp.Name}");
                if (exclusive is not null || (lockedAdv.TryGetValue("curves", out var cs) && cs.Contains(chProp.Name)))
                    throw new InvalidOperationException("用户要求保持该曲线不变。");
                var pts = new List<double[]>();
                foreach (var pt in chProp.Value.EnumerateArray())
                {
                    if (pt.GetArrayLength() != 2) throw new InvalidOperationException("曲线控制点无效。");
                    double x = pt[0].GetDouble(), y = pt[1].GetDouble();
                    if (!double.IsFinite(x) || !double.IsFinite(y) || x < 0 || x > 1 || y < 0 || y > 1)
                        throw new InvalidOperationException("曲线控制点超出范围。");
                    pts.Add([x, y]);
                }
                if (pts.Count < 2 || pts.Count > 9 || pts[0][0] != 0 || pts[^1][0] != 1)
                    throw new InvalidOperationException("曲线端点必须从 0 到 1。");
                for (int i = 1; i < pts.Count; i++)
                {
                    if (pts[i][0] - pts[i - 1][0] < 0.006 || pts[i][1] < pts[i - 1][1])
                        throw new InvalidOperationException("曲线必须按横坐标递增，且不能反转影调。");
                }
                var curve = new ToneCurve(pts);
                switch (chProp.Name)
                {
                    case "rgb": edits.Curve = curve; break;
                    case "luma": edits.LumaCurve = curve; break;
                    case "red": edits.CurveR = curve; break;
                    case "green": edits.CurveG = curve; break;
                    case "blue": edits.CurveB = curve; break;
                }
                touchedCurves.Add(chProp.Name);
            }
            if (touchedCurves.Count > 0)
            {
                changed.Add("曲线");
                details.Add("曲线 " + string.Join("、", touchedCurves));
            }
        }

        // 3. HSL
        if (root.TryGetProperty("hsl", out var hslEl) && hslEl.ValueKind == JsonValueKind.Object)
        {
            var touchedBands = new List<string>();
            foreach (var bandProp in hslEl.EnumerateObject())
            {
                int idx = Array.IndexOf(HslBands, bandProp.Name);
                if (idx < 0) throw new InvalidOperationException($"不支持的 HSL 分区：{bandProp.Name}");
                if (exclusive is not null || (lockedAdv.TryGetValue("hsl", out var hs) && hs.Contains(bandProp.Name)))
                    throw new InvalidOperationException("用户要求保持该 HSL 分区不变。");
                var b = edits.Hsl[idx];
                foreach (var kv in bandProp.Value.EnumerateObject())
                {
                    double v = kv.Value.GetDouble();
                    if (!double.IsFinite(v)) throw new InvalidOperationException("HSL 数值无效。");
                    switch (kv.Name)
                    {
                        case "hue" when v is >= -60 and <= 60: b.Hue = v; break;
                        case "sat" when v is >= -100 and <= 100: b.Sat = v; break;
                        case "lum" when v is >= -100 and <= 100: b.Lum = v; break;
                        default: throw new InvalidOperationException($"HSL 字段或数值超出范围：{kv.Name}");
                    }
                }
                edits.Hsl[idx] = b;
                touchedBands.Add(bandProp.Name);
            }
            if (touchedBands.Count > 0)
            {
                changed.Add("HSL");
                details.Add("HSL " + string.Join("、", touchedBands));
            }
        }

        // 4. Color Grading
        if (root.TryGetProperty("grading", out var gradeEl) && gradeEl.ValueKind == JsonValueKind.Object)
        {
            var touchedGrades = new List<string>();
            foreach (var gProp in gradeEl.EnumerateObject())
            {
                if (!GradeKeys.Contains(gProp.Name, StringComparer.Ordinal))
                    throw new InvalidOperationException($"不支持的颜色分级：{gProp.Name}");
                if (exclusive is not null || (lockedAdv.TryGetValue("grading", out var gs) && gs.Contains(gProp.Name)))
                    throw new InvalidOperationException("用户要求保持该颜色分级不变。");
                var target = gProp.Name switch { "shadows" => edits.GradeShadow, "midtones" => edits.GradeMid, _ => edits.GradeHigh };
                foreach (var kv in gProp.Value.EnumerateObject())
                {
                    double v = kv.Value.GetDouble();
                    if (!double.IsFinite(v)) throw new InvalidOperationException("颜色分级数值无效。");
                    switch (kv.Name)
                    {
                        case "hue" when v is >= 0 and <= 360: target.Hue = v; break;
                        case "sat" when v is >= 0 and <= 100: target.Sat = v; break;
                        case "lum" when v is >= -100 and <= 100: target.Lum = v; break;
                        default: throw new InvalidOperationException($"颜色分级字段或数值超出范围：{kv.Name}");
                    }
                }
                touchedGrades.Add(gProp.Name);
            }
            if (touchedGrades.Count > 0)
            {
                changed.Add("颜色分级");
                details.Add("颜色分级 " + string.Join("、", touchedGrades));
            }
        }

        // 5. Masks (canonicalized & brightness-direction validated)
        if (root.TryGetProperty("masks", out var masksEl) && masksEl.ValueKind == JsonValueKind.Array)
        {
            int count = masksEl.GetArrayLength();
            if (count > 4) throw new InvalidOperationException("模型建议蒙版数量超过上限 (4)。");
            if (count > 0 && (forbidMasks || exclusive is not null))
                throw new InvalidOperationException("用户要求不要新增蒙版。");

            foreach (var mEl in masksEl.EnumerateArray())
            {
                string kindStr = mEl.GetProperty("kind").GetString() ?? "";
                MaskKind kind = kindStr switch
                {
                    "person" => MaskKind.Person,
                    "subject" => MaskKind.Subject,
                    "foreground" => MaskKind.Foreground,
                    "linear" => MaskKind.Linear,
                    "radial" => MaskKind.Radial,
                    "luminanceRange" => MaskKind.LuminanceRange,
                    _ => throw new InvalidOperationException($"模型提出了不支持的蒙版：{kindStr}")
                };
                string? target = mEl.TryGetProperty("target", out var tEl) && tEl.ValueKind == JsonValueKind.String ? tEl.GetString() : null;
                string? brightness = mEl.TryGetProperty("brightness", out var bEl) && bEl.ValueKind == JsonValueKind.String ? bEl.GetString() : null;
                bool inverted = mEl.TryGetProperty("inverted", out var invEl) && invEl.ValueKind == JsonValueKind.True;
                string? name = mEl.TryGetProperty("name", out var nEl) && nEl.ValueKind == JsonValueKind.String ? nEl.GetString() : null;

                if (target is "subject" or "background") inverted = target == "background";

                var mask = new Mask
                {
                    Kind = kind,
                    Name = "AI · " + (string.IsNullOrWhiteSpace(name) ? kind.Label() : name.Trim()),
                    Inverted = inverted,
                    GradientVersion = kind == MaskKind.Linear ? 2 : 1
                };

                if (target is "highlights" or "shadows" && kind == MaskKind.LuminanceRange)
                {
                    mask.Inverted = false;
                    mask.LumLow = target == "highlights" ? 0.65 : 0.0;
                    mask.LumHigh = target == "highlights" ? 1.0 : 0.35;
                    mask.LumSoft = 0.15;
                }
                else if (mEl.TryGetProperty("geometry", out var gEl) && gEl.ValueKind == JsonValueKind.Object)
                {
                    double GetG(string k, double def) => gEl.TryGetProperty(k, out var v) && v.TryGetDouble(out var d) ? Math.Clamp(d, 0, 1) : def;
                    mask.X0 = GetG("x0", mask.X0);
                    mask.Y0 = GetG("y0", mask.Y0);
                    mask.X1 = GetG("x1", mask.X1);
                    mask.Y1 = GetG("y1", mask.Y1);
                    mask.Feather = GetG("feather", mask.Feather);
                    if (kind == MaskKind.Radial)
                    {
                        mask.RadiusX = Math.Max(0.01, GetG("radiusX", 0.3));
                        mask.RadiusY = Math.Max(0.01, GetG("radiusY", 0.3));
                        mask.Radius = (mask.RadiusX.Value + mask.RadiusY.Value) * 0.5;
                    }
                    mask.LumLow = GetG("lumLow", mask.LumLow);
                    mask.LumHigh = Math.Max(mask.LumLow, GetG("lumHigh", mask.LumHigh));
                    mask.LumSoft = GetG("lumSoft", mask.LumSoft);
                }

                if (mEl.TryGetProperty("adjustments", out var laEl) && laEl.ValueKind == JsonValueKind.Object)
                {
                    foreach (var la in laEl.EnumerateObject())
                    {
                        if (!LocalKeys.TryGetValue(la.Name, out var spec))
                            throw new InvalidOperationException($"不支持的局部调整：{la.Name}");
                        double v = la.Value.GetDouble();
                        if (!double.IsFinite(v) || v < spec.Min || v > spec.Max)
                            throw new InvalidOperationException($"局部调整 {la.Name} 超出范围。");
                        if (BrightnessLocalKeys.Contains(la.Name) && brightness is not null)
                        {
                            if (brightness == "unchanged" && Math.Abs(v) > 1e-6)
                                throw new InvalidOperationException("蒙版声称不改变明暗，却返回了影调修改。");
                            if (brightness == "brighten") v = Math.Abs(v);
                            if (brightness == "darken") v = -Math.Abs(v);
                        }
                        spec.Set(mask.Adjust, v);
                    }
                }

                if (!mask.Adjust.IsNeutral)
                {
                    edits.Masks.Add(mask);
                    if (!changed.Contains("蒙版")) changed.Add("蒙版");
                    details.Add(mask.Name);
                }
            }
        }

        return new Suggestion(summary.Trim(), edits, changed, string.Join(" · ", details));
    }
}
