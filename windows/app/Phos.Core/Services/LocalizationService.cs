using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Phos.Core.Services;

public sealed class LocalizationService
{
    public static LocalizationService Shared { get; } = new();

    private Dictionary<string, string> _enMap = new(StringComparer.Ordinal);
    private List<(string Template, Regex Regex, string Translation)> _templateRules = new();
    private string _choice = "system";

    public event Action? LanguageChanged;

    public IReadOnlyDictionary<string, string> EnglishCatalog => _enMap;

    public string Choice
    {
        get => _choice;
        private set
        {
            if (_choice == value) return;
            _choice = value;
            LanguageChanged?.Invoke();
        }
    }

    public bool IsEnglish =>
        Choice switch
        {
            "en" => true,
            "zh-Hans" => false,
            _ => !CultureInfo.CurrentUICulture.Name.StartsWith("zh", StringComparison.OrdinalIgnoreCase)
        };

    public string LocaleCode => IsEnglish ? "en" : "zh-Hans";

    public LocalizationService()
    {
        TryLoadFromPath(AppPaths.LocalizationPath);
    }

    public void LoadFromPath(string path)
    {
        TryLoadFromPath(path);
    }

    private void TryLoadFromPath(string path)
    {
        if (!File.Exists(path)) return;
        try
        {
            var json = File.ReadAllText(path);
            var map = JsonSerializer.Deserialize<Dictionary<string, string>>(json);
            if (map is null) return;
            _enMap = map;
            _templateRules = map
                .Where(kv => kv.Key.Contains("{0}", StringComparison.Ordinal))
                .Select(kv => (kv.Key, BuildTemplateRegex(kv.Key), kv.Value))
                .OrderByDescending(x => x.Key.Length)
                .ToList();
        }
        catch
        {
            // Keep prior map if file is temporarily inaccessible.
        }
    }

    public void SelectLanguage(string choice)
    {
        var normalized = choice switch
        {
            "en" => "en",
            "zh-Hans" => "zh-Hans",
            _ => "system"
        };
        Choice = normalized;
    }

    public string Translate(string zhText)
    {
        if (string.IsNullOrEmpty(zhText) || !IsEnglish) return zhText;

        if (_enMap.TryGetValue(zhText, out var direct))
            return direct;

        // Prefix rules matching Localization.swift
        if (zhText.StartsWith("复位", StringComparison.Ordinal) && zhText.Length > 2)
        {
            var rest = zhText.Substring(2);
            return "Reset " + Translate(rest);
        }
        if (zhText.StartsWith("启用蒙版：", StringComparison.Ordinal))
        {
            var rest = zhText.Substring("启用蒙版：".Length);
            return "Enable Mask: " + rest;
        }

        // Suffix rules matching Localization.swift
        if (zhText.EndsWith("数值", StringComparison.Ordinal) && zhText.Length > 2)
        {
            var baseName = zhText.Substring(0, zhText.Length - 2);
            return Translate(baseName) + " Value";
        }
        if (zhText.EndsWith("滑杆", StringComparison.Ordinal) && zhText.Length > 2)
        {
            var baseName = zhText.Substring(0, zhText.Length - 2);
            return Translate(baseName) + " Slider";
        }
        if (zhText.EndsWith("分组", StringComparison.Ordinal) && zhText.Length > 2)
        {
            var baseName = zhText.Substring(0, zhText.Length - 2);
            return Translate(baseName) + " Section";
        }

        // Interpolated `{0}` / `{1}` templates
        foreach (var (_, rx, translation) in _templateRules)
        {
            var m = rx.Match(zhText);
            if (!m.Success) continue;
            var res = translation;
            for (int i = 1; i < m.Groups.Count; i++)
            {
                res = res.Replace("{" + (i - 1) + "}", m.Groups[i].Value, StringComparison.Ordinal);
            }
            return res;
        }

        return zhText;
    }

    public static string Tr(string zhText) => Shared.Translate(zhText);

    public string Format(string template, params object[] args)
    {
        var raw = string.Format(CultureInfo.InvariantCulture, template, args);
        return Translate(raw);
    }

    private static Regex BuildTemplateRegex(string template)
    {
        var escaped = Regex.Escape(template);
        escaped = Regex.Replace(escaped, @"\\\{\d+\\\}", "(.*?)");
        return new Regex("^" + escaped + "$", RegexOptions.Compiled | RegexOptions.Singleline);
    }
}
