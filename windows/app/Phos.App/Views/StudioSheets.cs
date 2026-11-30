using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Phos.App.Controls;
using Phos.App.Services;
using Phos.Core;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Windows.Storage.Pickers;
using Windows.UI;
using WinRT.Interop;

namespace Phos.App.Views;

public sealed record OutputSheetResult(
    ExportSettings Settings,
    string OutputDirectory,
    bool OnlyPicked,
    bool OnlySelected,
    bool Cutout,
    bool Upscale2x);

public enum SettingsDialogAction
{
    None,
    OpenModelHub,
    CheckUpdates
}

public sealed record SettingsDialogOutcome(
    bool Saved,
    SettingsDialogAction Action,
    bool ResetRequested);

public sealed record MergeSheetResult(
    string[] Paths,
    int ModeIndex,
    int AlignmentIndex,
    int PanoramaProjectionIndex = 0,
    bool PanoramaAutoCrop = true);

public static class StudioSheets
{
    public static string ResolveDefaultExportDirectory(WorkspaceStateModel workspace)
    {
        if (!string.IsNullOrWhiteSpace(workspace.Preferences.ExportDirectory) &&
            Directory.Exists(workspace.Preferences.ExportDirectory))
            return workspace.Preferences.ExportDirectory;
        return DefaultExportDirectory();
    }

    private static string DefaultExportDirectory()
    {
        var desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        return !string.IsNullOrEmpty(desktop) ? desktop : Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
    }

    public static async Task<OutputSheetResult?> ShowOutputSheetAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        bool batch,
        WorkspaceStateModel workspace,
        PhotoItem? currentPhoto,
        int selectedCount,
        int pickedCount,
        bool hasForegroundMask,
        ExportSettings initialSettings,
        bool initialUpscale)
    {
        var pal = new DialogPalette(xamlRoot);
        var settings = PhosJson.DeepClone(initialSettings);
        string directory = ResolveDefaultExportDirectory(workspace);
        bool onlyPicked = false;
        bool onlySelected = batch && selectedCount > 1;
        bool cutout = !batch && initialSettings.ForegroundCutout && hasForegroundMask;
        bool upscale = initialUpscale;
        OutputSheetResult? result = null;

        int TargetCount()
        {
            IEnumerable<PhotoItem> targets = workspace.Items;
            if (onlySelected && selectedCount > 0)
                targets = targets.Where(i => workspace.SelectedPhotoIds.Contains(i.Id));
            else if (onlyPicked)
                targets = targets.Where(i => i.Picked);
            return targets.Count();
        }

        string? Validate(string edgeText)
        {
            if (!int.TryParse(edgeText.Trim(), out int n) || n < 0 || n > 100000)
                return "长边请输入 0 至 100000 的整数，0 表示原尺寸";
            if (!double.IsFinite(settings.Quality) || settings.Quality < 0.3 || settings.Quality > 1.0)
                return "质量应在 0.3 至 1 之间";
            if (settings.Depth != 8 && settings.Depth != 16)
                return "TIFF 位深应为 8 或 16 位";
            if (cutout && settings.Format is not (ExportFormat.Png or ExportFormat.Tiff))
                return "透明背景请使用 PNG 或 TIFF";
            if (settings.ExportHDR && settings.Format != ExportFormat.Jpeg)
                return "HDR Gain Map 导出需要使用 JPEG 格式";
            if (settings.WatermarkEnabled)
            {
                if (settings.WatermarkScale is < 0.01 or > 0.30 ||
                    settings.WatermarkOpacity is < 0.05 or > 1.0 ||
                    settings.WatermarkRotation is < -45 or > 45 ||
                    settings.WatermarkMargin is < 0 or > 0.12)
                    return "请检查水印大小、不透明度、旋转和边距";
                if (settings.WatermarkKind == "text")
                {
                    if (string.IsNullOrWhiteSpace(settings.WatermarkText))
                        return "请输入水印文字";
                }
                else if (settings.WatermarkKind == "image")
                {
                    if (string.IsNullOrWhiteSpace(settings.WatermarkImagePath) || !File.Exists(settings.WatermarkImagePath))
                        return "请选择可读取的水印图片";
                }
                else return "请选择水印类型";
            }
            return null;
        }

        ContentDialog? dialog = null;

        // Directory row
        var dirLabel = new TextBlock
        {
            Text = directory,
            FontSize = 11,
            Foreground = pal.SecondaryText,
            TextTrimming = TextTrimming.CharacterEllipsis,
            MaxLines = 2,
            VerticalAlignment = VerticalAlignment.Center
        };
        ToolTipService.SetToolTip(dirLabel, directory);
        var dirBtn = StudioDialogChrome.CreateSubtleButton(pal, "更改…", compact: true);
        dirBtn.Click += async (_, _) =>
        {
            var picker = new FolderPicker();
            picker.FileTypeFilter.Add("*");
            InitializeWithWindow.Initialize(picker, hwnd);
            var picked = await picker.PickSingleFolderAsync();
            if (picked != null)
            {
                directory = picked.Path;
                dirLabel.Text = directory;
                ToolTipService.SetToolTip(dirLabel, directory);
            }
        };
        var dirGrid = new Grid { ColumnSpacing = 8 };
        dirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        dirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        dirGrid.Children.Add(new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE8B7", FontSize = 12.5, Foreground = pal.SecondaryText });
        Grid.SetColumn(dirLabel, 1);
        dirGrid.Children.Add(dirLabel);
        Grid.SetColumn(dirBtn, 2);
        dirGrid.Children.Add(dirBtn);

        // Format segmented picker + precision controls
        ExportFormat[] formats = [ExportFormat.Jpeg, ExportFormat.Png, ExportFormat.Tiff, ExportFormat.Heic];
        int fmtIdx = Math.Max(0, Array.IndexOf(formats, settings.Format));
        Action<int> setFmtSegment = _ => { };

        var bitDepthPanel = new StackPanel { Spacing = 4 };
        var bitDepthSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["8 位", "16 位"], settings.Depth == 16 ? 1 : 0,
            idx => settings.Depth = idx == 1 ? 16 : 8, out _);
        bitDepthPanel.Children.Add(new TextBlock { Text = LocalizationService.Tr("位深"), FontSize = 11, Foreground = pal.SecondaryText });
        bitDepthPanel.Children.Add(bitDepthSeg);

        var csSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["sRGB", "Display P3", "Adobe RGB"],
            settings.ColorSpace switch { ExportColorSpace.SRGB => 0, ExportColorSpace.AdobeRGB => 2, _ => 1 },
            idx => settings.ColorSpace = idx switch { 0 => ExportColorSpace.SRGB, 2 => ExportColorSpace.AdobeRGB, _ => ExportColorSpace.DisplayP3 },
            out _);
        var csRow = new Grid { ColumnSpacing = 10 };
        csRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        csRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        csRow.Children.Add(new TextBlock { Text = LocalizationService.Tr("色彩空间"), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(csSeg, 1);
        csRow.Children.Add(csSeg);

        // Optional Custom ICC / ICM Profile embedding (v4.8.0+)
        var iccPathText = new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(settings.CustomICCProfilePath)
                ? LocalizationService.Tr("使用上方内置色彩空间")
                : Path.GetFileName(settings.CustomICCProfilePath),
            FontSize = 11,
            Foreground = pal.SecondaryText,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };
        var iccPickBtn = StudioDialogChrome.CreateSubtleButton(pal, "选择 ICC…", compact: true);
        var iccClearBtn = StudioDialogChrome.CreateSubtleButton(pal, "清除", compact: true);
        iccClearBtn.Visibility = string.IsNullOrWhiteSpace(settings.CustomICCProfilePath) ? Visibility.Collapsed : Visibility.Visible;
        iccPickBtn.Click += async (_, _) =>
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".icc");
            picker.FileTypeFilter.Add(".icm");
            InitializeWithWindow.Initialize(picker, hwnd);
            var f = await picker.PickSingleFileAsync();
            if (f != null)
            {
                settings.CustomICCProfilePath = f.Path;
                iccPathText.Text = Path.GetFileName(f.Path);
                iccClearBtn.Visibility = Visibility.Visible;
            }
        };
        iccClearBtn.Click += (_, _) =>
        {
            settings.CustomICCProfilePath = "";
            iccPathText.Text = LocalizationService.Tr("使用上方内置色彩空间");
            iccClearBtn.Visibility = Visibility.Collapsed;
        };
        var iccRow = new Grid { ColumnSpacing = 6 };
        iccRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        iccRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        iccRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        iccRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        iccRow.Children.Add(new TextBlock { Text = LocalizationService.Tr("自定义 ICC"), FontSize = 11, Foreground = pal.SecondaryText, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(iccPathText, 1);
        iccRow.Children.Add(iccPathText);
        Grid.SetColumn(iccPickBtn, 2);
        iccRow.Children.Add(iccPickBtn);
        Grid.SetColumn(iccClearBtn, 3);
        iccRow.Children.Add(iccClearBtn);

        // Edge + Quality + Options
        var edgeBox = new TextBox
        {
            Text = settings.MaxEdge.ToString(),
            Width = 92,
            TextAlignment = TextAlignment.Right,
            FontSize = 12
        };
        var edgeRow = new Grid { ColumnSpacing = 8 };
        edgeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        edgeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        edgeRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        edgeRow.Children.Add(new TextBlock { Text = LocalizationService.Tr("长边"), FontSize = 12, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(edgeBox, 1);
        edgeRow.Children.Add(edgeBox);
        var pxLbl = new TextBlock { Text = "px", FontSize = 11.5, Foreground = pal.SecondaryText, VerticalAlignment = VerticalAlignment.Center };
        Grid.SetColumn(pxLbl, 2);
        edgeRow.Children.Add(pxLbl);

        var qualitySlider = new SliderRow("exportQuality", "质量", 0.30, 1.00, 0.95, "", 2, 0.01);
        qualitySlider.SetValue(settings.Quality);
        var qualityControl = new ContentControl
        {
            Content = qualitySlider,
            IsTabStop = false,
            HorizontalContentAlignment = HorizontalAlignment.Stretch
        };
        qualitySlider.ValueLiveChanged += v => settings.Quality = v;
        qualitySlider.ValueCommitted += v => settings.Quality = v;

        var sharpenChk = new CheckBox { Content = LocalizationService.Tr("输出锐化"), IsChecked = settings.SharpenForOutput, FontSize = 12 };
        var upscaleChk = new CheckBox { Content = LocalizationService.Tr("导出 2x 超分辨率增强"), IsChecked = upscale, FontSize = 12 };
        var onlySelectedChk = new CheckBox
        {
            Content = $"{LocalizationService.Tr("只导出已选照片")} ({selectedCount})",
            IsChecked = onlySelected,
            FontSize = 12,
            Visibility = batch && selectedCount > 1 ? Visibility.Visible : Visibility.Collapsed
        };
        var onlyPickedChk = new CheckBox
        {
            Content = string.Format(LocalizationService.Tr("只导出已标记照片（{0} 张）"), pickedCount),
            IsChecked = onlyPicked,
            FontSize = 12,
            Visibility = batch ? Visibility.Visible : Visibility.Collapsed
        };
        var cutoutChk = new CheckBox
        {
            Content = LocalizationService.Tr("透明背景抠图"),
            IsChecked = cutout,
            IsEnabled = hasForegroundMask,
            FontSize = 12,
            Visibility = batch ? Visibility.Collapsed : Visibility.Visible
        };

        // Metadata & HDR
        var preserveMetaChk = new CheckBox { Content = LocalizationService.Tr("保留 EXIF / IPTC / 相机元数据"), IsChecked = settings.PreserveMetadata, FontSize = 12 };
        var stripGpsChk = new CheckBox { Content = LocalizationService.Tr("移除 GPS 位置隐私信息"), IsChecked = settings.StripGPS, IsEnabled = settings.PreserveMetadata, FontSize = 12 };
        var copyrightBox = new TextBox
        {
            PlaceholderText = LocalizationService.Tr("例：© 2026 Photographer"),
            Text = settings.CopyrightText,
            FontSize = 11.5
        };
        var cpRow = new Grid { ColumnSpacing = 8 };
        cpRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        cpRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        cpRow.Children.Add(new TextBlock { Text = LocalizationService.Tr("版权署名"), FontSize = 11.5, VerticalAlignment = VerticalAlignment.Center });
        Grid.SetColumn(copyrightBox, 1);
        cpRow.Children.Add(copyrightBox);

        var hdrChk = new CheckBox
        {
            Content = LocalizationService.Tr("导出 HDR / 广色域（Gain Map / 10-bit PQ）"),
            IsChecked = settings.ExportHDR,
            FontSize = 12
        };
        ToolTipService.SetToolTip(hdrChk, "Ultra HDR JPEG (Gain Map)");

        // Watermark controls (matching WatermarkControls in Inspector.swift)
        var wmEnabledChk = new CheckBox { Content = LocalizationService.Tr("添加水印"), IsChecked = settings.WatermarkEnabled, FontSize = 12 };
        var wmInner = new StackPanel { Spacing = 8, Visibility = settings.WatermarkEnabled ? Visibility.Visible : Visibility.Collapsed };
        var wmTextBox = new TextBox { PlaceholderText = LocalizationService.Tr("水印文字"), Text = settings.WatermarkText, FontSize = 11.5 };
        var wmDarkChk = new CheckBox { Content = LocalizationService.Tr("黑字（浅色画面用）"), IsChecked = settings.WatermarkDarkText, FontSize = 11.5 };
        var wmTextPanel = new StackPanel { Spacing = 6, Children = { wmTextBox, wmDarkChk } };

        var wmPickImgBtn = StudioDialogChrome.CreateSubtleButton(pal, "选择图片…", compact: true);
        var wmImgName = new TextBlock
        {
            Text = string.IsNullOrWhiteSpace(settings.WatermarkImagePath)
                ? LocalizationService.Tr("未选择（PNG 带透明最佳）")
                : Path.GetFileName(settings.WatermarkImagePath),
            FontSize = 10.5,
            Foreground = pal.SecondaryText,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };
        var wmImageRow = new Grid { ColumnSpacing = 8 };
        wmImageRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        wmImageRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        wmImageRow.Children.Add(wmPickImgBtn);
        Grid.SetColumn(wmImgName, 1);
        wmImageRow.Children.Add(wmImgName);

        var wmScaleTitle = new TextBlock
        {
            Text = LocalizationService.Tr(settings.WatermarkKind == "image" ? "宽度（占长边）" : "字号（占长边）"),
            FontSize = 10.5,
            Foreground = pal.SecondaryText
        };
        var wmScaleSlider = new Slider { Minimum = 0.01, Maximum = 0.30, StepFrequency = 0.005, Value = Math.Clamp(settings.WatermarkScale, 0.01, 0.30) };
        var wmOpacityLabel = new TextBlock { Text = $"{LocalizationService.Tr("不透明度")} {(int)Math.Round(settings.WatermarkOpacity * 100)}%", FontSize = 10.5, Foreground = pal.SecondaryText };
        var wmOpacitySlider = new Slider { Minimum = 0.05, Maximum = 1.0, StepFrequency = 0.01, Value = Math.Clamp(settings.WatermarkOpacity, 0.05, 1.0) };
        var wmRotLabel = new TextBlock { Text = $"{LocalizationService.Tr("旋转")} {(int)Math.Round(settings.WatermarkRotation)}°", FontSize = 10.5, Foreground = pal.SecondaryText };
        var wmRotSlider = new Slider { Minimum = -45, Maximum = 45, StepFrequency = 1, Value = Math.Clamp(settings.WatermarkRotation, -45, 45) };
        var wmMarginSlider = new SliderRow("wmMargin", "边距", 0.0, 0.12, 0.03, "", 2, 0.01);
        wmMarginSlider.SetValue(Math.Clamp(settings.WatermarkMargin, 0.0, 0.12));

        Action? refreshWatermark = null;
        var wmKindSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["文字", "图片"], settings.WatermarkKind == "image" ? 1 : 0,
            idx =>
            {
                settings.WatermarkKind = idx == 1 ? "image" : "text";
                if (idx == 1 && settings.WatermarkScale < 0.08) settings.WatermarkScale = 0.15;
                if (idx == 0 && settings.WatermarkScale > 0.12) settings.WatermarkScale = 0.05;
                wmScaleSlider.Value = settings.WatermarkScale;
                wmScaleTitle.Text = LocalizationService.Tr(idx == 1 ? "宽度（占长边）" : "字号（占长边）");
                wmTextPanel.Visibility = idx == 0 ? Visibility.Visible : Visibility.Collapsed;
                wmImageRow.Visibility = idx == 1 ? Visibility.Visible : Visibility.Collapsed;
                refreshWatermark?.Invoke();
            }, out _);
        wmTextPanel.Visibility = settings.WatermarkKind == "image" ? Visibility.Collapsed : Visibility.Visible;
        wmImageRow.Visibility = settings.WatermarkKind == "image" ? Visibility.Visible : Visibility.Collapsed;

        var posCol = new StackPanel
        {
            Spacing = 4,
            Children =
            {
                new TextBlock { Text = LocalizationService.Tr("位置"), FontSize = 10.5, Foreground = pal.SecondaryText },
                StudioDialogChrome.CreateWatermarkPositionGrid(pal, settings.WatermarkPosition, pos => settings.WatermarkPosition = pos)
            }
        };
        var slidersCol = new StackPanel
        {
            Spacing = 2,
            Children = { wmScaleTitle, wmScaleSlider, wmOpacityLabel, wmOpacitySlider, wmRotLabel, wmRotSlider }
        };
        var wmPosAndSliders = new Grid { ColumnSpacing = 12 };
        wmPosAndSliders.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        wmPosAndSliders.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        wmPosAndSliders.Children.Add(posCol);
        Grid.SetColumn(slidersCol, 1);
        wmPosAndSliders.Children.Add(slidersCol);

        wmInner.Children.Add(wmKindSeg);
        wmInner.Children.Add(wmTextPanel);
        wmInner.Children.Add(wmImageRow);
        wmInner.Children.Add(wmPosAndSliders);
        wmInner.Children.Add(wmMarginSlider);
        wmInner.Children.Add(new TextBlock
        {
            Text = LocalizationService.Tr("水印只叠在导出文件上，不进预览、不进副档"),
            FontSize = 10,
            Foreground = pal.SecondaryText
        });

        var validationBar = new TextBlock
        {
            FontSize = 11.5,
            Foreground = pal.ErrorBrush,
            TextWrapping = TextWrapping.Wrap,
            Visibility = Visibility.Collapsed
        };

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        var submitBtn = StudioDialogChrome.CreateGoldButton(batch ? string.Format(LocalizationService.Tr("导出 {0} 张"), TargetCount()) : LocalizationService.Tr("导出…"), translate: false);

        void SyncState()
        {
            bitDepthPanel.Visibility = settings.Format is ExportFormat.Tiff or ExportFormat.Png ? Visibility.Visible : Visibility.Collapsed;
            qualityControl.IsEnabled = settings.Format is ExportFormat.Jpeg or ExportFormat.Heic;
            qualityControl.Opacity = qualityControl.IsEnabled ? 1 : 0.45;
            stripGpsChk.IsEnabled = preserveMetaChk.IsChecked == true;
            wmInner.Visibility = wmEnabledChk.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;

            settings.PreserveMetadata = preserveMetaChk.IsChecked == true;
            settings.StripGPS = stripGpsChk.IsChecked == true;
            settings.SharpenForOutput = sharpenChk.IsChecked == true;
            settings.ExportHDR = hdrChk.IsChecked == true;
            settings.CopyrightText = copyrightBox.Text;
            settings.WatermarkEnabled = wmEnabledChk.IsChecked == true;
            settings.WatermarkText = wmTextBox.Text;
            settings.WatermarkDarkText = wmDarkChk.IsChecked == true;
            upscale = upscaleChk.IsChecked == true;
            onlySelected = onlySelectedChk.IsChecked == true;
            onlyPicked = onlyPickedChk.IsChecked == true;
            cutout = cutoutChk.IsChecked == true;

            if (batch)
                submitBtn.Content = string.Format(LocalizationService.Tr("导出 {0} 张"), TargetCount());

            var err = Validate(edgeBox.Text);
            if (!string.IsNullOrEmpty(err))
            {
                validationBar.Text = LocalizationService.Tr(err);
                validationBar.Visibility = Visibility.Visible;
            }
            else
            {
                validationBar.Visibility = Visibility.Collapsed;
            }
            submitBtn.IsEnabled = string.IsNullOrEmpty(err) && (batch ? TargetCount() > 0 : currentPhoto != null);
        }

        refreshWatermark = SyncState;
        var fmtSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["JPEG", "PNG", "TIFF", "HEIC"], fmtIdx,
            idx =>
            {
                settings.Format = formats[idx];
                if (settings.Format != ExportFormat.Jpeg && hdrChk.IsChecked == true)
                    hdrChk.IsChecked = false;
                if (settings.Format is not (ExportFormat.Png or ExportFormat.Tiff) && cutoutChk.IsChecked == true)
                    cutoutChk.IsChecked = false;
                SyncState();
            }, out setFmtSegment);

        wmPickImgBtn.Click += async (_, _) =>
        {
            var imgPicker = new FileOpenPicker();
            imgPicker.FileTypeFilter.Add(".png");
            imgPicker.FileTypeFilter.Add(".jpg");
            imgPicker.FileTypeFilter.Add(".tif");
            imgPicker.FileTypeFilter.Add(".webp");
            InitializeWithWindow.Initialize(imgPicker, hwnd);
            var f = await imgPicker.PickSingleFileAsync();
            if (f != null)
            {
                settings.WatermarkImagePath = f.Path;
                wmImgName.Text = Path.GetFileName(f.Path);
                SyncState();
            }
        };
        wmScaleSlider.ValueChanged += (_, e) => settings.WatermarkScale = e.NewValue;
        wmOpacitySlider.ValueChanged += (_, e) =>
        {
            settings.WatermarkOpacity = e.NewValue;
            wmOpacityLabel.Text = $"{LocalizationService.Tr("不透明度")} {(int)Math.Round(e.NewValue * 100)}%";
        };
        wmRotSlider.ValueChanged += (_, e) =>
        {
            settings.WatermarkRotation = e.NewValue;
            wmRotLabel.Text = $"{LocalizationService.Tr("旋转")} {(int)Math.Round(e.NewValue)}°";
        };
        wmMarginSlider.ValueLiveChanged += v => settings.WatermarkMargin = v;
        wmMarginSlider.ValueCommitted += v => settings.WatermarkMargin = v;

        cutoutChk.Checked += (_, _) =>
        {
            hdrChk.IsChecked = false;
            if (settings.Format is not (ExportFormat.Png or ExportFormat.Tiff))
            {
                settings.Format = ExportFormat.Png;
                setFmtSegment(1);
            }
            SyncState();
        };
        cutoutChk.Unchecked += (_, _) => SyncState();
        hdrChk.Checked += (_, _) =>
        {
            cutoutChk.IsChecked = false;
            if (settings.Format != ExportFormat.Jpeg)
            {
                settings.Format = ExportFormat.Jpeg;
                setFmtSegment(0);
            }
            SyncState();
        };
        hdrChk.Unchecked += (_, _) => SyncState();
        onlySelectedChk.Checked += (_, _) => { onlyPickedChk.IsChecked = false; SyncState(); };
        onlySelectedChk.Unchecked += (_, _) => SyncState();
        onlyPickedChk.Checked += (_, _) => { onlySelectedChk.IsChecked = false; SyncState(); };
        onlyPickedChk.Unchecked += (_, _) => SyncState();
        preserveMetaChk.Checked += (_, _) => SyncState();
        preserveMetaChk.Unchecked += (_, _) => SyncState();
        stripGpsChk.Checked += (_, _) => SyncState();
        stripGpsChk.Unchecked += (_, _) => SyncState();
        sharpenChk.Checked += (_, _) => SyncState();
        sharpenChk.Unchecked += (_, _) => SyncState();
        upscaleChk.Checked += (_, _) => SyncState();
        upscaleChk.Unchecked += (_, _) => SyncState();
        wmEnabledChk.Checked += (_, _) => SyncState();
        wmEnabledChk.Unchecked += (_, _) => SyncState();
        wmDarkChk.Checked += (_, _) => SyncState();
        wmDarkChk.Unchecked += (_, _) => SyncState();
        edgeBox.TextChanged += (_, _) => SyncState();
        wmTextBox.TextChanged += (_, _) => SyncState();
        copyrightBox.TextChanged += (_, _) => SyncState();

        var formStack = new StackPanel { Spacing = 10, Padding = new Thickness(0, 0, 6, 0) };
        formStack.Children.Add(StudioDialogChrome.CreateFormSection(pal, "文件与格式", dirGrid, fmtSeg, bitDepthPanel, csRow, iccRow));
        formStack.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "尺寸与质量",
            edgeRow,
            new TextBlock { Text = LocalizationService.Tr("0 保留原尺寸"), FontSize = 10.5, Foreground = pal.SecondaryText },
            qualityControl, sharpenChk, upscaleChk, onlySelectedChk, onlyPickedChk, cutoutChk));
        formStack.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "元数据与 HDR",
            preserveMetaChk, stripGpsChk, cpRow, hdrChk));
        formStack.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "水印",
            wmEnabledChk, wmInner));

        var scroll = new ScrollViewer { MaxHeight = 460, Content = formStack };

        cancelBtn.Click += (_, _) => dialog?.Hide();
        submitBtn.Click += (_, _) =>
        {
            if (int.TryParse(edgeBox.Text.Trim(), out int maxEdge))
                settings.MaxEdge = maxEdge;
            settings.ForegroundCutout = cutout;
            result = new OutputSheetResult(settings, directory, onlyPicked, onlySelected, cutout, upscale);
            dialog?.Hide();
        };

        var root = new StackPanel { Width = 456, Spacing = 12 };
        root.Children.Add(StudioDialogChrome.CreateHeader(
            pal,
            batch ? "\uE896" : "\uEDE1",
            batch ? "批量导出" : "导出当前照片",
            batch ? LocalizationService.Tr("使用各张照片已保存的调整") : (currentPhoto?.FileName ?? LocalizationService.Tr("未选择照片"))));
        root.Children.Add(scroll);
        root.Children.Add(validationBar);
        root.Children.Add(StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, submitBtn));

        SyncState();
        dialog = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 456, root);
        await StudioDialogChrome.TryShowDialogAsync(dialog);
        return result;
    }

    public static async Task<SettingsDialogOutcome> ShowSettingsSheetAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        WorkspaceStateModel workspace,
        string gpuStatus,
        Action<string> applyLiveAppearance,
        Action applySavedPreferences)
    {
        var pal = new DialogPalette(xamlRoot);
        var prefs = workspace.Preferences;
        string origAppearance = prefs.Appearance;

        string appearance = prefs.Appearance;
        string language = prefs.Language;
        string wsMode = prefs.WorkspaceMode;
        double bw = prefs.BrowserWidth;
        double iw = prefs.InspectorWidth;
        bool browserVis = prefs.BrowserVisible;
        bool inspectorVis = prefs.InspectorVisible;
        bool edrEnabled = prefs.EdrEnabled;
        bool fullRes = workspace.FullResPreview;
        bool autoXmp = prefs.AutoSyncXmp;
        string exportDir = ResolveDefaultExportDirectory(workspace);

        SettingsDialogOutcome outcome = new(false, SettingsDialogAction.None, false);
        ContentDialog? dialog = null;

        Action<int> setAppSeg = _ => { };
        var appSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["跟随系统", "浅色", "深色"],
            appearance switch { "light" => 1, "dark" => 2, _ => 0 },
            idx =>
            {
                appearance = idx switch { 1 => "light", 2 => "dark", _ => "system" };
                applyLiveAppearance(appearance);
            }, out setAppSeg);

        Action<int> setLangSeg = _ => { };
        var langSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["跟随系统", "简体中文", "English"],
            language switch { "zh-Hans" => 1, "en" => 2, _ => 0 },
            idx => language = idx switch { 1 => "zh-Hans", 2 => "en", _ => "system" }, out setLangSeg);

        Action<int> setModeSeg = _ => { };
        var modeSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["A · 沉浸编辑", "B · 连续选片"],
            string.Equals(wsMode, "filmstrip", StringComparison.OrdinalIgnoreCase) ? 1 : 0,
            idx => wsMode = idx == 1 ? "filmstrip" : "immersive", out setModeSeg);

        double[] bwChoices = [196, 212, 240, 260];
        int bwIdx = Math.Max(0, Array.FindIndex(bwChoices, x => Math.Abs(x - bw) < 1));
        Action<int> setBwSeg = _ => { };
        var bwSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["196", "212", "240", "260"], bwIdx,
            idx => bw = bwChoices[idx], out setBwSeg, compact: true);

        // Keep previously saved widths (e.g. the earlier Windows default of 280) selectable.
        double[] iwChoices = new double[] { 248, 264, 304 }.Append(Math.Clamp(iw, 248, 304)).Distinct().Order().ToArray();
        int iwIdx = Array.IndexOf(iwChoices, Math.Clamp(iw, 248, 304));
        Action<int> setIwSeg = _ => { };
        var iwSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, iwChoices.Select(x => x.ToString("0")).ToArray(), iwIdx,
            idx => iw = iwChoices[idx], out setIwSeg, compact: true);

        var browserChk = new CheckBox { Content = LocalizationService.Tr("显示照片浏览器"), IsChecked = browserVis, FontSize = 11.5 };
        var inspectorChk = new CheckBox { Content = LocalizationService.Tr("显示调整面板"), IsChecked = inspectorVis, FontSize = 11.5 };
        var edrChk = new CheckBox { Content = LocalizationService.Tr("启用 HDR 预览"), IsChecked = edrEnabled, FontSize = 11.5 };
        var fullResChk = new CheckBox { Content = LocalizationService.Tr("全像素预览"), IsChecked = fullRes, FontSize = 11.5 };
        var xmpChk = new CheckBox { Content = LocalizationService.Tr("自动写入 XMP 旁档"), IsChecked = autoXmp, FontSize = 11.5 };

        var togglesGrid = new Grid { ColumnSpacing = 12, RowSpacing = 4 };
        togglesGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        togglesGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        togglesGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        togglesGrid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        togglesGrid.Children.Add(browserChk);
        Grid.SetColumn(inspectorChk, 1);
        togglesGrid.Children.Add(inspectorChk);
        Grid.SetRow(edrChk, 1);
        togglesGrid.Children.Add(edrChk);
        Grid.SetRow(fullResChk, 1);
        Grid.SetColumn(fullResChk, 1);
        togglesGrid.Children.Add(fullResChk);

        // Export dir row (matching ExportDirRow)
        var exportDirLabel = new TextBlock
        {
            Text = exportDir,
            FontSize = 11,
            Foreground = pal.SecondaryText,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };
        var pickExportDirBtn = StudioDialogChrome.CreateSubtleButton(pal, "更改…", compact: true);
        pickExportDirBtn.Click += async (_, _) =>
        {
            var picker = new FolderPicker();
            picker.FileTypeFilter.Add("*");
            InitializeWithWindow.Initialize(picker, hwnd);
            var folder = await picker.PickSingleFolderAsync();
            if (folder != null)
            {
                exportDir = folder.Path;
                exportDirLabel.Text = exportDir;
            }
        };
        var revealExportBtn = StudioDialogChrome.CreateSubtleButton(pal, "打开", "\uE8B7", compact: true);
        revealExportBtn.Click += (_, _) =>
        {
            if (Directory.Exists(exportDir))
                Process.Start(new ProcessStartInfo("explorer.exe", $"\"{exportDir}\"") { UseShellExecute = true });
        };
        var exportDirGrid = new Grid { ColumnSpacing = 6 };
        exportDirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        exportDirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        exportDirGrid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        exportDirGrid.Children.Add(exportDirLabel);
        Grid.SetColumn(pickExportDirBtn, 1);
        exportDirGrid.Children.Add(pickExportDirBtn);
        Grid.SetColumn(revealExportBtn, 2);
        exportDirGrid.Children.Add(revealExportBtn);

        var modelHubBtn = StudioDialogChrome.CreateSubtleButton(pal, "端侧 AI 模型中心…", "\uE7F4", compact: true);
        modelHubBtn.Click += (_, _) =>
        {
            SaveToModel();
            outcome = new SettingsDialogOutcome(true, SettingsDialogAction.OpenModelHub, false);
            dialog?.Hide();
        };

        var checkUpdateBtn = StudioDialogChrome.CreateSubtleButton(pal, "检查更新…", "\uE896", compact: true);
        checkUpdateBtn.Click += (_, _) =>
        {
            SaveToModel();
            outcome = new SettingsDialogOutcome(true, SettingsDialogAction.CheckUpdates, false);
            dialog?.Hide();
        };

        var openDataDirBtn = StudioDialogChrome.CreateSubtleButton(pal, "打开配置目录", "\uE8B7", compact: true);
        openDataDirBtn.Click += (_, _) =>
        {
            Directory.CreateDirectory(AppPaths.DataDirectory);
            Process.Start(new ProcessStartInfo(AppPaths.DataDirectory) { UseShellExecute = true });
        };

        void SaveToModel()
        {
            prefs.Appearance = appearance;
            prefs.Language = language;
            prefs.WorkspaceMode = wsMode;
            prefs.BrowserWidth = bw;
            prefs.InspectorWidth = iw;
            prefs.BrowserVisible = browserChk.IsChecked == true;
            prefs.InspectorVisible = inspectorChk.IsChecked == true;
            prefs.EdrEnabled = workspace.EdrEnabled = edrChk.IsChecked == true;
            workspace.FullResPreview = fullResChk.IsChecked == true;
            prefs.AutoSyncXmp = xmpChk.IsChecked == true;
            prefs.ExportDirectory = exportDir;
            prefs.Save();
            applySavedPreferences();
        }

        var resetDefaultsBtn = StudioDialogChrome.CreateSubtleButton(pal, "恢复默认", compact: true);
        resetDefaultsBtn.Click += (_, _) =>
        {
            appearance = "system"; setAppSeg(0); applyLiveAppearance(appearance);
            language = "system"; setLangSeg(0);
            wsMode = "immersive"; setModeSeg(0);
            bw = 212; setBwSeg(1);
            iw = 264; setIwSeg(Array.IndexOf(iwChoices, iw));
            browserChk.IsChecked = true;
            inspectorChk.IsChecked = true;
            edrChk.IsChecked = true;
            fullResChk.IsChecked = false;
            xmpChk.IsChecked = false;
            exportDir = DefaultExportDirectory();
            exportDirLabel.Text = exportDir;
        };

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dialog?.Hide();

        var saveBtn = StudioDialogChrome.CreateGoldButton("保存");
        saveBtn.Click += (_, _) =>
        {
            SaveToModel();
            outcome = new SettingsDialogOutcome(true, SettingsDialogAction.None, false);
            dialog?.Hide();
        };

        Grid LabeledRow(string label, FrameworkElement control)
        {
            var g = new Grid { ColumnSpacing = 10 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(108) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.Children.Add(new TextBlock
            {
                Text = LocalizationService.Tr(label),
                FontSize = 11.5,
                Foreground = pal.SecondaryText,
                VerticalAlignment = VerticalAlignment.Center
            });
            Grid.SetColumn(control, 1);
            g.Children.Add(control);
            return g;
        }

        var sections = new StackPanel { Spacing = 10, Padding = new Thickness(0, 0, 6, 0) };
        sections.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "外观与语言",
            LabeledRow("外观", appSeg),
            LabeledRow("界面语言", langSeg)));
        sections.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "工作区布局",
            LabeledRow("工作区模式", modeSeg),
            LabeledRow("照片列表", bwSeg),
            LabeledRow("调整面板", iwSeg),
            togglesGrid));
        sections.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "导出与旁档",
            new TextBlock { Text = LocalizationService.Tr("默认导出目录"), FontSize = 11, Foreground = pal.SecondaryText },
            exportDirGrid,
            xmpChk,
            modelHubBtn));
        sections.Children.Add(StudioDialogChrome.CreateFormSection(
            pal, "关于 Phos",
            new TextBlock { Text = $"{PhosAppInfo.AppName} {PhosAppInfo.Version} (Windows x64)", FontSize = 12, FontWeight = FontWeights.Medium },
            new TextBlock { Text = gpuStatus, Visibility = string.IsNullOrWhiteSpace(gpuStatus) ? Visibility.Collapsed : Visibility.Visible, FontSize = 11, Foreground = pal.SecondaryText, TextWrapping = TextWrapping.Wrap },
            new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8, Children = { checkUpdateBtn, openDataDirBtn } }));

        var root = new StackPanel { Width = 476, Spacing = 12 };
        root.Children.Add(StudioDialogChrome.CreateHeader(
            pal, "\uE713", "偏好设置",
            $"{PhosAppInfo.AppName} {PhosAppInfo.Version} · {LocalizationService.Tr("外观与操作")}",
            goldBadge: true));
        root.Children.Add(new ScrollViewer { MaxHeight = 470, Content = sections });
        root.Children.Add(StudioDialogChrome.CreateFooterBar(pal, resetDefaultsBtn, cancelBtn, saveBtn));

        dialog = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 476, root);
        await StudioDialogChrome.TryShowDialogAsync(dialog);
        if (!outcome.Saved)
            applyLiveAppearance(origAppearance);
        return outcome;
    }

    public static async Task<MergeSheetResult?> ShowMergeSheetAsync(
        XamlRoot xamlRoot,
        IntPtr hwnd,
        WorkspaceStateModel workspace,
        Func<PhotoItem, WriteableBitmap?> getThumbnail)
    {
        var pal = new DialogPalette(xamlRoot);
        int modeIndex = 1; // 0 = Average, 1 = Exposure Fusion, 2 = Denoise, 3 = Panorama
        bool alignEnabled = true;
        int alignMethod = 1; // 0 = None, 1 = Translation, 2 = Perspective
        int panoProjection = 0; // 0 = Cylindrical, 1 = Planar, 2 = Spherical
        bool panoAutoCrop = true;

        var nonVirtual = workspace.Items.Where(i => !i.IsVirtualCopy).ToList();
        var checkedIds = new HashSet<Guid>(
            nonVirtual.Where(i => i.Picked).Select(i => i.Id));
        var externalPaths = new List<string>();
        MergeSheetResult? result = null;
        ContentDialog? dialog = null;

        string[] modeHints =
        [
            "所有帧等权叠加：适合降噪、流水/星轨，张数越多越干净",
            "按每像素的曝光合适度加权：每张取它曝光最好的部分，适合大光比的包围曝光",
            "对齐后逐像素平均：偏离参考帧 kσ 的像素按参考值取，压手持噪点与移动物体鬼影（自动开启帧对齐）",
            "柱面/球面/平面投影 + 粗到精 NCC 配准 + 曝光均衡 + 4 级拉普拉斯多频段融合，支持乱序与竖向全景"
        ];

        var modeHint = new TextBlock { Text = LocalizationService.Tr(modeHints[modeIndex]), FontSize = 11, Foreground = pal.SecondaryText, TextWrapping = TextWrapping.Wrap };
        var alignChk = new CheckBox
        {
            Content = LocalizationService.Tr("先对齐帧（重叠区 NCC < 0.7 的帧自动剔除）"),
            IsChecked = true,
            FontSize = 11.5
        };
        var alignHint = new TextBlock
        {
            Text = LocalizationService.Tr("平移：只补偿手持位移，快。透视：额外抗旋转/透视错位，帧歪得厉害时用"),
            FontSize = 10,
            Foreground = pal.SecondaryText,
            TextWrapping = TextWrapping.Wrap
        };
        var alignSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["平移（快）", "透视（稳）"], 0,
            idx => alignMethod = idx + 1, out _, compact: true);
        var alignSub = new StackPanel { Spacing = 6, Children = { alignSeg, alignHint } };
        var alignSection = StudioDialogChrome.CreateFormSection(pal, "对齐选项", alignChk, alignSub);

        var panoProjSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["柱面（横向风光）", "平面（建筑直线）", "球面（广角多排）"], 0,
            idx => panoProjection = idx, out _, compact: true);
        var panoCropChk = new CheckBox
        {
            Content = LocalizationService.Tr("自动裁切全景黑边（最大无黑边内接矩形）"),
            IsChecked = true,
            FontSize = 11.5
        };
        panoCropChk.Checked += (_, _) => panoAutoCrop = true;
        panoCropChk.Unchecked += (_, _) => panoAutoCrop = false;
        var panoSection = StudioDialogChrome.CreateFormSection(pal, "全景投影与裁切", panoProjSeg, panoCropChk);
        panoSection.Visibility = Visibility.Collapsed;

        var modeSeg = StudioDialogChrome.CreateSegmentedControl(
            pal, ["平均合成", "曝光融合", "手持降噪", "全景拼接"], modeIndex,
            idx =>
            {
                modeIndex = idx;
                modeHint.Text = LocalizationService.Tr(modeHints[idx]);
                bool isPano = idx == 3;
                alignSection.Visibility = isPano ? Visibility.Collapsed : Visibility.Visible;
                panoSection.Visibility = isPano ? Visibility.Visible : Visibility.Collapsed;
                if (!isPano)
                {
                    alignChk.IsEnabled = idx != 2;
                    alignChk.IsChecked = idx == 2 || alignEnabled;
                    alignSub.Visibility = alignChk.IsChecked == true ? Visibility.Visible : Visibility.Collapsed;
                }
            }, out _);

        alignChk.Checked += (_, _) =>
        {
            if (modeIndex != 2) alignEnabled = true;
            alignSub.Visibility = Visibility.Visible;
        };
        alignChk.Unchecked += (_, _) => { alignEnabled = false; alignSub.Visibility = Visibility.Collapsed; };

        var listHost = new StackPanel { Spacing = 2, Padding = new Thickness(6) };
        var countText = new TextBlock { FontSize = 11.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center };
        var startBtn = StudioDialogChrome.CreateGoldButton("开始合成", "\uE768");

        List<string> BuildPaths()
        {
            var paths = nonVirtual.Where(i => checkedIds.Contains(i.Id)).Select(i => i.FilePath).ToList();
            foreach (var ext in externalPaths)
                if (!paths.Contains(ext, StringComparer.OrdinalIgnoreCase)) paths.Add(ext);
            return paths;
        }

        void RefreshRows()
        {
            listHost.Children.Clear();
            if (nonVirtual.Count == 0 && externalPaths.Count == 0)
            {
                listHost.Children.Add(new TextBlock
                {
                    Text = LocalizationService.Tr("还没有打开文件夹：点下面「添加文件…」直接选，或先打开文件夹"),
                    FontSize = 11,
                    Foreground = pal.SecondaryText,
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(8)
                });
            }

            foreach (var item in nonVirtual)
            {
                bool on = checkedIds.Contains(item.Id);
                listHost.Children.Add(BuildMergeRow(pal, item.FileName, getThumbnail(item), on, removable: false, () =>
                {
                    if (!checkedIds.Add(item.Id)) checkedIds.Remove(item.Id);
                    RefreshRows();
                }));
            }

            for (int i = 0; i < externalPaths.Count; i++)
            {
                int idx = i;
                listHost.Children.Add(BuildMergeRow(pal, Path.GetFileName(externalPaths[i]), null, true, removable: true, () =>
                {
                    externalPaths.RemoveAt(idx);
                    RefreshRows();
                }));
            }

            int total = BuildPaths().Count;
            countText.Text = LocalizationService.Tr("已选") + $" {total}" + (total < 2 ? LocalizationService.Tr("（至少选 2 张）") : "");
            countText.Foreground = total >= 2 ? pal.SuccessBrush : pal.SecondaryText;
            startBtn.IsEnabled = total >= 2;
        }

        var selAllBtn = StudioDialogChrome.CreateSubtleButton(pal, "全选", compact: true);
        selAllBtn.Click += (_, _) => { foreach (var it in nonVirtual) checkedIds.Add(it.Id); RefreshRows(); };
        var selNoneBtn = StudioDialogChrome.CreateSubtleButton(pal, "全不选", compact: true);
        selNoneBtn.Click += (_, _) => { checkedIds.Clear(); RefreshRows(); };
        var selPickedBtn = StudioDialogChrome.CreateSubtleButton(pal, "选已标记", compact: true);
        selPickedBtn.Click += (_, _) => { checkedIds.Clear(); foreach (var it in nonVirtual.Where(x => x.Picked)) checkedIds.Add(it.Id); RefreshRows(); };

        var pickTopRow = new Grid { ColumnSpacing = 6 };
        pickTopRow.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        pickTopRow.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        pickTopRow.Children.Add(new TextBlock { Text = LocalizationService.Tr("点击勾选要合成的照片"), FontSize = 11.5, FontWeight = FontWeights.SemiBold, VerticalAlignment = VerticalAlignment.Center });
        var quickBtns = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 4, Children = { selAllBtn, selNoneBtn, selPickedBtn } };
        Grid.SetColumn(quickBtns, 1);
        pickTopRow.Children.Add(quickBtns);

        var listFrame = new Border
        {
            Height = 200,
            CornerRadius = new CornerRadius(8),
            Background = pal.CardBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.8),
            Child = new ScrollViewer { Content = listHost }
        };

        var addExtBtn = StudioDialogChrome.CreateSubtleButton(pal, "添加文件夹外的文件…", "\uE8E5", compact: true);
        addExtBtn.Click += async (_, _) =>
        {
            var picker = new FileOpenPicker();
            foreach (var ext in WorkspaceStateModel.SupportedExtensions) picker.FileTypeFilter.Add(ext);
            InitializeWithWindow.Initialize(picker, hwnd);
            var files = await picker.PickMultipleFilesAsync();
            if (files == null) return;
            foreach (var f in files)
                if (!externalPaths.Contains(f.Path, StringComparer.OrdinalIgnoreCase))
                    externalPaths.Add(f.Path);
            RefreshRows();
        };

        var extBar = new Grid();
        extBar.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        extBar.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        extBar.Children.Add(addExtBtn);
        countText.HorizontalAlignment = HorizontalAlignment.Right;
        Grid.SetColumn(countText, 1);
        extBar.Children.Add(countText);

        var cancelBtn = StudioDialogChrome.CreateSubtleButton(pal, "取消");
        cancelBtn.Click += (_, _) => dialog?.Hide();
        startBtn.Click += (_, _) =>
        {
            var paths = BuildPaths().ToArray();
            if (paths.Length < 2) return;
            int effAlign = (alignEnabled || modeIndex == 2) ? alignMethod : 0;
            result = new MergeSheetResult(paths, modeIndex, effAlign, panoProjection, panoAutoCrop);
            dialog?.Hide();
        };

        var note = new TextBlock
        {
            Text = $"16-bit TIFF · {LocalizationService.Tr("选择保存位置")}",
            FontSize = 10.5,
            Foreground = pal.SecondaryText,
            TextWrapping = TextWrapping.Wrap
        };

        var root = new StackPanel { Width = 476, Spacing = 11 };
        root.Children.Add(StudioDialogChrome.CreateHeader(pal, "\uE81E", "多重曝光与全景合成", goldBadge: true));
        root.Children.Add(StudioDialogChrome.CreateFormSection(pal, "合成方式", modeSeg, modeHint));
        root.Children.Add(alignSection);
        root.Children.Add(panoSection);
        root.Children.Add(new StackPanel { Spacing = 6, Children = { pickTopRow, listFrame, extBar } });
        root.Children.Add(note);
        root.Children.Add(StudioDialogChrome.CreateFooterBar(pal, null, cancelBtn, startBtn));

        RefreshRows();
        dialog = StudioDialogChrome.CreateGlassDialog(xamlRoot, pal, 476, root);
        await StudioDialogChrome.TryShowDialogAsync(dialog);
        return result;
    }

    private static Button BuildMergeRow(
        DialogPalette pal, string title, WriteableBitmap? thumb,
        bool isChecked, bool removable, Action onTap)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        var thumbBox = new Border
        {
            Width = 30,
            Height = 30,
            CornerRadius = new CornerRadius(4),
            Background = pal.PillBg,
            Child = thumb != null
                ? new Image { Source = thumb, Stretch = Stretch.UniformToFill }
                : new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE91B", FontSize = 12, Foreground = pal.SecondaryText }
        };
        row.Children.Add(thumbBox);

        var nameLbl = new TextBlock
        {
            Text = title,
            FontSize = 11.5,
            Foreground = pal.PrimaryText,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(nameLbl, 1);
        row.Children.Add(nameLbl);

        var badgeIcon = new FontIcon
        {
            FontFamily = new FontFamily("Segoe Fluent Icons"),
            Glyph = removable ? "\uE711" : (isChecked ? "\uE73E" : "\uEA3A"),
            FontSize = 13,
            Foreground = removable ? pal.SecondaryText : (isChecked ? pal.GoldBrush : pal.SecondaryText),
            VerticalAlignment = VerticalAlignment.Center
        };
        Grid.SetColumn(badgeIcon, 2);
        row.Children.Add(badgeIcon);

        var btn = new Button
        {
            Content = row,
            HorizontalAlignment = HorizontalAlignment.Stretch,
            HorizontalContentAlignment = HorizontalAlignment.Stretch,
            Padding = new Thickness(6, 3, 8, 3),
            CornerRadius = new CornerRadius(6),
            BorderThickness = new Thickness(0),
            Background = (isChecked && !removable) ? pal.GoldSoftBrush : new SolidColorBrush(Colors.Transparent)
        };
        btn.Click += (_, _) => onTap();
        return btn;
    }
}
