using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Phos.App.Controls;
using Phos.App.Interop;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;

namespace Phos.App.Views;

public static class AiWorkbenchDialogs
{
    private static string Tr(string s) => LocalizationService.Tr(s);

    private sealed record RenderedFrame(int Width, int Height, byte[] Bgra);

    private static RenderedFrame? CaptureHandleThumbnail(NativeEngine engine, IntPtr handle, string editJson, int edge = 640)
    {
        if (handle == IntPtr.Zero) return null;
        return engine.RenderThumbnailBgra8(handle, editJson, edge, out int w, out int h, out byte[] bytes, out _)
            ? new RenderedFrame(w, h, bytes)
            : null;
    }

    private static RenderedFrame? CaptureFileThumbnail(NativeEngine engine, string path, int edge = 640)
    {
        if (string.IsNullOrWhiteSpace(path) || !File.Exists(path)) return null;
        var h = engine.OpenImage(path, true, out _, out _);
        if (h == IntPtr.Zero) return null;
        try { return CaptureHandleThumbnail(engine, h, "{}", edge); }
        finally { engine.ReleaseImage(h); }
    }

    private static WriteableBitmap? ToBitmap(RenderedFrame? frame)
    {
        if (frame is null) return null;
        var bmp = new WriteableBitmap(frame.Width, frame.Height);
        using var stream = bmp.PixelBuffer.AsStream();
        stream.Write(frame.Bgra);
        bmp.Invalidate();
        return bmp;
    }

    private static (Border Card, Image Image, TextBlock Caption) MakePreviewCard(string titleKey, double height = 205)
    {
        var caption = new TextBlock
        {
            Text = Tr(titleKey),
            FontSize = 11,
            Opacity = 0.72,
            Margin = new Thickness(2, 0, 2, 4)
        };
        var placeholder = new FontIcon
        {
            FontFamily = new FontFamily("Segoe Fluent Icons"),
            Glyph = "\uE91B",
            FontSize = 26,
            Opacity = 0.28,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center
        };
        var img = new Image { Stretch = Stretch.Uniform, Margin = new Thickness(4) };
        var boxGrid = new Grid();
        boxGrid.Children.Add(placeholder);
        boxGrid.Children.Add(img);
        var card = new Border
        {
            Height = height,
            CornerRadius = new CornerRadius(8),
            Background = new SolidColorBrush(Color.FromArgb(46, 0, 0, 0)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(26, 255, 255, 255)),
            BorderThickness = new Thickness(0.8),
            Child = boxGrid
        };
        return (card, img, caption);
    }

    private static Grid MakeSideBySidePreview(Border leftCard, TextBlock leftCap, Border rightCard, TextBlock rightCap)
    {
        var g = new Grid { ColumnSpacing = 12 };
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });

        var s1 = new StackPanel { Children = { leftCap, leftCard } };
        var s2 = new StackPanel { Children = { rightCap, rightCard } };
        Grid.SetColumn(s1, 0);
        Grid.SetColumn(s2, 1);
        g.Children.Add(s1);
        g.Children.Add(s2);
        return g;
    }

    private static Button MakeGoldPrimaryButton(string titleKey) => new()
    {
        Content = Tr(titleKey),
        Height = 30,
        Padding = new Thickness(14, 0, 14, 0),
        CornerRadius = new CornerRadius(7),
        Background = new SolidColorBrush(ThemeService.BrandGold),
        Foreground = new SolidColorBrush(Colors.Black),
        FontSize = 12,
        FontWeight = FontWeights.SemiBold
    };

    public static async Task ShowNativeWorkbenchAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        NativeEngine engine,
        WorkspaceStateModel workspace,
        IntPtr currentImage,
        bool hasPhoto,
        int initialTab,
        Action<EditParams> commitEdits,
        Action refreshBrowserAndDisplay,
        Action openLegacyQwen)
    {
        using var cts = new CancellationTokenSource();
        var photo = workspace.CurrentItem;
        var baseline = workspace.Params.Clone();

        ContentDialog? dialog = null;

        // Top Segmented Switcher (0: 原生智能修图, 1: 参考图对色, 2: 智能挑片, 3: 端侧模型中心)
        int activeTab = Math.Clamp(initialTab, 0, 3);
        string[] tabKeys = ["原生智能修图", "参考图对色", "智能挑片", "端侧模型中心"];
        var tabButtons = new List<Button>();
        var tabHosts = new FrameworkElement[4];

        var pillBorder = new Border
        {
            Height = 30,
            Padding = new Thickness(3),
            CornerRadius = new CornerRadius(15),
            Background = new SolidColorBrush(Color.FromArgb(40, 128, 128, 128)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(30, 255, 255, 255)),
            BorderThickness = new Thickness(0.6)
        };
        var pillStack = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 2 };
        pillBorder.Child = pillStack;

        void SelectTab(int index)
        {
            activeTab = index;
            for (int i = 0; i < 4; i++)
            {
                if (tabHosts[i] != null)
                    tabHosts[i].Visibility = i == index ? Visibility.Visible : Visibility.Collapsed;
                bool active = i == index;
                tabButtons[i].Background = new SolidColorBrush(active ? Color.FromArgb(36, 201, 168, 118) : Colors.Transparent);
                tabButtons[i].BorderBrush = new SolidColorBrush(active ? ThemeService.BrandGold : Colors.Transparent);
                tabButtons[i].Foreground = new SolidColorBrush(active ? ThemeService.BrandGold : Colors.Gray);
            }
        }

        for (int i = 0; i < 4; i++)
        {
            int idx = i;
            var btn = new Button
            {
                Content = Tr(tabKeys[i]),
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(12),
                BorderThickness = new Thickness(0.8),
                FontSize = 11.5,
                FontWeight = FontWeights.Medium
            };
            btn.Click += (_, _) => SelectTab(idx);
            tabButtons.Add(btn);
            pillStack.Children.Add(btn);
        }

        var headerGrid = new Grid { Margin = new Thickness(0, 0, 0, 4) };
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        headerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var titleRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            VerticalAlignment = VerticalAlignment.Center,
            Children =
            {
                new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE734", FontSize = 18, Foreground = new SolidColorBrush(ThemeService.BrandGold) },
                new TextBlock { Text = Tr("端侧原生 AI 工作台"), FontSize = 17, FontWeight = FontWeights.Bold, VerticalAlignment = VerticalAlignment.Center }
            }
        };
        Grid.SetColumn(titleRow, 0);
        Grid.SetColumn(pillBorder, 1);
        headerGrid.Children.Add(titleRow);
        headerGrid.Children.Add(pillBorder);

        // =========================================================================
        // Tab 0: 原生智能修图 (matching NativeAISheet.swift:98-143)
        // =========================================================================
        var nativeSub = new TextBlock
        {
            Text = Tr("无需启动外部大模型服务：结合像素直方图、OKLab 色偏与语义在端侧即时生成可微调参数与蒙版。"),
            FontSize = 11.5,
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap
        };
        var instrBox = new TextBox
        {
            PlaceholderText = Tr("输入修图要求…"),
            Text = Tr("自然通透，提亮暗部，温暖电影感"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 56,
            MaxHeight = 82
        };

        string[] quickPrompts =
        [
            "自然通透，平衡明暗",
            "日系清新通透，柔和暗部",
            "温暖电影感，加少量颗粒与光晕",
            "压暗过曝天空，增强蓝天层次",
            "夜景纯净降噪，高光柔滑",
            "高反差银盐黑白"
        ];
        var chipRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        var chipScroll = new ScrollViewer
        {
            Content = chipRow,
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled
        };

        var (curCard, curImg, curCap) = MakePreviewCard("当前效果", 198);
        var (planCard, planImg, planCap) = MakePreviewCard("原生 AI 预览", 198);
        var planPreviewGrid = MakeSideBySidePreview(curCard, curCap, planCard, planCap);

        var planSummaryTxt = new TextBlock { FontSize = 12, TextWrapping = TextWrapping.Wrap };
        var planDetailTxt = new TextBlock { FontSize = 11, Opacity = 0.72, TextWrapping = TextWrapping.Wrap };
        var genPlanBtn = new Button { Content = Tr("生成预览"), Height = 30, IsEnabled = hasPhoto };
        var applyPlanBtn = MakeGoldPrimaryButton("应用参数");
        applyPlanBtn.IsEnabled = false;
        EditParams? solvedPlan = null;

        async Task RunNativePlanAsync()
        {
            if (!hasPhoto) return;
            genPlanBtn.IsEnabled = applyPlanBtn.IsEnabled = false;
            genPlanBtn.Content = Tr("推算中…");
            string prompt = instrBox.Text;
            var tags = photo != null && workspace.CullMetrics.TryGetValue(photo.Id, out var cm) ? cm.Tags : null;
            var plan = NativePhotoPlanner.Suggest(prompt, baseline, tags);
            string editJson = plan.Edits.ToJson();
            var frame = await Task.Run(() => CaptureHandleThumbnail(engine, currentImage, editJson, 640));
            if (cts.IsCancellationRequested) return;
            solvedPlan = plan.Edits;
            planImg.Source = ToBitmap(frame);
            planSummaryTxt.Text = plan.Summary;
            planDetailTxt.Text = plan.ChangedParameters.Count > 0
                ? string.Join(" · ", plan.ChangedParameters.Select(Tr))
                : string.Empty;
            genPlanBtn.Content = Tr("生成预览");
            genPlanBtn.IsEnabled = true;
            applyPlanBtn.IsEnabled = plan.ChangedParameters.Count > 0;
        }

        foreach (var q in quickPrompts)
        {
            string captured = q;
            var chip = new Button
            {
                Content = Tr(captured),
                FontSize = 11,
                Height = 24,
                MinHeight = 24,
                Padding = new Thickness(9, 0, 9, 0),
                CornerRadius = new CornerRadius(12)
            };
            chip.Click += async (_, _) =>
            {
                instrBox.Text = Tr(captured);
                await RunNativePlanAsync();
            };
            chipRow.Children.Add(chip);
        }
        genPlanBtn.Click += async (_, _) => await RunNativePlanAsync();
        applyPlanBtn.Click += (_, _) =>
        {
            if (solvedPlan is null || workspace.CurrentItem != photo) return;
            commitEdits(solvedPlan);
            dialog?.Hide();
        };

        var nativeBtns = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { genPlanBtn, applyPlanBtn }
        };
        tabHosts[0] = new StackPanel
        {
            Spacing = 10,
            Children = { nativeSub, instrBox, chipScroll, planPreviewGrid, planSummaryTxt, planDetailTxt, nativeBtns }
        };

        // =========================================================================
        // Tab 1: 参考图对色 (matching NativeAISheet.swift:145-208)
        // =========================================================================
        string? refPath = workspace.ReferencePhotoPath;
        var pickRefBtn = new Button { Content = Tr("选择参考图…"), Height = 28 };
        var refFileTxt = new TextBlock
        {
            Text = string.IsNullOrEmpty(refPath) ? Tr("请选择参考电影截图或大师样片") : Path.GetFileName(refPath),
            FontSize = 11.5,
            Opacity = 0.72,
            VerticalAlignment = VerticalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        var deltaETxt = new TextBlock
        {
            FontFamily = new FontFamily("Consolas"),
            FontSize = 11.5,
            Foreground = new SolidColorBrush(Color.FromArgb(255, 115, 212, 148)),
            VerticalAlignment = VerticalAlignment.Center
        };
        var refTopBar = new Grid { ColumnSpacing = 8 };
        refTopBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        refTopBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        refTopBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(pickRefBtn, 0);
        Grid.SetColumn(refFileTxt, 1);
        Grid.SetColumn(deltaETxt, 2);
        refTopBar.Children.Add(pickRefBtn);
        refTopBar.Children.Add(refFileTxt);
        refTopBar.Children.Add(deltaETxt);

        var chkExp = new CheckBox { Content = Tr("曝光与对比"), IsChecked = true, FontSize = 11.5, MinWidth = 0 };
        var chkCurve = new CheckBox { Content = Tr("亮度曲线"), IsChecked = true, FontSize = 11.5, MinWidth = 0 };
        var chkGrade = new CheckBox { Content = Tr("颜色分级"), IsChecked = true, FontSize = 11.5, MinWidth = 0 };
        var chkHsl = new CheckBox { Content = Tr("HSL 色区"), IsChecked = true, FontSize = 11.5, MinWidth = 0 };
        var chkFilm = new CheckBox { Content = Tr("颗粒/光晕"), IsChecked = false, FontSize = 11.5, MinWidth = 0 };
        var chkSkin = new CheckBox { Content = Tr("保护肤色"), IsChecked = true, FontSize = 11.5, MinWidth = 0 };
        var optsRow = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 10,
            Children = { chkExp, chkCurve, chkGrade, chkHsl, chkFilm, chkSkin }
        };

        double matchStrength = 1.0;
        var strengthSlider = new SliderRow("cmStrength", "匹配强度", 0, 1.5, 1.0, "", 2, 0.05);
        strengthSlider.ValueLiveChanged += v => matchStrength = v;
        strengthSlider.ValueCommitted += v => matchStrength = v;

        var (refCard, refImg, refCap) = MakePreviewCard("参考样片", 184);
        var (matchedCard, matchedImg, matchedCap) = MakePreviewCard("对色后效果", 184);
        var matchPreviewGrid = MakeSideBySidePreview(refCard, refCap, matchedCard, matchedCap);

        var paletteRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, VerticalAlignment = VerticalAlignment.Center };
        var changedGroupsTxt = new TextBlock { FontSize = 11, Opacity = 0.72, VerticalAlignment = VerticalAlignment.Center, TextTrimming = TextTrimming.CharacterEllipsis };
        var paletteBar = new Grid { ColumnSpacing = 10, Visibility = Visibility.Collapsed };
        paletteBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        paletteBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        paletteBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        var palLbl = new TextBlock { Text = Tr("参考色板"), FontSize = 11, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(palLbl, 0);
        Grid.SetColumn(paletteRow, 1);
        Grid.SetColumn(changedGroupsTxt, 2);
        paletteBar.Children.Add(palLbl);
        paletteBar.Children.Add(paletteRow);
        paletteBar.Children.Add(changedGroupsTxt);

        var runMatchBtn = new Button { Content = Tr("反解可编辑参数"), Height = 30, IsEnabled = hasPhoto && !string.IsNullOrEmpty(refPath) };
        var applyMatchBtn = MakeGoldPrimaryButton("应用到照片");
        applyMatchBtn.IsEnabled = false;
        EditParams? matchedEdits = null;

        async Task LoadRefPreviewAsync(string? path)
        {
            if (string.IsNullOrWhiteSpace(path)) { refImg.Source = null; return; }
            var frame = await Task.Run(() => CaptureFileThumbnail(engine, path, 640));
            if (!cts.IsCancellationRequested) refImg.Source = ToBitmap(frame);
        }

        pickRefBtn.Click += async (_, _) =>
        {
            var picker = new FileOpenPicker();
            foreach (var ext in WorkspaceStateModel.SupportedExtensions) picker.FileTypeFilter.Add(ext);
            InitializeWithWindow.Initialize(picker, hwnd);
            var f = await picker.PickSingleFileAsync();
            if (f != null)
            {
                refPath = f.Path;
                refFileTxt.Text = f.Name;
                runMatchBtn.IsEnabled = hasPhoto;
                matchedEdits = null;
                applyMatchBtn.IsEnabled = false;
                await LoadRefPreviewAsync(refPath);
            }
        };

        runMatchBtn.Click += async (_, _) =>
        {
            if (!hasPhoto || string.IsNullOrEmpty(refPath)) return;
            runMatchBtn.IsEnabled = applyMatchBtn.IsEnabled = false;
            runMatchBtn.Content = Tr("反解计算中…");
            var optsJson = JsonSerializer.Serialize(new
            {
                matchExposure = chkExp.IsChecked == true,
                matchToneCurve = chkCurve.IsChecked == true,
                matchColorGrade = chkGrade.IsChecked == true,
                matchHSL = chkHsl.IsChecked == true,
                matchFilmTexture = chkFilm.IsChecked == true,
                protectSkinTones = chkSkin.IsChecked == true,
                strength = matchStrength
            });
            string baseJson = baseline.ToJson();
            var (ok, resJson, err) = await Task.Run(() =>
                engine.ColorMatchJson(currentImage, baseJson, refPath, optsJson, out string rj, out string er)
                    ? (true, rj, string.Empty)
                    : (false, string.Empty, er));
            if (cts.IsCancellationRequested) return;
            runMatchBtn.Content = Tr("反解可编辑参数");
            runMatchBtn.IsEnabled = true;

            if (!ok)
            {
                deltaETxt.Text = $"{Tr("失败")}: {err}";
                deltaETxt.Foreground = new SolidColorBrush(Colors.IndianRed);
                return;
            }
            try
            {
                using var doc = JsonDocument.Parse(resJson);
                var r = doc.RootElement;
                double d0 = r.TryGetProperty("initialDeltaE", out var e0) ? e0.GetDouble() : 0;
                double d1 = r.TryGetProperty("finalDeltaE", out var e1) ? e1.GetDouble() : 0;
                double ms = r.TryGetProperty("elapsedMs", out var ems) ? ems.GetDouble() : 0;
                deltaETxt.Foreground = new SolidColorBrush(Color.FromArgb(255, 115, 212, 148));
                deltaETxt.Text = $"ΔE {d0:F1} → {d1:F1} · {ms:F0} ms";

                paletteRow.Children.Clear();
                if (r.TryGetProperty("referencePalette", out var pal) && pal.ValueKind == JsonValueKind.Array)
                {
                    foreach (var sw in pal.EnumerateArray())
                    {
                        if (sw.GetArrayLength() >= 3)
                        {
                            byte cr = (byte)Math.Clamp(Math.Round(sw[0].GetDouble() * 255), 0, 255);
                            byte cg = (byte)Math.Clamp(Math.Round(sw[1].GetDouble() * 255), 0, 255);
                            byte cb = (byte)Math.Clamp(Math.Round(sw[2].GetDouble() * 255), 0, 255);
                            paletteRow.Children.Add(new Border
                            {
                                Width = 24,
                                Height = 14,
                                CornerRadius = new CornerRadius(3),
                                Background = new SolidColorBrush(Color.FromArgb(255, cr, cg, cb))
                            });
                        }
                    }
                }
                if (r.TryGetProperty("changedGroups", out var chg) && chg.ValueKind == JsonValueKind.Array)
                {
                    var grpNames = chg.EnumerateArray().Select(x => Tr(x.GetString() ?? "")).Where(s => s.Length > 0);
                    changedGroupsTxt.Text = $"{Tr("涉及分组")}：{string.Join(" / ", grpNames)}";
                }
                paletteBar.Visibility = paletteRow.Children.Count > 0 ? Visibility.Visible : Visibility.Collapsed;

                if (r.TryGetProperty("params", out var pEl))
                {
                    matchedEdits = EditParams.FromJson(pEl.GetRawText());
                    string solvedJson = matchedEdits.ToJson();
                    var previewFrame = await Task.Run(() => CaptureHandleThumbnail(engine, currentImage, solvedJson, 640));
                    if (!cts.IsCancellationRequested)
                    {
                        matchedImg.Source = ToBitmap(previewFrame);
                        applyMatchBtn.IsEnabled = true;
                    }
                }
            }
            catch (Exception ex)
            {
                deltaETxt.Text = ex.Message;
            }
        };

        applyMatchBtn.Click += (_, _) =>
        {
            if (matchedEdits is null || workspace.CurrentItem != photo) return;
            commitEdits(matchedEdits);
            dialog?.Hide();
        };

        var matchBtns = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            HorizontalAlignment = HorizontalAlignment.Right,
            Children = { runMatchBtn, applyMatchBtn }
        };
        tabHosts[1] = new StackPanel
        {
            Spacing = 8,
            Children = { refTopBar, optsRow, strengthSlider, matchPreviewGrid, paletteBar, matchBtns }
        };

        // =========================================================================
        // Tab 2: 智能挑片 (Smart Culling + OCR Semantic Indexing)
        // =========================================================================
        var cullIntro = new TextBlock
        {
            Text = Tr("逐张评估画面清晰度、闭合眼睛概率、曝光评分、64 位 dHash 连拍相似度，并结合 Windows OCR 建立中英双语语义检索索引。"),
            FontSize = 11.5,
            Opacity = 0.72,
            TextWrapping = TextWrapping.Wrap
        };
        var cullStatsText = new TextBlock { FontSize = 12.5, FontWeight = FontWeights.SemiBold };
        var cullProgress = new ProgressBar { Minimum = 0, Maximum = Math.Max(1, workspace.Items.Count), Value = 0, Visibility = Visibility.Collapsed };
        var scanBtn = MakeGoldPrimaryButton("开始智能挑片分析");
        scanBtn.IsEnabled = workspace.Items.Count > 0;
        var flagBestBtn = new Button { Content = Tr("一键精选最佳照片 (Score ≥ 65)"), Height = 30, IsEnabled = workspace.CullMetrics.Count > 0 };
        var rejBadBtn = new Button { Content = Tr("一键淘汰闭眼/跑焦"), Height = 30, IsEnabled = workspace.CullMetrics.Count > 0 };

        void UpdateCullStats()
        {
            int analyzed = workspace.CullMetrics.Count;
            int best = workspace.CullMetrics.Values.Count(v => !v.IsBlurry && !v.EyesClosed && (v.OverallScore >= 60 || v.IsBurstBest));
            int blurry = workspace.CullMetrics.Values.Count(v => v.IsBlurry);
            int blink = workspace.CullMetrics.Values.Count(v => v.EyesClosed);
            int burst = workspace.CullMetrics.Values.Count(v => v.IsBurstBest);
            cullStatsText.Text = $"{Tr("已分析")} {analyzed}/{workspace.Items.Count} · {Tr("推荐佳片")} {best} · {Tr("连拍精选")} {burst} · {Tr("模糊")} {blurry} · {Tr("闭眼")} {blink}";
            flagBestBtn.IsEnabled = rejBadBtn.IsEnabled = analyzed > 0;
        }
        UpdateCullStats();

        scanBtn.Click += async (_, _) =>
        {
            var targets = workspace.Items.Where(p => !p.IsVirtualCopy).ToList();
            if (targets.Count == 0) return;
            scanBtn.IsEnabled = flagBestBtn.IsEnabled = rejBadBtn.IsEnabled = false;
            cullProgress.Visibility = Visibility.Visible;
            cullProgress.Maximum = targets.Count;
            cullProgress.Value = 0;

            int done = 0;
            foreach (var item in targets)
            {
                if (cts.IsCancellationRequested) break;
                cullStatsText.Text = $"{Tr("正在智能挑片分析")} {done + 1}/{targets.Count} · {item.FileName}";
                var (ok, jsonOut, _) = await Task.Run(() =>
                    NativeEngine.CullAnalyzeFileJson(item.FilePath, out string j, out string er) ? (true, j, er) : (false, j, er));
                if (ok)
                {
                    try
                    {
                        using var doc = JsonDocument.Parse(jsonOut);
                        var r = doc.RootElement;
                        var m = new PhotoCullMetrics
                        {
                            SharpnessScore = r.TryGetProperty("sharpnessScore", out var sp) ? sp.GetDouble() : 0,
                            ExposureScore = r.TryGetProperty("exposureScore", out var ex) ? ex.GetDouble() : 0,
                            OverallScore = r.TryGetProperty("overallScore", out var ov) ? ov.GetDouble() : 0,
                            IsBlurry = r.TryGetProperty("isBlurry", out var bl) && bl.GetBoolean(),
                            EyesClosed = r.TryGetProperty("eyesClosed", out var ec) && ec.GetBoolean(),
                            FeatureHex = r.TryGetProperty("featureHex", out var fh) ? (fh.GetString() ?? "") : ""
                        };
                        if (r.TryGetProperty("tags", out var tg) && tg.ValueKind == JsonValueKind.Array)
                        {
                            foreach (var t in tg.EnumerateArray())
                                if (t.GetString() is { Length: > 0 } ts) m.Tags.Add(ts);
                        }
                        if (r.TryGetProperty("colorHist", out var ch) && ch.ValueKind == JsonValueKind.Array)
                            m.ColorHist = ch.EnumerateArray().Select(v => (float)v.GetDouble()).ToArray();
                        m.OcrText = await SemanticSearchService.ExtractOcrTextAsync(item.FilePath, cts.Token);
                        workspace.CullMetrics[item.Id] = m;
                    }
                    catch { }
                }
                done++;
                cullProgress.Value = done;
            }
            if (!cts.IsCancellationRequested)
            {
                SemanticSearchService.MarkBurstBest(workspace.Items, workspace.CullMetrics);
                cullProgress.Visibility = Visibility.Collapsed;
                scanBtn.IsEnabled = true;
                UpdateCullStats();
                refreshBrowserAndDisplay();
            }
        };

        flagBestBtn.Click += (_, _) =>
        {
            foreach (var item in workspace.Items)
            {
                if (workspace.CullMetrics.TryGetValue(item.Id, out var m) && !m.EyesClosed && !m.IsBlurry && (m.OverallScore >= 60 || m.IsBurstBest))
                {
                    item.Picked = true;
                    item.Rejected = false;
                    workspace.SaveItemMetadataSidecar(item);
                }
            }
            refreshBrowserAndDisplay();
        };

        rejBadBtn.Click += (_, _) =>
        {
            foreach (var item in workspace.Items)
            {
                if (workspace.CullMetrics.TryGetValue(item.Id, out var m) && (m.EyesClosed || m.IsBlurry))
                {
                    item.Rejected = true;
                    item.Picked = false;
                    workspace.SaveItemMetadataSidecar(item);
                }
            }
            refreshBrowserAndDisplay();
        };

        tabHosts[2] = new StackPanel
        {
            Spacing = 12,
            Children =
            {
                cullIntro,
                new Border
                {
                    Padding = new Thickness(12),
                    CornerRadius = new CornerRadius(8),
                    Background = new SolidColorBrush(Color.FromArgb(24, 128, 128, 128)),
                    Child = new StackPanel { Spacing = 8, Children = { cullStatsText, cullProgress } }
                },
                new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { scanBtn, flagBestBtn, rejBadBtn } }
            }
        };

        // =========================================================================
        // Tab 3: 端侧模型中心（5 槽位卡片列表 + v4.9.1 伴随工具快捷命令）
        // =========================================================================
        string adapterInfo;
        try
        {
            var activeAdapter = LocalPhotoAi.ResolveAdapter();
            adapterInfo = !string.IsNullOrEmpty(activeAdapter.AdapterPath)
                ? $"{Tr("已挂载 LoRA")} ({activeAdapter.Source}: {Path.GetFileName(activeAdapter.AdapterPath)})"
                : Tr("未挂载 LoRA 适配器（仅基座权重）");
        }
        catch (Exception ex)
        {
            adapterInfo = $"{Tr("适配器校验异常")}: {ex.Message}";
        }
        var modelsHint = new TextBlock
        {
            Text = $"{Tr("所有可选 ONNX 模型存放在")} {AppPaths.ModelsDirectory}\n{Tr("Qwen3-VL 视觉大模型")}：{(LocalPhotoAi.IsReady ? Tr("已就绪") : Tr("未安装"))} · {adapterInfo}",
            FontSize = 11.5,
            Opacity = 0.78,
            TextWrapping = TextWrapping.Wrap
        };
        var mirrorCheck = new CheckBox { Content = Tr("使用 Hugging Face 镜像 (hf-mirror.com)"), FontSize = 11.5 };
        var modelNoteTxt = new TextBlock { FontSize = 11.5, Foreground = new SolidColorBrush(ThemeService.BrandGold), TextWrapping = TextWrapping.Wrap };

        // Quick-copy companion scripts bar (fetch_models / fetch_luts / update_ai_adapter)
        Button MakeCopyScriptBtn(string label, string cmd)
        {
            var b = new Button { Content = Tr(label), FontSize = 10.5, Height = 24, MinHeight = 24, Padding = new Thickness(8, 0, 8, 0) };
            b.Click += (_, _) =>
            {
                var dp = new Windows.ApplicationModel.DataTransfer.DataPackage();
                dp.SetText(cmd);
                Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(dp);
                modelNoteTxt.Text = $"{Tr("已复制命令")}：{cmd}";
            };
            return b;
        }
        var scriptsBar = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 6,
            Children =
            {
                MakeCopyScriptBtn("复制模型下载命令", "powershell -ExecutionPolicy Bypass -File .\\fetch_models.ps1"),
                MakeCopyScriptBtn("复制 34 款 LUT 安装命令", "powershell -ExecutionPolicy Bypass -File .\\fetch_luts.ps1"),
                MakeCopyScriptBtn("复制 AI 适配器更新命令", "powershell -ExecutionPolicy Bypass -File .\\update_ai_adapter.ps1")
            }
        };

        var slotsList = new StackPanel { Spacing = 8 };
        var slotsScroll = new ScrollViewer { Content = slotsList, MaxHeight = 295, VerticalScrollBarVisibility = ScrollBarVisibility.Auto };
        bool modelBusy = false;

        void RebuildModelCards()
        {
            slotsList.Children.Clear();
            foreach (var slot in OptionalOnnxModel.AllSlots)
            {
                var model = slot;
                bool installed = File.Exists(model.ModelPath);
                long? installedBytes = installed ? new FileInfo(model.ModelPath).Length : null;

                var seal = new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = installed ? "\uE73E" : "\uE7B8",
                    FontSize = 16,
                    Foreground = new SolidColorBrush(installed ? Color.FromArgb(255, 115, 212, 148) : Colors.Gray),
                    VerticalAlignment = VerticalAlignment.Top,
                    Margin = new Thickness(0, 2, 0, 0)
                };

                var topMeta = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
                topMeta.Children.Add(new TextBlock { Text = Tr(model.Name), FontSize = 12, FontWeight = FontWeights.SemiBold });
                if (installedBytes.HasValue)
                {
                    topMeta.Children.Add(new TextBlock
                    {
                        Text = $"{Math.Max(0.1, installedBytes.Value / (1024.0 * 1024.0)):F1} MB",
                        FontFamily = new FontFamily("Consolas"),
                        FontSize = 10.5,
                        Opacity = 0.75,
                        VerticalAlignment = VerticalAlignment.Center
                    });
                }
                topMeta.Children.Add(new TextBlock
                {
                    Text = model.FileName,
                    FontFamily = new FontFamily("Consolas"),
                    FontSize = 10.5,
                    Opacity = 0.52,
                    VerticalAlignment = VerticalAlignment.Center
                });

                var infoStack = new StackPanel
                {
                    Spacing = 2,
                    Children =
                    {
                        topMeta,
                        new TextBlock { Text = Tr(model.FallbackDescription), FontSize = 10.5, Opacity = 0.72, TextWrapping = TextWrapping.Wrap }
                    }
                };

                var btnPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, VerticalAlignment = VerticalAlignment.Center };
                async Task RunModelOp(Func<Task> op, string doneMsg)
                {
                    modelBusy = true;
                    modelNoteTxt.Text = Tr("正在处理并校验 SHA-256…");
                    RebuildModelCards();
                    try
                    {
                        await op();
                        if (!cts.IsCancellationRequested)
                            modelNoteTxt.Text = doneMsg;
                    }
                    catch (Exception ex) when (ex is IOException or HttpRequestException or UnauthorizedAccessException or OperationCanceledException or InvalidOperationException)
                    {
                        modelNoteTxt.Text = ex.Message;
                    }
                    finally
                    {
                        modelBusy = false;
                        if (!cts.IsCancellationRequested) RebuildModelCards();
                    }
                }

                if (model.HasPinnedDownload && !installed)
                {
                    var dlBtn = new Button
                    {
                        Content = $"{Tr("下载")} ({model.ExpectedLength / 1000000} MB)",
                        FontSize = 11,
                        Height = 25,
                        MinHeight = 25,
                        Padding = new Thickness(8, 0, 8, 0),
                        IsEnabled = !modelBusy
                    };
                    dlBtn.Click += async (_, _) => await RunModelOp(
                        () => model.DownloadAsync(mirrorCheck.IsChecked == true, cts.Token),
                        $"{Tr("已安装")} {model.FileName}");
                    btnPanel.Children.Add(dlBtn);
                }

                var impBtn = new Button
                {
                    Content = Tr(installed ? "替换…" : "导入…"),
                    FontSize = 11,
                    Height = 25,
                    MinHeight = 25,
                    Padding = new Thickness(8, 0, 8, 0),
                    IsEnabled = !modelBusy
                };
                impBtn.Click += async (_, _) =>
                {
                    var picker = new FileOpenPicker();
                    picker.FileTypeFilter.Add(".onnx");
                    InitializeWithWindow.Initialize(picker, hwnd);
                    var file = await picker.PickSingleFileAsync();
                    if (file != null && !cts.IsCancellationRequested)
                    {
                        await RunModelOp(
                            () => model.ImportAsync(file.Path, cts.Token),
                            $"{Tr("已导入")} {model.FileName}");
                    }
                };
                btnPanel.Children.Add(impBtn);

                if (installed)
                {
                    var rmBtn = new Button
                    {
                        Content = Tr("移除"),
                        FontSize = 11,
                        Height = 25,
                        MinHeight = 25,
                        Padding = new Thickness(8, 0, 8, 0),
                        Foreground = new SolidColorBrush(Color.FromArgb(255, 255, 130, 130)),
                        IsEnabled = !modelBusy
                    };
                    rmBtn.Click += (_, _) =>
                    {
                        try
                        {
                            File.Delete(model.ModelPath);
                            modelNoteTxt.Text = $"{Tr("已移除")} {model.FileName}";
                            RebuildModelCards();
                        }
                        catch (Exception ex) { modelNoteTxt.Text = ex.Message; }
                    };
                    btnPanel.Children.Add(rmBtn);
                }

                var row = new Grid { ColumnSpacing = 10 };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                Grid.SetColumn(seal, 0);
                Grid.SetColumn(infoStack, 1);
                Grid.SetColumn(btnPanel, 2);
                row.Children.Add(seal);
                row.Children.Add(infoStack);
                row.Children.Add(btnPanel);

                slotsList.Children.Add(new Border
                {
                    Padding = new Thickness(10),
                    CornerRadius = new CornerRadius(8),
                    Background = new SolidColorBrush(Color.FromArgb(24, 128, 128, 128)),
                    BorderBrush = new SolidColorBrush(Color.FromArgb(24, 255, 255, 255)),
                    BorderThickness = new Thickness(0.6),
                    Child = row
                });
            }
        }
        RebuildModelCards();
        tabHosts[3] = new StackPanel { Spacing = 8, Children = { modelsHint, scriptsBar, mirrorCheck, slotsScroll, modelNoteTxt } };

        // Footer Row (Open legacy Qwen3-VL + Close)
        var openQwenBtn = new Button
        {
            Content = Tr("打开本地 Qwen3-VL 视觉大模型窗口…"),
            FontSize = 11.5,
            Height = 28,
            IsEnabled = hasPhoto
        };
        bool switchToQwen = false;
        openQwenBtn.Click += (_, _) =>
        {
            switchToQwen = true;
            dialog?.Hide();
        };
        var closeBtn = new Button { Content = Tr("关闭"), Height = 28, HorizontalAlignment = HorizontalAlignment.Right };
        closeBtn.Click += (_, _) => dialog?.Hide();

        var footerGrid = new Grid { Margin = new Thickness(0, 4, 0, 0) };
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footerGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(openQwenBtn, 0);
        Grid.SetColumn(closeBtn, 2);
        footerGrid.Children.Add(openQwenBtn);
        footerGrid.Children.Add(closeBtn);

        var bodyHost = new Grid { MinHeight = 420 };
        foreach (var h in tabHosts) bodyHost.Children.Add(h);
        SelectTab(activeTab);

        var rootPanel = new StackPanel
        {
            Spacing = 12,
            Width = 700,
            Children = { headerGrid, bodyHost, footerGrid }
        };

        dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            Content = rootPanel
        };
        dialog.Resources["ContentDialogMaxWidth"] = 780.0;
        dialog.Resources["ContentDialogMaxHeight"] = 720.0;

        // Populate current base thumbnail & optional locked reference thumbnail asynchronously
        var uiQueue = xamlRoot.Content?.DispatcherQueue;
        var dialogToken = cts.Token;
        Task? initPreviewTask = null;
        if (hasPhoto)
        {
            string baseJson = baseline.ToJson();
            initPreviewTask = Task.Run(() => CaptureHandleThumbnail(engine, currentImage, baseJson, 640))
                .ContinueWith(t =>
                {
                    if (!dialogToken.IsCancellationRequested && t.IsCompletedSuccessfully && t.Result is { } frame)
                    {
                        uiQueue?.TryEnqueue(() =>
                        {
                            if (dialogToken.IsCancellationRequested) return;
                            var bmp = ToBitmap(frame);
                            curImg.Source = bmp;
                            if (matchedImg.Source == null) matchedImg.Source = bmp;
                        });
                    }
                });
            _ = LoadRefPreviewAsync(refPath);
        }

        dialog.Closing += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            try
            {
                cts.Cancel();
                if (initPreviewTask != null) await initPreviewTask;
            }
            catch { }
            finally { deferral.Complete(); }
        };

        try { await StudioDialogChrome.TryShowDialogAsync(dialog); }
        finally { cts.Cancel(); }

        if (switchToQwen) openLegacyQwen();
    }

    public static async Task ShowQwenPhotoAiAsync(
        XamlRoot xamlRoot,
        NativeEngine engine,
        IntPtr currentImage,
        PhotoItem? photo,
        WorkspaceStateModel workspace,
        Func<EditParams, Task<byte[]>> captureJpeg,
        Action<EditParams> commitEdits,
        Action returnToNativeWorkbench)
    {
        if (currentImage == IntPtr.Zero || photo is null) return;
        using var cts = new CancellationTokenSource();
        var baseline = workspace.Params.Clone();
        ContentDialog? dialog = null;

        var header = new Grid();
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        var leftTitle = new StackPanel
        {
            Orientation = Orientation.Horizontal,
            Spacing = 8,
            Children =
            {
                new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE734", FontSize = 18, Foreground = new SolidColorBrush(ThemeService.BrandGold) },
                new TextBlock { Text = Tr("AI 修图"), FontSize = 18, FontWeight = FontWeights.Bold, VerticalAlignment = VerticalAlignment.Center }
            }
        };
        string qwenBadgeText;
        try
        {
            var qwenAdapter = LocalPhotoAi.ResolveAdapter();
            qwenBadgeText = !string.IsNullOrEmpty(qwenAdapter.AdapterPath)
                ? $"{Tr("本地 · Qwen3-VL 4B")} · {qwenAdapter.Source}"
                : Tr("本地 · Qwen3-VL 4B · 36 层 QAT 微调支持");
        }
        catch
        {
            qwenBadgeText = Tr("本地 · Qwen3-VL 4B · 适配器校验异常");
        }
        var modelBadge = new TextBlock
        {
            Text = qwenBadgeText,
            FontSize = 11.5,
            Opacity = 0.74,
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(leftTitle, 0);
        Grid.SetColumn(modelBadge, 1);
        header.Children.Add(leftTitle);
        header.Children.Add(modelBadge);

        var fileTxt = new TextBlock { Text = photo.FileName, FontSize = 11.5, Opacity = 0.72 };
        var instrBox = new TextBox
        {
            PlaceholderText = Tr("描述想要的效果…"),
            Text = Tr("自然通透，平衡明暗，保留现场氛围；必要时用蒙版做局部调整。"),
            AcceptsReturn = true,
            TextWrapping = TextWrapping.Wrap,
            MinHeight = 62,
            MaxHeight = 96
        };
        var autoCropToggle = new CheckBox { Content = Tr("自动优化构图与裁切（实验性）"), IsChecked = true, FontSize = 11.5 };

        var (beforeCard, beforeImg, beforeCap) = MakePreviewCard("当前效果", 218);
        var (afterCard, afterImg, afterCap) = MakePreviewCard("AI 建议预览", 218);
        var previewGrid = MakeSideBySidePreview(beforeCard, beforeCap, afterCard, afterCap);

        var summaryTxt = new TextBlock { FontSize = 12.5, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = true };
        var detailTxt = new TextBlock { FontSize = 11, Opacity = 0.72, TextWrapping = TextWrapping.Wrap };
        var msgRow = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        var ring = new ProgressRing { Width = 16, Height = 16, Visibility = Visibility.Collapsed };
        var msgTxt = new TextBlock
        {
            Text = LocalPhotoAi.IsReady ? string.Empty : Tr("未检测到本地 Qwen3-VL 权重，可先返回使用端侧原生工作台，或将权重放入 %LOCALAPPDATA%\\Phos\\AI\\Prepared"),
            FontSize = 11.5,
            Opacity = 0.78,
            TextWrapping = TextWrapping.Wrap
        };
        msgRow.Children.Add(ring);
        msgRow.Children.Add(msgTxt);

        var backBtn = new Button { Content = Tr("返回原生工作台"), Height = 30 };
        var closeBtn = new Button { Content = Tr("关闭"), Height = 30 };
        var genBtn = new Button { Content = Tr("生成建议"), Height = 30, IsEnabled = LocalPhotoAi.IsReady };
        var applyBtn = MakeGoldPrimaryButton("应用调整");
        applyBtn.IsEnabled = false;

        EditParams? candidate = null;
        bool backRequested = false;

        var qwenToken = cts.Token;
        Task? qwenActiveTask = null;
        backBtn.Click += (_, _) => { backRequested = true; dialog?.Hide(); };
        closeBtn.Click += (_, _) => dialog?.Hide();
        genBtn.Click += async (_, _) =>
        {
            bool allowCrop = autoCropToggle.IsChecked == true;
            genBtn.IsEnabled = instrBox.IsEnabled = autoCropToggle.IsEnabled = applyBtn.IsEnabled = false;
            ring.IsActive = true;
            ring.Visibility = Visibility.Visible;
            msgTxt.Text = Tr("本机 Qwen3-VL 模型正在分析照片…");
            summaryTxt.Text = detailTxt.Text = string.Empty;
            var tcs = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            qwenActiveTask = tcs.Task;
            try
            {
                var jpeg = await captureJpeg(baseline);
                var sug = await LocalPhotoAi.SuggestAsync(jpeg, instrBox.Text, baseline, qwenToken);
                if (qwenToken.IsCancellationRequested) return;
                var nextEdits = sug.Edits.Clone();
                if (!allowCrop)
                {
                    nextEdits.CropX = baseline.CropX;
                    nextEdits.CropY = baseline.CropY;
                    nextEdits.CropW = baseline.CropW;
                    nextEdits.CropH = baseline.CropH;
                    nextEdits.Rotation = baseline.Rotation;
                    nextEdits.Flipped = baseline.Flipped;
                    nextEdits.Straighten = baseline.Straighten;
                    nextEdits.PerspectiveAuto = baseline.PerspectiveAuto;
                    nextEdits.PerspectiveV = baseline.PerspectiveV;
                    nextEdits.PerspectiveH = baseline.PerspectiveH;
                    nextEdits.UprightGuides = baseline.UprightGuides.Select(g => g.Clone()).ToList();
                }
                candidate = nextEdits;
                summaryTxt.Text = sug.Summary;
                detailTxt.Text = sug.ChangedParameters.Count == 0
                    ? Tr("模型没有建议修改")
                    : string.Join(" · ", sug.ChangedParameters.Select(Tr));
                string nextJson = nextEdits.ToJson();
                var frame = await Task.Run(() => CaptureHandleThumbnail(engine, currentImage, nextJson, 640));
                if (!qwenToken.IsCancellationRequested)
                {
                    afterImg.Source = ToBitmap(frame);
                    msgTxt.Text = string.Empty;
                    applyBtn.IsEnabled = sug.ChangedParameters.Count > 0;
                }
            }
            catch (OperationCanceledException) when (qwenToken.IsCancellationRequested) { }
            catch (Exception ex)
            {
                if (!qwenToken.IsCancellationRequested) msgTxt.Text = ex.Message;
            }
            finally
            {
                tcs.TrySetResult();
                ring.IsActive = false;
                ring.Visibility = Visibility.Collapsed;
                if (!qwenToken.IsCancellationRequested) genBtn.IsEnabled = instrBox.IsEnabled = autoCropToggle.IsEnabled = true;
            }
        };
        applyBtn.Click += (_, _) =>
        {
            if (candidate is null || workspace.CurrentItem != photo) return;
            commitEdits(candidate);
            dialog?.Hide();
        };

        var footer = new Grid { ColumnSpacing = 8 };
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        footer.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(backBtn, 0);
        Grid.SetColumn(closeBtn, 2);
        Grid.SetColumn(genBtn, 3);
        Grid.SetColumn(applyBtn, 4);
        footer.Children.Add(backBtn);
        footer.Children.Add(closeBtn);
        footer.Children.Add(genBtn);
        footer.Children.Add(applyBtn);

        var rootPanel = new StackPanel
        {
            Spacing = 11,
            Width = 680,
            Children = { header, fileTxt, instrBox, autoCropToggle, previewGrid, summaryTxt, detailTxt, msgRow, footer }
        };

        dialog = new ContentDialog { XamlRoot = xamlRoot, Content = rootPanel };
        dialog.Resources["ContentDialogMaxWidth"] = 760.0;
        dialog.Resources["ContentDialogMaxHeight"] = 720.0;

        var qwenUiQueue = xamlRoot.Content?.DispatcherQueue;
        string baseJson = baseline.ToJson();
        var qwenInitTask = Task.Run(() => CaptureHandleThumbnail(engine, currentImage, baseJson, 640)).ContinueWith(t =>
        {
            if (!qwenToken.IsCancellationRequested && t.IsCompletedSuccessfully && t.Result is { } frame)
            {
                qwenUiQueue?.TryEnqueue(() =>
                {
                    if (!qwenToken.IsCancellationRequested)
                        beforeImg.Source = ToBitmap(frame);
                });
            }
        });

        dialog.Closing += async (_, args) =>
        {
            var deferral = args.GetDeferral();
            try
            {
                cts.Cancel();
                await qwenInitTask;
                if (qwenActiveTask != null) await qwenActiveTask;
            }
            catch { }
            finally { deferral.Complete(); }
        };

        try { await StudioDialogChrome.TryShowDialogAsync(dialog); }
        finally { cts.Cancel(); }

        if (backRequested) returnToNativeWorkbench();
    }
}
