using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Phos.App.Controls;
using Phos.App.Interop;
using Phos.App.Services;
using Phos.Core;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI;
using WinRT.Interop;

namespace Phos.App.Views;

public sealed record SyncDialogResult(EditGroup Groups, bool UseCopied);

public static class StudioDialogs
{
    private static readonly HttpClient UpdateClient = new() { Timeout = TimeSpan.FromSeconds(6) };

    public static async Task ShowInfoMessageAsync(XamlRoot xamlRoot, string title, string message, bool isError = false)
    {
        var pal = new DialogPalette(xamlRoot);
        ContentDialog? dlg = null;
        var okBtn = StudioDialogChrome.CreateGoldButton("好");
        okBtn.Click += (_, _) => dlg?.Hide();

        var root = new StackPanel
        {
            Width = 390,
            Spacing = 14,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, isError ? "\uE7BA" : "\uE946", title),
                new TextBlock
                {
                    Text = LocalizationService.Tr(message),
                    FontSize = 12,
                    Foreground = pal.PrimaryText,
                    TextWrapping = TextWrapping.Wrap,
                    IsTextSelectionEnabled = true
                },
                StudioDialogChrome.CreateFooterBar(pal, null, okBtn)
            }
        };
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 390, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
    }

    public static async Task<bool> ShowConfirmDialogAsync(
        XamlRoot xamlRoot, string title, string message, string confirmLabel, string cancelLabel = "取消")
    {
        var pal = new DialogPalette(xamlRoot);
        bool confirmed = false;
        ContentDialog? dlg = null;
        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, cancelLabel);
        cancelBtn.Click += (_, _) => dlg?.Hide();
        var okBtn = StudioDialogChrome.CreateGoldButton(confirmLabel);
        okBtn.Click += (_, _) => { confirmed = true; dlg?.Hide(); };

        var root = new StackPanel
        {
            Width = 380,
            Spacing = 14,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE7BA", title),
                new TextBlock
                {
                    Text = LocalizationService.Tr(message),
                    FontSize = 12,
                    Foreground = pal.SecondaryText,
                    TextWrapping = TextWrapping.Wrap
                },
                StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, okBtn)
            }
        };
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 380, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
        return confirmed;
    }

    public static async Task<string?> ShowTextPromptAsync(
        XamlRoot xamlRoot, string title, string placeholder, string initialValue = "", string confirmLabel = "保存")
    {
        var pal = new DialogPalette(xamlRoot);
        string? result = null;
        ContentDialog? dlg = null;

        var box = new TextBox
        {
            Text = initialValue,
            PlaceholderText = LocalizationService.Tr(placeholder),
            FontSize = 12.5,
            CornerRadius = new CornerRadius(6)
        };
        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dlg?.Hide();
        var okBtn = StudioDialogChrome.CreateGoldButton(confirmLabel);
        void Submit()
        {
            var trimmed = box.Text.Trim();
            if (string.IsNullOrEmpty(trimmed)) return;
            result = trimmed;
            dlg?.Hide();
        }
        okBtn.IsEnabled = !string.IsNullOrWhiteSpace(initialValue);
        box.TextChanged += (_, _) => okBtn.IsEnabled = !string.IsNullOrWhiteSpace(box.Text);
        box.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { Submit(); e.Handled = true; } };
        okBtn.Click += (_, _) => Submit();

        var root = new StackPanel
        {
            Width = 360,
            Spacing = 12,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE70F", title),
                box,
                StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, okBtn)
            }
        };
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 360, root);
        dlg.Opened += (_, _) => { box.Focus(FocusState.Programmatic); box.SelectAll(); };
        await StudioDialogChrome.TryShowDialogAsync(dlg);
        return result;
    }

    public static async Task ShowUpdateDialogAsync(XamlRoot xamlRoot)
    {
        var pal = new DialogPalette(xamlRoot);
        ContentDialog? dlg = null;
        var okBtn = StudioDialogChrome.CreateGoldButton("好");
        okBtn.Click += (_, _) => dlg?.Hide();

        bool english = LocalizationService.Shared.IsEnglish;
        var status = new TextBlock
        {
            Text = english ? "Checking the Phos release manifest…" : "正在读取 Phos 官方版本清单…",
            FontSize = 12.5, Foreground = pal.PrimaryText,
            IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap
        };
        Uri? releasePage = null;
        var pageBtn = StudioDialogChrome.CreateSubtleButton(pal, english ? "Release page" : "打开版本页面", translate: false);
        pageBtn.Visibility = Visibility.Collapsed;
        pageBtn.Click += async (_, _) => { if (releasePage != null) await Launcher.LaunchUriAsync(releasePage); };
        var root = new StackPanel { Width = 390, Spacing = 14 };
        root.Children.Add(StudioDialogChrome.CreateHeader(pal, "\uE896", "检查更新"));
        root.Children.Add(status);
        root.Children.Add(StudioDialogChrome.CreateFooterBar(pal, pageBtn, okBtn));
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 390, root);
        using var cancellation = new CancellationTokenSource();
        dlg.Closed += (_, _) => cancellation.Cancel();
        // The original project's release manifest tracks upstream Phos; it is not a Windows installer feed.
        async Task CheckAsync()
        {
            foreach (var address in new[] { "https://zenodeng.com/update.json", "https://zenophos.dpdns.org/update.json", "https://zenodeng.github.io/Phos/update.json" })
            {
                try
                {
                    string json = await UpdateClient.GetStringAsync(address, cancellation.Token);
                    using var manifest = JsonDocument.Parse(json);
                    var release = manifest.RootElement;
                    if (release.ValueKind != JsonValueKind.Object ||
                        !release.TryGetProperty("version", out var v) || v.ValueKind != JsonValueKind.String ||
                        !Version.TryParse(v.GetString(), out var version)) continue;
                    if (cancellation.IsCancellationRequested) return;
                    status.Text = english
                        ? $"Windows port {PhosAppInfo.Version} · Upstream Phos {version}"
                        : $"Windows 移植版 {PhosAppInfo.Version} · Phos 官方原版 {version}";
                    if (version > Version.Parse(PhosAppInfo.Version) && release.TryGetProperty("page", out var page) &&
                        page.ValueKind == JsonValueKind.String && Uri.TryCreate(page.GetString(), UriKind.Absolute, out var url) &&
                        url.Scheme == Uri.UriSchemeHttps)
                    {
                        releasePage = url;
                        pageBtn.Visibility = Visibility.Visible;
                    }
                    return;
                }
                catch (OperationCanceledException) when (cancellation.IsCancellationRequested) { return; }
                catch (Exception ex) when (ex is HttpRequestException or OperationCanceledException or JsonException) { }
            }
            if (!cancellation.IsCancellationRequested)
                status.Text = english ? $"Could not verify the upstream release. Installed version: {PhosAppInfo.Version}."
                    : $"暂时无法核对官方版本。当前安装的版本为 {PhosAppInfo.Version}。";
        }
        var check = CheckAsync();
        await StudioDialogChrome.TryShowDialogAsync(dlg);
        await check;
    }

    public static async Task<string?> ShowTextPromptAsync(XamlRoot xamlRoot, string title, string placeholder, string initial = "")
    {
        var pal = new DialogPalette(xamlRoot);
        var box = new TextBox { PlaceholderText = LocalizationService.Tr(placeholder), Text = initial, HorizontalAlignment = HorizontalAlignment.Stretch };
        string? output = null;
        ContentDialog? dlg = null;
        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dlg?.Hide();
        var saveBtn = StudioDialogChrome.CreateGoldButton("保存");
        saveBtn.IsEnabled = !string.IsNullOrWhiteSpace(box.Text);
        box.TextChanged += (_, _) => saveBtn.IsEnabled = !string.IsNullOrWhiteSpace(box.Text);
        saveBtn.Click += (_, _) =>
        {
            var val = box.Text.Trim();
            if (!string.IsNullOrEmpty(val)) output = val;
            dlg?.Hide();
        };

        var root = new StackPanel
        {
            Width = 360,
            Spacing = 14,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE70F", title),
                box,
                StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, saveBtn)
            }
        };
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 360, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
        return output;
    }

    public static async Task ShowPresetsDialogAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        NativeEngine engine,
        IntPtr imageHandle,
        bool hasPhoto,
        EditParams currentParams,
        Action<EditParams> applyPreset)
    {
        var pal = new DialogPalette(xamlRoot);
        var loaded = PresetStore.Load();
        var allPresets = loaded.Presets.ToList();
        int collectionFilter = 0; // 0 = All, 1 = Builtin, 2 = Personal
        Preset? selected = null;
        Preset? hovered = null;
        double amount = 1.0;
        int previewSeq = 0;
        bool closed = false;
        Task activeRender = Task.CompletedTask;
        ContentDialog? dlg = null;

        var searchBox = new TextBox { PlaceholderText = LocalizationService.Tr("搜索预设"), FontSize = 12 };
        var noteText = new TextBlock { FontSize = 11, Foreground = pal.SecondaryText, Visibility = Visibility.Collapsed, TextWrapping = TextWrapping.Wrap };
        if (!string.IsNullOrEmpty(loaded.ErrorMessage))
        {
            noteText.Text = LocalizationService.Tr(loaded.ErrorMessage);
            noteText.Foreground = pal.ErrorBrush;
            noteText.Visibility = Visibility.Visible;
        }

        var listHost = new StackPanel { Spacing = 3 };
        var listScroll = new ScrollViewer { Width = 176, Height = 210, Content = listHost };

        var previewImg = new Image { Stretch = Stretch.Uniform };
        var previewStatus = new TextBlock
        {
            Text = LocalizationService.Tr(hasPhoto ? "选择预设以预览" : "未打开照片"),
            FontSize = 11,
            Foreground = pal.SecondaryText,
            HorizontalAlignment = HorizontalAlignment.Center,
            VerticalAlignment = VerticalAlignment.Center,
            TextAlignment = TextAlignment.Center
        };
        var previewCard = new Border
        {
            Width = 236,
            Height = 172,
            CornerRadius = new CornerRadius(8),
            Background = pal.IsLight ? new SolidColorBrush(Color.FromArgb(255, 224, 224, 224)) : new SolidColorBrush(Color.FromArgb(255, 16, 16, 16)),
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.8),
            Child = new Grid { Children = { previewStatus, previewImg } }
        };
        var previewCaption = new TextBlock
        {
            Text = LocalizationService.Tr("当前照片预览"),
            FontSize = 11,
            Foreground = pal.SecondaryText,
            HorizontalAlignment = HorizontalAlignment.Center,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxWidth = 230
        };

        var applyBtn = StudioDialogChrome.CreateGoldButton("应用预设");

        bool SaveCatalog(List<Preset> next)
        {
            if (!string.IsNullOrEmpty(loaded.ErrorMessage)) return false;
            if (PresetStore.Save(next, out var error))
            {
                allPresets = next;
                noteText.Visibility = Visibility.Collapsed;
                return true;
            }
            noteText.Text = error;
            noteText.Foreground = pal.ErrorBrush;
            noteText.Visibility = Visibility.Visible;
            return false;
        }

        async void RefreshPreview()
        {
            if (closed) return;
            int seq = ++previewSeq;
            var target = hovered ?? selected;
            previewCaption.Text = target == null
                ? LocalizationService.Tr("当前照片预览")
                : (target.Builtin ? LocalizationService.Tr(target.Name) : target.Name);

            if (!hasPhoto || imageHandle == IntPtr.Zero || target == null)
            {
                previewImg.Source = null;
                previewStatus.Text = LocalizationService.Tr(hasPhoto ? "选择预设以预览" : "未打开照片");
                previewStatus.Visibility = Visibility.Visible;
                return;
            }

            previewStatus.Text = LocalizationService.Tr("生成预览中…");
            previewStatus.Visibility = previewImg.Source == null ? Visibility.Visible : Visibility.Collapsed;
            await Task.Delay(80);
            if (closed || seq != previewSeq) return;
            await activeRender;
            if (closed || seq != previewSeq) return;
            var scaledJson = target.Params.Scaled(amount).ToJson();
            var render = Task.Run(() =>
            {
                bool rendered = engine.RenderThumbnailBgra8(imageHandle, scaledJson, 460, out int rw, out int rh, out byte[] buf, out _);
                return (rendered, rw, rh, buf);
            });
            activeRender = render;
            var (ok, w, h, bytes) = await render;
            if (closed || seq != previewSeq) return;

            if (!ok || w <= 0 || h <= 0 || bytes.Length == 0)
            {
                previewImg.Source = null;
                previewStatus.Text = LocalizationService.Tr("无法生成预览");
                previewStatus.Visibility = Visibility.Visible;
                return;
            }

            var wb = new WriteableBitmap(w, h);
            using var s = wb.PixelBuffer.AsStream();
            s.Write(bytes, 0, Math.Min(bytes.Length, w * h * 4));
            wb.Invalidate();
            previewImg.Source = wb;
            previewStatus.Visibility = Visibility.Collapsed;
        }

        void RefreshList()
        {
            listHost.Children.Clear();
            string q = searchBox.Text.Trim();
            var shown = allPresets.Where(p =>
            {
                if (collectionFilter == 1 && !p.Builtin) return false;
                if (collectionFilter == 2 && p.Builtin) return false;
                if (string.IsNullOrEmpty(q)) return true;
                string trName = p.Builtin ? LocalizationService.Tr(p.Name) : p.Name;
                return p.Name.Contains(q, StringComparison.OrdinalIgnoreCase) ||
                       trName.Contains(q, StringComparison.OrdinalIgnoreCase);
            }).ToList();

            if (shown.Count == 0)
            {
                listHost.Children.Add(new TextBlock
                {
                    Text = LocalizationService.Tr("没有匹配的预设"),
                    FontSize = 11,
                    Foreground = pal.SecondaryText,
                    Margin = new Thickness(8, 24, 8, 24),
                    HorizontalAlignment = HorizontalAlignment.Center
                });
            }
            else
            {
                foreach (var preset in shown)
                {
                    bool isSel = ReferenceEquals(selected, preset) || selected?.Id == preset.Id;
                    string label = preset.Builtin ? LocalizationService.Tr(preset.Name) : preset.Name;

                    var rowGrid = new Grid { ColumnSpacing = 6 };
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    rowGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    rowGrid.Children.Add(new FontIcon
                    {
                        FontFamily = new FontFamily("Segoe Fluent Icons"),
                        Glyph = preset.Builtin ? "\uE734" : "\uE77B",
                        FontSize = 11.5,
                        Foreground = isSel ? pal.GoldBrush : pal.SecondaryText
                    });

                    var nameBlock = new TextBlock
                    {
                        Text = label,
                        FontSize = 11.5,
                        Foreground = pal.PrimaryText,
                        TextTrimming = TextTrimming.CharacterEllipsis,
                        VerticalAlignment = VerticalAlignment.Center
                    };
                    Grid.SetColumn(nameBlock, 1);
                    rowGrid.Children.Add(nameBlock);

                    if (isSel)
                    {
                        var chk = new FontIcon
                        {
                            FontFamily = new FontFamily("Segoe Fluent Icons"),
                            Glyph = "\uE73E",
                            FontSize = 11,
                            Foreground = pal.GoldBrush
                        };
                        Grid.SetColumn(chk, 2);
                        rowGrid.Children.Add(chk);
                    }

                    var captured = preset;
                    var itemBtn = new Button
                    {
                        Content = rowGrid,
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(8, 5, 8, 5),
                        CornerRadius = new CornerRadius(6),
                        BorderThickness = new Thickness(isSel ? 0.8 : 0),
                        BorderBrush = isSel ? pal.GoldBorderBrush : new SolidColorBrush(Colors.Transparent),
                        Background = isSel ? pal.GoldSoftBrush : new SolidColorBrush(Colors.Transparent)
                    };
                    itemBtn.Click += (_, _) =>
                    {
                        hovered = null;
                        selected = captured;
                        RefreshList();
                        RefreshPreview();
                    };
                    if (!preset.Builtin)
                    {
                        var remove = new MenuFlyoutItem { Text = LocalizationService.Tr("删除") };
                        remove.Click += (_, _) =>
                        {
                            if (!SaveCatalog(allPresets.Where(p => p.Id != captured.Id).ToList())) return;
                            if (selected?.Id == captured.Id) selected = null;
                            if (hovered?.Id == captured.Id) hovered = null;
                            RefreshList();
                            RefreshPreview();
                        };
                        itemBtn.ContextFlyout = new MenuFlyout { Items = { remove } };
                    }
                    itemBtn.PointerEntered += (_, _) => { hovered = captured; RefreshPreview(); };
                    itemBtn.PointerExited += (_, _) => { if (hovered?.Id == captured.Id) { hovered = null; RefreshPreview(); } };
                    listHost.Children.Add(itemBtn);
                }
            }

            applyBtn.IsEnabled = hasPhoto && selected != null;
        }

        var collSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["全部", "内置", "我的预设"], 0,
            idx => { collectionFilter = idx; RefreshList(); }, out _);
        searchBox.TextChanged += (_, _) => RefreshList();

        var importXmpBtn = StudioDialogChrome.CreateSubtleButton(pal, "导入 LR .xmp…", compact: true);
        importXmpBtn.IsEnabled = string.IsNullOrEmpty(loaded.ErrorMessage);
        importXmpBtn.Click += async (_, _) =>
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".xmp");
            InitializeWithWindow.Initialize(picker, hwnd);
            var files = await picker.PickMultipleFilesAsync();
            if (files == null || files.Count == 0) return;
            var imported = new List<Preset>();
            foreach (var f in files)
            {
                var p = XmpSidecar.ParsePreset(f.Path);
                if (p != null) imported.Add(p);
            }
            if (imported.Count == 0)
            {
                noteText.Text = LocalizationService.Tr("未从所选 XMP 中解析出有效调色预设");
                noteText.Foreground = pal.SecondaryText;
                noteText.Visibility = Visibility.Visible;
                return;
            }
            if (SaveCatalog(allPresets.Concat(imported).ToList()))
            {
                selected = imported.Last();
                noteText.Text = $"{LocalizationService.Tr("已导入")} {imported.Count} {LocalizationService.Tr("个 XMP 预设")}";
                noteText.Foreground = pal.SuccessBrush;
                noteText.Visibility = Visibility.Visible;
                RefreshList();
                RefreshPreview();
            }
        };

        var doneHeaderBtn = StudioDialogChrome.CreateSubtleButton(pal, "完成", compact: true);
        doneHeaderBtn.Click += (_, _) => dlg?.Hide();

        var strengthRow = new SliderRow("presetStrength", "预设强度", 0, 200, 100, "%", step: 5);
        strengthRow.ValueLiveChanged += v => { amount = v / 100.0; RefreshPreview(); };
        strengthRow.ValueCommitted += v => { amount = v / 100.0; RefreshPreview(); };

        var saveNameBox = new TextBox { PlaceholderText = LocalizationService.Tr("保存当前调整为新预设"), FontSize = 12 };
        var savePresetBtn = StudioDialogChrome.CreateSubtleButton(pal, "保存", compact: true);
        savePresetBtn.IsEnabled = false;
        saveNameBox.TextChanged += (_, _) => savePresetBtn.IsEnabled = hasPhoto &&
            string.IsNullOrEmpty(loaded.ErrorMessage) && !string.IsNullOrWhiteSpace(saveNameBox.Text);
        savePresetBtn.Click += (_, _) =>
        {
            var nm = saveNameBox.Text.Trim();
            if (string.IsNullOrEmpty(nm) || !hasPhoto) return;
            var np = new Preset
            {
                Name = nm.Length > 120 ? nm[..120] : nm,
                Params = currentParams.Clone(),
                Builtin = false
            };
            if (SaveCatalog(allPresets.Append(np).ToList()))
            {
                saveNameBox.Text = "";
                selected = np;
                RefreshList();
                RefreshPreview();
            }
        };

        var saveGrid = new Grid { ColumnSpacing = 8 };
        saveGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        saveGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        saveGrid.Children.Add(saveNameBox);
        Grid.SetColumn(savePresetBtn, 1);
        saveGrid.Children.Add(savePresetBtn);

        var splitGrid = new Grid { ColumnSpacing = 12 };
        splitGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        splitGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        splitGrid.Children.Add(new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(4),
            Background = pal.CardBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.7),
            Child = listScroll
        });
        var rightPreview = new StackPanel { Spacing = 6, Children = { previewCard, previewCaption } };
        Grid.SetColumn(rightPreview, 1);
        splitGrid.Children.Add(rightPreview);

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dlg?.Hide();
        applyBtn.Click += (_, _) =>
        {
            if (selected != null && hasPhoto)
            {
                applyPreset(selected.Params.Scaled(amount));
                dlg?.Hide();
            }
        };

        var root = new StackPanel
        {
            Width = 456,
            Spacing = 10,
            Children =
            {
                StudioDialogChrome.CreateHeader(
                    pal, "\uF0E2", "预设",
                    trailing: new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { importXmpBtn, doneHeaderBtn } }),
                collSeg,
                searchBox,
                noteText,
                splitGrid,
                strengthRow,
                saveGrid,
                StudioDialogChrome.CreateFooterBar(
                    pal,
                    new TextBlock { Text = LocalizationService.Tr("预览不会改动照片"), FontSize = 11, Foreground = pal.SecondaryText },
                    cancelBtn, applyBtn)
            }
        };

        RefreshList();
        RefreshPreview();
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 456, root);
        dlg.Closing += async (_, args) =>
        {
            closed = true;
            if (activeRender.IsCompleted) return;
            var defer = args.GetDeferral();
            try { await activeRender; }
            finally { defer.Complete(); }
        };
        await StudioDialogChrome.TryShowDialogAsync(dlg);
    }

    public static async Task ShowSnapshotsDialogAsync(
        XamlRoot xamlRoot,
        IReadOnlyList<EditSnapshot> snapshots,
        EditParams currentParams,
        bool hasPhoto,
        Func<List<EditSnapshot>, bool> persistSnapshots,
        Action<EditParams> restoreSnapshot)
    {
        var pal = new DialogPalette(xamlRoot);
        var drafts = PhosJson.DeepClone(snapshots.ToList());
        ContentDialog? dlg = null;

        var newNameBox = new TextBox { PlaceholderText = LocalizationService.Tr("快照名称"), FontSize = 12 };
        var addBtn = StudioDialogChrome.CreateSubtleButton(pal, "添加", compact: true);
        addBtn.IsEnabled = hasPhoto && !string.IsNullOrWhiteSpace(newNameBox.Text);
        newNameBox.TextChanged += (_, _) => addBtn.IsEnabled = hasPhoto && !string.IsNullOrWhiteSpace(newNameBox.Text);

        var listHost = new StackPanel { Spacing = 8 };
        var errText = new TextBlock { FontSize = 11, Foreground = pal.ErrorBrush, Visibility = Visibility.Collapsed };
        var saveBtn = StudioDialogChrome.CreateGoldButton("保存");

        void RefreshList()
        {
            listHost.Children.Clear();
            if (drafts.Count == 0)
            {
                listHost.Children.Add(new TextBlock
                {
                    Text = LocalizationService.Tr("暂无快照"),
                    FontSize = 12,
                    Foreground = pal.SecondaryText,
                    HorizontalAlignment = HorizontalAlignment.Center,
                    Margin = new Thickness(0, 70, 0, 70)
                });
            }
            else
            {
                for (int i = drafts.Count - 1; i >= 0; i--)
                {
                    var snap = drafts[i];
                    var nameInput = new TextBox { Text = snap.Name, FontSize = 12 };
                    nameInput.TextChanged += (_, _) =>
                    {
                        snap.Name = nameInput.Text;
                        saveBtn.IsEnabled = drafts.All(s => !string.IsNullOrWhiteSpace(s.Name));
                    };
                    var dt = snap.CreatedAt.LocalDateTime.ToString("yyyy-MM-dd HH:mm");
                    var leftCol = new StackPanel
                    {
                        Spacing = 4,
                        Children =
                        {
                            nameInput,
                            new TextBlock { Text = dt, FontSize = 10.5, Foreground = pal.SecondaryText }
                        }
                    };

                    var restoreBtn = StudioDialogChrome.CreateSubtleButton(pal, "恢复", compact: true);
                    restoreBtn.Click += (_, _) =>
                    {
                        if (drafts.Any(s => string.IsNullOrWhiteSpace(s.Name))) return;
                        if (persistSnapshots(drafts))
                        {
                            restoreSnapshot(snap.Params.Clone());
                            dlg?.Hide();
                        }
                        else
                        {
                            errText.Text = LocalizationService.Tr("快照保存失败，原记录已保留");
                            errText.Visibility = Visibility.Visible;
                        }
                    };

                    var trashBtn = new Button
                    {
                        Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE74D", FontSize = 12 },
                        Padding = new Thickness(7, 5, 7, 5),
                        CornerRadius = new CornerRadius(6),
                        Background = pal.SubtleBg,
                        BorderBrush = pal.Hairline,
                        BorderThickness = new Thickness(0.6)
                    };
                    ToolTipService.SetToolTip(trashBtn, LocalizationService.Tr("移除快照"));
                    trashBtn.Click += (_, _) =>
                    {
                        drafts.Remove(snap);
                        RefreshList();
                    };

                    var cardGrid = new Grid { ColumnSpacing = 8 };
                    cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    cardGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    cardGrid.Children.Add(leftCol);
                    restoreBtn.VerticalAlignment = VerticalAlignment.Center;
                    Grid.SetColumn(restoreBtn, 1);
                    cardGrid.Children.Add(restoreBtn);
                    trashBtn.VerticalAlignment = VerticalAlignment.Center;
                    Grid.SetColumn(trashBtn, 2);
                    cardGrid.Children.Add(trashBtn);

                    listHost.Children.Add(new Border
                    {
                        CornerRadius = new CornerRadius(8),
                        Padding = new Thickness(10),
                        Background = pal.CardBg,
                        BorderBrush = pal.Hairline,
                        BorderThickness = new Thickness(0.7),
                        Child = cardGrid
                    });
                }
            }
            saveBtn.IsEnabled = drafts.All(s => !string.IsNullOrWhiteSpace(s.Name));
        }

        void AddDraft()
        {
            var trimmed = newNameBox.Text.Trim();
            if (string.IsNullOrEmpty(trimmed) || !hasPhoto) return;
            drafts.Add(new EditSnapshot
            {
                Name = trimmed.Length > 120 ? trimmed[..120] : trimmed,
                Params = currentParams.Clone()
            });
            newNameBox.Text = "";
            RefreshList();
        }

        addBtn.Click += (_, _) => AddDraft();
        newNameBox.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { AddDraft(); e.Handled = true; } };

        var addRow = new Grid { ColumnSpacing = 8 };
        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        addRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        addRow.Children.Add(newNameBox);
        Grid.SetColumn(addBtn, 1);
        addRow.Children.Add(addBtn);

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dlg?.Hide();
        saveBtn.Click += (_, _) =>
        {
            if (persistSnapshots(drafts))
            {
                dlg?.Hide();
            }
            else
            {
                errText.Text = LocalizationService.Tr("快照保存失败，原记录已保留");
                errText.Visibility = Visibility.Visible;
            }
        };

        var root = new StackPanel
        {
            Width = 450,
            Spacing = 12,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE7C3", "命名快照", LocalizationService.Tr("保存调整的不同版本，原始照片始终保留")),
                addRow,
                new Border
                {
                    Height = 250,
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(8),
                    Background = pal.SubtleBg,
                    BorderBrush = pal.Hairline,
                    BorderThickness = new Thickness(0.7),
                    Child = new ScrollViewer { Content = listHost }
                },
                errText,
                StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, saveBtn)
            }
        };

        RefreshList();
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 450, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
    }

    public static async Task<SyncDialogResult?> ShowSyncDialogAsync(
        XamlRoot xamlRoot,
        string currentPhotoName,
        bool hasCopiedParams,
        string copiedFromName,
        int targetCountFromCurrent,
        int targetCountFromCopied)
    {
        var pal = new DialogPalette(xamlRoot);
        bool useCopied = false;
        ContentDialog? dlg = null;
        SyncDialogResult? result = null;

        var groups = new (EditGroup flag, string label)[]
        {
            (EditGroup.WhiteBalance, "白平衡"),
            (EditGroup.Tone, "基本"),
            (EditGroup.Color, "色彩"),
            (EditGroup.Detail, "细节"),
            (EditGroup.Effects, "效果"),
            (EditGroup.Lens, "镜头校正"),
            (EditGroup.Geometry, "变换与裁剪"),
            (EditGroup.Masks, "局部调整（蒙版）")
        };

        var sourceSub = new TextBlock
        {
            Text = currentPhotoName,
            FontSize = 11.5,
            Foreground = pal.SecondaryText,
            TextTrimming = TextTrimming.CharacterEllipsis
        };
        var targetCountLbl = new TextBlock { FontSize = 12, Foreground = pal.SecondaryText };
        var syncBtn = StudioDialogChrome.CreateGoldButton("同步");

        var checks = new List<(EditGroup flag, CheckBox box)>();
        var groupChecksPanel = new StackPanel { Spacing = 6 };
        foreach (var (flag, label) in groups)
        {
            var cb = new CheckBox
            {
                Content = LocalizationService.Tr(label),
                IsChecked = EditGroup.Defaults.HasFlag(flag),
                FontSize = 12
            };
            cb.Checked += (_, _) => UpdateState();
            cb.Unchecked += (_, _) => UpdateState();
            checks.Add((flag, cb));
            groupChecksPanel.Children.Add(cb);
        }

        void UpdateState()
        {
            int count = useCopied ? targetCountFromCopied : targetCountFromCurrent;
            targetCountLbl.Text = $"{count} {LocalizationService.Tr("张目标照片")}";
            sourceSub.Text = useCopied ? copiedFromName : currentPhotoName;
            bool anyGroup = checks.Any(c => c.box.IsChecked == true);
            syncBtn.IsEnabled = count > 0 && anyGroup;
        }

        var sourceSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["当前照片", "已复制的调整"], 0,
            idx =>
            {
                if (idx == 1 && !hasCopiedParams) return;
                useCopied = idx == 1;
                UpdateState();
            }, out _);
        var sourcePicker = new ContentControl
        {
            Content = sourceSeg,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            IsEnabled = hasCopiedParams
        };

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dlg?.Hide();
        syncBtn.Click += (_, _) =>
        {
            EditGroup mask = EditGroup.None;
            foreach (var (flag, cb) in checks)
                if (cb.IsChecked == true) mask |= flag;
            if (mask != EditGroup.None)
                result = new SyncDialogResult(mask, useCopied);
            dlg?.Hide();
        };

        var root = new StackPanel
        {
            Width = 420,
            Spacing = 12,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE895", "同步调整"),
                sourcePicker,
                sourceSub,
                StudioDialogChrome.CreateFormSection(pal, "同步参数组", groupChecksPanel),
                StudioDialogChrome.CreateFooterBar(pal, targetCountLbl, cancelBtn, syncBtn)
            }
        };

        UpdateState();
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 420, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
        return result;
    }

    public static async Task ShowLensProfileDialogAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        NativeEngine engine,
        PhosImageInfo info,
        LensCorrection? current,
        bool hasPhoto,
        Action<LensCorrection> applyLens)
    {
        var pal = new DialogPalette(xamlRoot);
        var profilesJson = engine.LensListJson();
        using var doc = JsonDocument.Parse(string.IsNullOrWhiteSpace(profilesJson) ? "[]" : profilesJson);
        var entries = doc.RootElement.EnumerateArray().Select(e => new
        {
            Id = e.GetProperty("id").GetString() ?? "",
            Title = e.GetProperty("title").GetString() ?? "",
            Crop = e.GetProperty("crop").GetDouble()
        }).ToList();

        string? selectedId = current?.ProfileID;
        string selectionMethod = current?.SelectionMethod ?? "manual";
        double focal = info.FocalLengthMm > 0 ? info.FocalLengthMm : (current?.CaptureFocal ?? 50);
        double aperture = info.Aperture > 0 ? info.Aperture : (current?.CaptureAperture ?? 5.6);
        double distance = current?.CaptureDistance ?? 10.0;
        double crop = current?.CameraCrop ?? 1.0;

        ContentDialog? dlg = null;
        var profileRoot = new StackPanel { Width = 600, Spacing = 10 };
        var guideRoot = new StackPanel { Width = 600, Spacing = 12, Visibility = Visibility.Collapsed };

        var guideBtn = StudioDialogChrome.CreateSubtleButton(pal, "导入指引", compact: true);
        var closeBtn = StudioDialogChrome.CreateSubtleButton(pal, "完成", compact: true);
        closeBtn.Click += (_, _) => dlg?.Hide();

        var searchBox = new TextBox { PlaceholderText = LocalizationService.Tr("搜索镜头（例如 EF 24-105）"), FontSize = 12 };
        var countLabel = new TextBlock { FontSize = 11, Foreground = pal.SecondaryText, VerticalAlignment = VerticalAlignment.Center };
        var statusLbl = new TextBlock { FontSize = 11, Foreground = pal.SecondaryText, TextWrapping = TextWrapping.Wrap, Visibility = Visibility.Collapsed };
        var capsText = new TextBlock { FontSize = 11.5, Foreground = pal.SecondaryText, TextWrapping = TextWrapping.Wrap };
        var confirmChk = new CheckBox
        {
            Content = LocalizationService.Tr("已核对镜头与拍摄参数，确认照片未重复应用同类校正。"),
            IsChecked = false,
            FontSize = 11.5
        };
        var applyBtn = StudioDialogChrome.CreateGoldButton("应用到当前照片");
        var listHost = new StackPanel { Spacing = 2, Padding = new Thickness(4) };

        LensCorrection? ResolveCurrent()
        {
            if (string.IsNullOrEmpty(selectedId)) return null;
            var rJson = engine.LensResolveJson(selectedId, focal, aperture, distance, crop);
            var lc = JsonSerializer.Deserialize<LensCorrection>(rJson, PhosJson.SerializerOptions);
            return lc != null && !string.IsNullOrEmpty(lc.Name) ? lc : null;
        }

        void UpdateResolvedState()
        {
            var resolved = ResolveCurrent();
            if (resolved != null)
            {
                string d = resolved.Distortion != null ? "✓ 畸变校正" : "— 畸变校正";
                string t = resolved.Tca != null ? "✓ 横向色差校正" : "— 横向色差校正";
                string v = resolved.Vignetting != null ? "✓ 暗角补偿" : "— 暗角补偿";
                capsText.Text = $"{LocalizationService.Tr(d)}   ·   {LocalizationService.Tr(t)}   ·   {LocalizationService.Tr(v)}";
            }
            else
            {
                capsText.Text = LocalizationService.Tr("请选择适用配置；焦距须在标定范围内，机身传感器不可大于标定传感器。");
            }
            applyBtn.IsEnabled = hasPhoto && resolved != null && confirmChk.IsChecked == true;
        }

        void RefreshList()
        {
            listHost.Children.Clear();
            string q = searchBox.Text.Trim();
            var matches = entries.Where(e => string.IsNullOrEmpty(q) || e.Title.Contains(q, StringComparison.OrdinalIgnoreCase)).ToList();
            countLabel.Text = $"{LocalizationService.Tr("可用镜头")}：{entries.Count}";

            if (matches.Count == 0)
            {
                listHost.Children.Add(new TextBlock
                {
                    Text = LocalizationService.Tr("没有匹配的镜头，请导入配置。"),
                    FontSize = 11.5,
                    Foreground = pal.SecondaryText,
                    Margin = new Thickness(8)
                });
            }
            else
            {
                foreach (var item in matches)
                {
                    bool isSel = item.Id == selectedId;
                    var row = new Grid { ColumnSpacing = 8 };
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                    row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                    row.Children.Add(new FontIcon
                    {
                        FontFamily = new FontFamily("Segoe Fluent Icons"),
                        Glyph = isSel ? "\uE73E" : "\uEA3A",
                        FontSize = 12,
                        Foreground = isSel ? pal.GoldBrush : pal.SecondaryText
                    });
                    var t = new TextBlock
                    {
                        Text = item.Title,
                        FontSize = 12,
                        Foreground = pal.PrimaryText,
                        TextTrimming = TextTrimming.CharacterEllipsis
                    };
                    Grid.SetColumn(t, 1);
                    row.Children.Add(t);
                    var c = new TextBlock { Text = $"×{item.Crop:0.##}", FontSize = 11, Foreground = pal.SecondaryText };
                    Grid.SetColumn(c, 2);
                    row.Children.Add(c);

                    var capturedId = item.Id;
                    var btn = new Button
                    {
                        Content = row,
                        HorizontalAlignment = HorizontalAlignment.Stretch,
                        HorizontalContentAlignment = HorizontalAlignment.Stretch,
                        Padding = new Thickness(8, 5, 8, 5),
                        CornerRadius = new CornerRadius(6),
                        BorderThickness = new Thickness(0),
                        Background = isSel ? pal.GoldSoftBrush : new SolidColorBrush(Colors.Transparent)
                    };
                    btn.Click += (_, _) =>
                    {
                        selectedId = capturedId;
                        selectionMethod = "manual";
                        confirmChk.IsChecked = false;
                        statusLbl.Visibility = Visibility.Collapsed;
                        RefreshList();
                        UpdateResolvedState();
                    };
                    listHost.Children.Add(btn);
                }
            }
        }

        NumberBox NumField(double val, double min, double max, double step, Action<double> onChanged)
        {
            var nb = new NumberBox
            {
                Value = val,
                Minimum = min,
                Maximum = max,
                SmallChange = step,
                SpinButtonPlacementMode = NumberBoxSpinButtonPlacementMode.Compact,
                FontSize = 11.5
            };
            nb.ValueChanged += (_, e) =>
            {
                if (double.IsFinite(e.NewValue))
                {
                    onChanged(e.NewValue);
                    UpdateResolvedState();
                }
            };
            return nb;
        }

        var focalNb = NumField(focal, 1, 2000, 1, v => focal = v);
        var apertureNb = NumField(aperture, 0.7, 64, 0.1, v => aperture = v);
        var cropNb = NumField(crop, 0.5, 5.0, 0.05, v => crop = v);
        var distNb = NumField(distance, 0.1, 1000, 1, v => distance = v);

        var paramGrid = new Grid { ColumnSpacing = 10, RowSpacing = 6 };
        paramGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        paramGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        paramGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        paramGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        paramGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        paramGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        void PlaceParam(int r, int c, string label, FrameworkElement fe)
        {
            var tb = new TextBlock { Text = LocalizationService.Tr(label), FontSize = 11.5, Foreground = pal.SecondaryText, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetRow(tb, r); Grid.SetColumn(tb, c); paramGrid.Children.Add(tb);
            Grid.SetRow(fe, r); Grid.SetColumn(fe, c + 1); paramGrid.Children.Add(fe);
        }
        PlaceParam(0, 0, "焦距（mm）", focalNb);
        PlaceParam(0, 2, "光圈（f）", apertureNb);
        PlaceParam(1, 0, "机身裁切系数", cropNb);
        PlaceParam(1, 2, "对焦距离（m）", distNb);

        var autoBtn = StudioDialogChrome.CreateSubtleButton(pal, "自动匹配", compact: true);
        autoBtn.Click += (_, _) =>
        {
            var mJson = engine.LensAutoMatchJson(info.CameraModel ?? "", info.LensModel ?? "", focal, aperture);
            var matched = JsonSerializer.Deserialize<LensCorrection>(mJson, PhosJson.SerializerOptions);
            if (matched != null && !string.IsNullOrEmpty(matched.ProfileID))
            {
                selectedId = matched.ProfileID;
                selectionMethod = "auto";
                confirmChk.IsChecked = false;
                statusLbl.Text = $"{LocalizationService.Tr("已找到同名镜头，请核对焦距、光圈及机身裁切系数。")}: {matched.Name}";
                statusLbl.Foreground = pal.SuccessBrush;
                statusLbl.Visibility = Visibility.Visible;
            }
            else
            {
                selectedId = null;
                statusLbl.Text = LocalizationService.Tr("无法唯一匹配，请搜索并手动选择镜头。");
                statusLbl.Foreground = pal.ErrorBrush;
                statusLbl.Visibility = Visibility.Visible;
            }
            RefreshList();
            UpdateResolvedState();
        };

        var importXmlBtn = StudioDialogChrome.CreateSubtleButton(pal, "导入 XML…", compact: true);
        importXmlBtn.Click += async (_, _) =>
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".xml");
            InitializeWithWindow.Initialize(picker, hwnd);
            var f = await picker.PickSingleFileAsync();
            if (f == null) return;
            if (engine.LensImportXml(f.Path, out int cnt, out var err))
            {
                using var doc2 = JsonDocument.Parse(engine.LensListJson());
                entries = doc2.RootElement.EnumerateArray().Select(e => new
                {
                    Id = e.GetProperty("id").GetString() ?? "",
                    Title = e.GetProperty("title").GetString() ?? "",
                    Crop = e.GetProperty("crop").GetDouble()
                }).ToList();
                statusLbl.Text = $"{LocalizationService.Tr("已导入")} {cnt} {LocalizationService.Tr("款可用镜头。")}";
                statusLbl.Foreground = pal.SuccessBrush;
                statusLbl.Visibility = Visibility.Visible;
                RefreshList();
                UpdateResolvedState();
            }
            else
            {
                statusLbl.Text = err;
                statusLbl.Foreground = pal.ErrorBrush;
                statusLbl.Visibility = Visibility.Visible;
            }
        };

        searchBox.TextChanged += (_, _) => RefreshList();
        confirmChk.Checked += (_, _) => UpdateResolvedState();
        confirmChk.Unchecked += (_, _) => UpdateResolvedState();

        applyBtn.Click += (_, _) =>
        {
            var lc = ResolveCurrent();
            if (lc == null || confirmChk.IsChecked != true) return;
            lc.SelectionMethod = selectionMethod;
            lc.CaptureFocal = focal;
            lc.CaptureAperture = aperture;
            lc.CaptureDistance = distance;
            lc.CameraCrop = crop;
            applyLens(lc);
            dlg?.Hide();
        };

        var actionRow = new Grid { ColumnSpacing = 8 };
        actionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        actionRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        actionRow.Children.Add(autoBtn);
        Grid.SetColumn(importXmlBtn, 1);
        actionRow.Children.Add(importXmlBtn);
        countLabel.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(countLabel, 2);
        actionRow.Children.Add(countLabel);

        profileRoot.Children.Add(StudioDialogChrome.CreateHeader(
            pal, "\uE722", "镜头配置校正",
            string.IsNullOrWhiteSpace(info.LensModel) ? LocalizationService.Tr("照片未提供镜头名称，可手动选择。") : info.LensModel,
            trailing: new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { guideBtn, closeBtn } }));
        profileRoot.Children.Add(actionRow);
        profileRoot.Children.Add(searchBox);
        profileRoot.Children.Add(new Border
        {
            Height = 165,
            CornerRadius = new CornerRadius(8),
            Background = pal.CardBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.7),
            Child = new ScrollViewer { Content = listHost }
        });
        profileRoot.Children.Add(paramGrid);
        profileRoot.Children.Add(new TextBlock
        {
            Text = LocalizationService.Tr("全画幅填 1；Canon APS-C 通常为 1.6。请核对机身；增距镜、减焦镜和已裁切图片不自动推断。"),
            FontSize = 10.5,
            Foreground = pal.SecondaryText,
            TextWrapping = TextWrapping.Wrap
        });
        profileRoot.Children.Add(capsText);
        profileRoot.Children.Add(statusLbl);
        profileRoot.Children.Add(confirmChk);
        profileRoot.Children.Add(StudioDialogChrome.CreateFooterBar(
            pal,
            new TextBlock { Text = LocalizationService.Tr("应用后可撤销；暗角补偿默认关闭。"), FontSize = 11, Foreground = pal.SecondaryText },
            applyBtn));

        // Inline Guide View (LensImportGuide.swift, swapping inside single dialog)
        var backToProfileBtn = StudioDialogChrome.CreateSubtleButton(pal, "返回配置", "\uE72B", compact: true);
        var guideDoneBtn = StudioDialogChrome.CreateGoldButton("完成");
        guideDoneBtn.Click += (_, _) => dlg?.Hide();

        string[] guideSteps =
        [
            "适马 16–300：内置 16–300mm F3.5–6.7 DC OS Contemporary 025 的畸变及横向色差数据，不含暗角数据。标定来自 Fujifilm X-S20，裁切系数 1.534；使用其他机身时请填写实际机身裁切系数，并检查实拍效果。",
            "1. 获取配置：内置常用镜头配置，包含适马 16–300 与 EF 镜头。其他镜头可从 Lensfun 官方数据库下载对应 XML；请保存原始文件，不要保存网页。",
            "2. 导入：选择「镜头配置与导入…」→「导入 XML…」。只接受 Lensfun lensdatabase v1/v2 XML，不会修改源文件。有效配置会复制到本机配置库。",
            "3. 核对匹配：自动匹配只接受唯一同名结果。转接或缺少 EXIF 时，手动选择镜头，填写焦距、光圈、机身裁切系数和对焦距离。不要把标定裁切系数当成机身裁切系数。",
            "4. 应用：核对后应用到当前照片，再分别启用畸变、色差和暗角补偿。暗角采用最接近实测采样，默认关闭，最大增益限制为 4 倍，避免过度放大噪点。",
            "5. 检查：使用原图对比观察直线、边缘和四角。自动裁边通过缩放保留输出尺寸；关闭后可能出现透明边缘。配置及所用系数会写入编辑旁档，导出和预览共用校正。",
            "支持范围：直线镜头；畸变 poly3 / poly5 / ptlens，色差 linear / poly3，暗角 pa。不支持鱼眼、ACM、偏心中心、LCP 和压缩包；不支持的数据不会启用。",
            "避免重复校正：JPEG/HEIF、手机照片及部分 RAW 解码可能已做镜头校正。只在确认未做相同校正时启用；增距镜、减焦镜、移轴或预裁切图片需专用标定。",
            $"配置位置：{AppPaths.UserLensProfilesDirectory}。导入配置长期保留；已有编辑保存系数快照，删除配置文件也不会改变已保存编辑。"
        ];
        var guideStack = new StackPanel { Spacing = 10, Padding = new Thickness(0, 0, 8, 0) };
        foreach (var step in guideSteps)
        {
            guideStack.Children.Add(new TextBlock
            {
                Text = LocalizationService.Tr(step),
                FontSize = 12,
                Foreground = pal.PrimaryText,
                TextWrapping = TextWrapping.Wrap
            });
        }

        var openDbBtn = StudioDialogChrome.CreateSubtleButton(pal, "打开 Lensfun 官方配置库", "\uE8A7", compact: true);
        openDbBtn.Click += (_, _) =>
        {
            Process.Start(new ProcessStartInfo("https://github.com/lensfun/lensfun/tree/master/data/db") { UseShellExecute = true });
        };

        guideRoot.Children.Add(StudioDialogChrome.CreateHeader(pal, "\uE897", "镜头配置导入指引", trailing: backToProfileBtn));
        guideRoot.Children.Add(new ScrollViewer { Height = 380, Content = guideStack });
        guideRoot.Children.Add(StudioDialogChrome.CreateFooterBar(
            pal,
            new StackPanel
            {
                Spacing = 4,
                Children =
                {
                    openDbBtn,
                    new TextBlock { Text = "Lensfun database © Lensfun contributors · CC BY-SA 3.0", FontSize = 10.5, Foreground = pal.SecondaryText }
                }
            },
            guideDoneBtn));

        guideBtn.Click += (_, _) =>
        {
            profileRoot.Visibility = Visibility.Collapsed;
            guideRoot.Visibility = Visibility.Visible;
        };
        backToProfileBtn.Click += (_, _) =>
        {
            guideRoot.Visibility = Visibility.Collapsed;
            profileRoot.Visibility = Visibility.Visible;
        };

        var container = new Grid { Children = { profileRoot, guideRoot } };
        RefreshList();
        UpdateResolvedState();
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 600, container);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
    }

    public static async Task ShowPhotoInfoDialogAsync(
        XamlRoot xamlRoot,
        PhotoItem item,
        PhosImageInfo info,
        int outputWidth,
        int outputHeight,
        bool hdrScrgbActive,
        Action<List<string>> saveKeywords)
    {
        var pal = new DialogPalette(xamlRoot);
        ContentDialog? dlg = null;
        var keywords = new List<string>(item.Keywords);

        string shutter = info.ShutterSeconds > 0
            ? (info.ShutterSeconds >= 1 ? $"{info.ShutterSeconds:0.#}s" : $"1/{Math.Max(1, Math.Round(1.0 / info.ShutterSeconds))}s")
            : "—";

        var metaPanel = new StackPanel { Spacing = 6 };
        void MetaRow(string label, string val)
        {
            var g = new Grid { ColumnSpacing = 8 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(96) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(new TextBlock { Text = LocalizationService.Tr(label), FontSize = 11.5, Foreground = pal.SecondaryText });
            var v = new TextBlock { Text = val, FontSize = 11.5, Foreground = pal.PrimaryText, HorizontalAlignment = HorizontalAlignment.Right, IsTextSelectionEnabled = true, TextWrapping = TextWrapping.Wrap };
            Grid.SetColumn(v, 1);
            g.Children.Add(v);
            metaPanel.Children.Add(g);
        }

        MetaRow("原图尺寸", info.Width > 0 ? $"{info.Width} × {info.Height}" : "—");
        MetaRow("当前输出", outputWidth > 0 ? $"{outputWidth} × {outputHeight}" : "—");
        MetaRow("相机", string.IsNullOrWhiteSpace(info.CameraModel) ? "—" : $"{info.CameraMake} {info.CameraModel}".Trim());
        MetaRow("镜头", string.IsNullOrWhiteSpace(info.LensModel) ? "—" : info.LensModel);
        MetaRow("ISO", info.Iso > 0 ? info.Iso.ToString("0") : "—");
        MetaRow("快门", shutter);
        MetaRow("光圈", info.Aperture > 0 ? $"f/{info.Aperture:0.0}" : "—");
        MetaRow("焦距", info.FocalLengthMm > 0 ? $"{info.FocalLengthMm:0.#} mm" : "—");
        MetaRow("显示管线", hdrScrgbActive ? "DXGI scRGB 16F HDR" : "DXGI BGRA8 SDR");

        // Keywords section (matching WorkspacePhotoInformation)
        var chipsPanel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 5 };
        var chipsScroll = new ScrollViewer
        {
            HorizontalScrollBarVisibility = ScrollBarVisibility.Auto,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled,
            Content = chipsPanel
        };
        var kwInput = new TextBox { PlaceholderText = LocalizationService.Tr("添加关键词（回车保存）"), FontSize = 11.5 };
        var kwAddBtn = StudioDialogChrome.CreateSubtleButton(pal, "添加", compact: true);

        void RefreshKeywords()
        {
            chipsPanel.Children.Clear();
            chipsScroll.Visibility = keywords.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
            foreach (var kw in keywords)
            {
                var captured = kw;
                var rmBtn = new Button
                {
                    Content = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE711", FontSize = 8 },
                    Padding = new Thickness(3, 1, 3, 1),
                    MinWidth = 16,
                    MinHeight = 16,
                    Background = new SolidColorBrush(Colors.Transparent),
                    BorderThickness = new Thickness(0)
                };
                rmBtn.Click += (_, _) =>
                {
                    keywords.Remove(captured);
                    saveKeywords(new List<string>(keywords));
                    RefreshKeywords();
                };
                var pill = new Border
                {
                    CornerRadius = new CornerRadius(10),
                    Padding = new Thickness(8, 3, 5, 3),
                    Background = pal.GoldSoftBrush,
                    BorderBrush = pal.GoldBorderBrush,
                    BorderThickness = new Thickness(0.6),
                    Child = new StackPanel
                    {
                        Orientation = Orientation.Horizontal,
                        Spacing = 4,
                        Children =
                        {
                            new TextBlock { Text = kw, FontSize = 11, Foreground = pal.PrimaryText, VerticalAlignment = VerticalAlignment.Center },
                            rmBtn
                        }
                    }
                };
                chipsPanel.Children.Add(pill);
            }
        }

        void AddKeyword()
        {
            var trimmed = kwInput.Text.Trim();
            if (string.IsNullOrEmpty(trimmed)) return;
            if (!keywords.Contains(trimmed, StringComparer.OrdinalIgnoreCase))
            {
                keywords.Add(trimmed);
                saveKeywords(new List<string>(keywords));
                RefreshKeywords();
            }
            kwInput.Text = "";
        }

        kwAddBtn.Click += (_, _) => AddKeyword();
        kwInput.KeyDown += (_, e) => { if (e.Key == VirtualKey.Enter) { AddKeyword(); e.Handled = true; } };

        var kwRow = new Grid { ColumnSpacing = 6 };
        kwRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        kwRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        kwRow.Children.Add(kwInput);
        Grid.SetColumn(kwAddBtn, 1);
        kwRow.Children.Add(kwAddBtn);

        var revealBtn = StudioDialogChrome.CreateSubtleButton(pal, "在资源管理器中显示", "\uE8B7", compact: true);
        revealBtn.Click += (_, _) =>
        {
            if (File.Exists(item.FilePath))
                Process.Start(new ProcessStartInfo("explorer.exe", $"/select,\"{item.FilePath}\"") { UseShellExecute = true });
        };
        var doneBtn = StudioDialogChrome.CreateGoldButton("完成");
        doneBtn.Click += (_, _) => dlg?.Hide();

        var root = new StackPanel
        {
            Width = 390,
            Spacing = 10,
            Children =
            {
                StudioDialogChrome.CreateHeader(pal, "\uE946", "照片信息", item.FileName, trailing: doneBtn),
                StudioDialogChrome.CreateFormSection(pal, null, metaPanel),
                StudioDialogChrome.CreateFormSection(pal, "关键词", chipsScroll, kwRow),
                new TextBlock
                {
                    Text = item.FilePath,
                    FontSize = 10.5,
                    Foreground = pal.SecondaryText,
                    IsTextSelectionEnabled = true,
                    TextWrapping = TextWrapping.Wrap
                },
                StudioDialogChrome.CreateFooterBar(pal, revealBtn)
            }
        };

        RefreshKeywords();
        dlg = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 390, root);
        await StudioDialogChrome.TryShowDialogAsync(dlg);
    }
}
