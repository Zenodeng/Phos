using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Phos.App.Services;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using Windows.UI;

namespace Phos.App.Views;

internal sealed class DialogPalette
{
    public bool IsLight { get; private set; }
    public SolidColorBrush PanelBg { get; } = new();
    public SolidColorBrush CardBg { get; } = new();
    public SolidColorBrush SubtleBg { get; } = new();
    public SolidColorBrush PillBg { get; } = new();
    public SolidColorBrush Border { get; } = new();
    public SolidColorBrush Hairline { get; } = new();
    public SolidColorBrush PrimaryText { get; } = new();
    public SolidColorBrush SecondaryText { get; } = new();
    public Brush GoldBrush { get; } = new SolidColorBrush(ThemeService.BrandGold);
    public Brush GoldSoftBrush { get; } = new SolidColorBrush(Color.FromArgb(40, 201, 168, 118));
    public Brush GoldBorderBrush { get; } = new SolidColorBrush(Color.FromArgb(145, 201, 168, 118));
    public SolidColorBrush ErrorBrush { get; } = new();
    public SolidColorBrush SuccessBrush { get; } = new();

    public DialogPalette(XamlRoot xamlRoot)
    {
        ApplyTheme((xamlRoot.Content as FrameworkElement)?.ActualTheme ?? ElementTheme.Dark);
    }

    public void ApplyTheme(ElementTheme theme)
    {
        IsLight = theme == ElementTheme.Light;
        PanelBg.Color = IsLight ? Color.FromArgb(245, 246, 246, 246) : Color.FromArgb(246, 26, 26, 26);
        CardBg.Color = IsLight ? Color.FromArgb(255, 255, 255, 255) : Color.FromArgb(255, 34, 34, 34);
        SubtleBg.Color = IsLight ? Color.FromArgb(20, 0, 0, 0) : Color.FromArgb(22, 255, 255, 255);
        PillBg.Color = IsLight ? Color.FromArgb(255, 232, 232, 232) : Color.FromArgb(255, 38, 38, 38);
        Border.Color = IsLight ? Color.FromArgb(40, 0, 0, 0) : Color.FromArgb(42, 255, 255, 255);
        Hairline.Color = IsLight ? Color.FromArgb(26, 0, 0, 0) : Color.FromArgb(26, 255, 255, 255);
        PrimaryText.Color = IsLight ? Color.FromArgb(255, 26, 26, 26) : Color.FromArgb(255, 244, 244, 244);
        SecondaryText.Color = IsLight ? Color.FromArgb(255, 92, 92, 92) : Color.FromArgb(255, 178, 178, 178);
        ErrorBrush.Color = IsLight ? Color.FromArgb(255, 196, 43, 28) : Color.FromArgb(255, 255, 107, 114);
        SuccessBrush.Color = IsLight ? Color.FromArgb(255, 30, 142, 62) : Color.FromArgb(255, 76, 217, 128);
    }
}

internal static class StudioDialogChrome
{
    private static readonly System.Threading.SemaphoreSlim DialogGate = new(1, 1);
    private static volatile int _activeDialogCount;
    public static bool IsDialogOpen => _activeDialogCount > 0;

    /// <summary>Safely shows a ContentDialog, preventing WinUI 3 concurrent ShowAsync COMException crashes.</summary>
    public static async System.Threading.Tasks.Task<ContentDialogResult?> TryShowDialogAsync(ContentDialog dialog)
    {
        if (!DialogGate.Wait(0)) return null;
        System.Threading.Interlocked.Increment(ref _activeDialogCount);
        try
        {
            return await dialog.ShowAsync();
        }
        catch (System.Runtime.InteropServices.COMException)
        {
            return null;
        }
        finally
        {
            System.Threading.Interlocked.Decrement(ref _activeDialogCount);
            DialogGate.Release();
        }
    }

    public static ContentDialog CreateGlassDialog(
        XamlRoot xamlRoot, DialogPalette pal, double width, UIElement content,
        string? primaryText = null, string? closeText = null)
    {
        var dialog = new ContentDialog
        {
            XamlRoot = xamlRoot,
            Background = pal.PanelBg,
            BorderBrush = pal.Border,
            BorderThickness = new Thickness(1),
            CornerRadius = new CornerRadius(14),
            Padding = new Thickness(20),
            Content = content
        };
        if (width > 0)
        {
            dialog.Resources["ContentDialogMaxWidth"] = Math.Max(560, width + 64);
            dialog.Resources["ContentDialogMinWidth"] = width;
        }
        if (!string.IsNullOrEmpty(primaryText))
        {
            dialog.PrimaryButtonText = LocalizationService.Tr(primaryText);
            dialog.DefaultButton = ContentDialogButton.Primary;
        }
        if (!string.IsNullOrEmpty(closeText))
            dialog.CloseButtonText = LocalizationService.Tr(closeText);
        if (xamlRoot.Content is FrameworkElement owner)
        {
            void SyncTheme(FrameworkElement sender, object args)
            {
                dialog.RequestedTheme = owner.ActualTheme;
                pal.ApplyTheme(owner.ActualTheme);
            }

            dialog.RequestedTheme = owner.ActualTheme;
            dialog.Opened += (_, _) => owner.ActualThemeChanged += SyncTheme;
            dialog.Closed += (_, _) => owner.ActualThemeChanged -= SyncTheme;
        }
        return dialog;
    }

    public static Grid CreateHeader(
        DialogPalette pal, string glyph, string title, string? subtitle = null,
        bool goldBadge = false, FrameworkElement? trailing = null, bool translateTitle = true)
    {
        var header = new Grid { ColumnSpacing = 10 };
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        if (goldBadge)
        {
            var badge = new Border
            {
                Width = 32,
                Height = 32,
                CornerRadius = new CornerRadius(8),
                Background = pal.GoldBrush,
                VerticalAlignment = VerticalAlignment.Center,
                Child = new FontIcon
                {
                    FontFamily = new FontFamily("Segoe Fluent Icons"),
                    Glyph = glyph,
                    FontSize = 15,
                    Foreground = new SolidColorBrush(Colors.Black)
                }
            };
            header.Children.Add(badge);
        }
        else if (!string.IsNullOrEmpty(glyph))
        {
            var icon = new FontIcon
            {
                FontFamily = new FontFamily("Segoe Fluent Icons"),
                Glyph = glyph,
                FontSize = 17,
                Foreground = pal.GoldBrush,
                VerticalAlignment = VerticalAlignment.Center
            };
            header.Children.Add(icon);
        }

        var textCol = new StackPanel { Spacing = 2, VerticalAlignment = VerticalAlignment.Center };
        textCol.Children.Add(new TextBlock
        {
            Text = translateTitle ? LocalizationService.Tr(title) : title,
            FontSize = 16.5,
            FontWeight = FontWeights.SemiBold,
            Foreground = pal.PrimaryText
        });
        if (!string.IsNullOrWhiteSpace(subtitle))
        {
            textCol.Children.Add(new TextBlock
            {
                Text = subtitle,
                FontSize = 11.5,
                Foreground = pal.SecondaryText,
                TextTrimming = TextTrimming.CharacterEllipsis
            });
        }
        Grid.SetColumn(textCol, 1);
        header.Children.Add(textCol);

        if (trailing != null)
        {
            Grid.SetColumn(trailing, 2);
            header.Children.Add(trailing);
        }

        return header;
    }

    public static Border CreateFormSection(DialogPalette pal, string? title, params UIElement[] children)
    {
        var stack = new StackPanel { Spacing = 8 };
        if (!string.IsNullOrEmpty(title))
        {
            stack.Children.Add(new TextBlock
            {
                Text = LocalizationService.Tr(title),
                FontSize = 12,
                FontWeight = FontWeights.SemiBold,
                Foreground = pal.PrimaryText
            });
        }
        foreach (var child in children)
            stack.Children.Add(child);

        return new Border
        {
            CornerRadius = new CornerRadius(10),
            Padding = new Thickness(12),
            Background = pal.CardBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.8),
            Child = stack
        };
    }

    public static Border CreateSegmentedControl(
        DialogPalette pal, IReadOnlyList<string> labels, int selectedIndex,
        Action<int> onChanged, out Action<int> setSelected, bool equalWidth = true, bool compact = false, bool isEnabled = true)
    {
        var grid = new Grid { ColumnSpacing = 2 };
        var buttons = new List<Button>(labels.Count);
        int current = Math.Clamp(selectedIndex, 0, Math.Max(0, labels.Count - 1));

        void Refresh()
        {
            for (int i = 0; i < buttons.Count; i++)
            {
                bool active = i == current;
                buttons[i].Background = active ? pal.GoldSoftBrush : new SolidColorBrush(Colors.Transparent);
                buttons[i].BorderBrush = active ? pal.GoldBorderBrush : new SolidColorBrush(Colors.Transparent);
                buttons[i].Foreground = active ? pal.PrimaryText : pal.SecondaryText;
                buttons[i].FontWeight = active ? FontWeights.SemiBold : FontWeights.Normal;
                buttons[i].IsEnabled = isEnabled;
            }
        }

        for (int i = 0; i < labels.Count; i++)
        {
            grid.ColumnDefinitions.Add(new ColumnDefinition
            {
                Width = equalWidth ? new GridLength(1, GridUnitType.Star) : GridLength.Auto
            });
            int idx = i;
            var btn = new Button
            {
                Content = LocalizationService.Tr(labels[i]),
                HorizontalAlignment = HorizontalAlignment.Stretch,
                Height = compact ? 25 : 28,
                MinHeight = compact ? 25 : 28,
                Padding = compact ? new Thickness(8, 0, 8, 0) : new Thickness(10, 0, 10, 0),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(0.8),
                FontSize = compact ? 11 : 11.5
            };
            btn.Click += (_, _) =>
            {
                if (current == idx) return;
                current = idx;
                Refresh();
                onChanged(idx);
            };
            Grid.SetColumn(btn, i);
            grid.Children.Add(btn);
            buttons.Add(btn);
        }

        Refresh();
        setSelected = idx =>
        {
            current = Math.Clamp(idx, 0, Math.Max(0, labels.Count - 1));
            Refresh();
        };

        return new Border
        {
            CornerRadius = new CornerRadius(8),
            Padding = new Thickness(2),
            Background = pal.PillBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.6),
            Child = grid
        };
    }

    public static Button CreateGoldButton(string text, string? glyph = null, bool translate = true)
    {
        object content;
        string label = translate ? LocalizationService.Tr(text) : text;
        if (!string.IsNullOrEmpty(glyph))
        {
            content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                Children =
                {
                    new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = glyph, FontSize = 11.5 },
                    new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center }
                }
            };
        }
        else
        {
            content = label;
        }
        return new Button
        {
            Content = content,
            Background = new SolidColorBrush(ThemeService.BrandGold),
            Foreground = new SolidColorBrush(Colors.Black),
            FontWeight = FontWeights.SemiBold,
            FontSize = 12,
            CornerRadius = new CornerRadius(7),
            Padding = new Thickness(14, 6, 14, 6)
        };
    }

    public static Button CreateSubtleButton(DialogPalette pal, string text, string? glyph = null, bool translate = true, bool compact = false)
    {
        object content;
        string label = translate ? LocalizationService.Tr(text) : text;
        if (!string.IsNullOrEmpty(glyph))
        {
            content = new StackPanel
            {
                Orientation = Orientation.Horizontal,
                Spacing = 5,
                Children =
                {
                    new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = glyph, FontSize = compact ? 10.5 : 11.5 },
                    new TextBlock { Text = label, VerticalAlignment = VerticalAlignment.Center }
                }
            };
        }
        else
        {
            content = label;
        }
        return new Button
        {
            Content = content,
            Background = pal.SubtleBg,
            BorderBrush = pal.Hairline,
            BorderThickness = new Thickness(0.7),
            Foreground = pal.PrimaryText,
            FontSize = compact ? 11 : 12,
            CornerRadius = new CornerRadius(6),
            Padding = compact ? new Thickness(9, 4, 9, 4) : new Thickness(12, 6, 12, 6)
        };
    }

    public static StackPanel CreateFooterBar(DialogPalette pal, UIElement? leftContent, params Button[] rightButtons)
    {
        var row = new Grid { ColumnSpacing = 8 };
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

        if (leftContent != null)
        {
            if (leftContent is FrameworkElement fe) fe.VerticalAlignment = VerticalAlignment.Center;
            row.Children.Add(leftContent);
        }

        var right = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        foreach (var btn in rightButtons)
            right.Children.Add(btn);
        Grid.SetColumn(right, 1);
        row.Children.Add(right);

        return new StackPanel
        {
            Spacing = 10,
            Margin = new Thickness(0, 4, 0, 0),
            Children =
            {
                new Border { Height = 0.8, Background = pal.Hairline },
                row
            }
        };
    }

    public static UIElement CreateWatermarkPositionGrid(DialogPalette pal, string initialPos, Action<string> onChanged)
    {
        string[][] rows =
        [
            ["topLeft", "topCenter", "topRight"],
            ["middleLeft", "center", "middleRight"],
            ["bottomLeft", "bottomCenter", "bottomRight"]
        ];
        string active = string.IsNullOrWhiteSpace(initialPos) ? "bottomRight" : initialPos;
        var cells = new List<(string key, Button btn)>(9);

        void Refresh()
        {
            foreach (var (key, btn) in cells)
            {
                bool on = string.Equals(key, active, StringComparison.OrdinalIgnoreCase);
                btn.Background = on
                    ? pal.GoldBrush
                    : new SolidColorBrush(pal.IsLight ? Color.FromArgb(48, 0, 0, 0) : Color.FromArgb(55, 255, 255, 255));
                btn.BorderBrush = on ? pal.GoldBorderBrush : new SolidColorBrush(Colors.Transparent);
            }
        }

        var root = new StackPanel { Spacing = 3 };
        foreach (var r in rows)
        {
            var line = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 3 };
            foreach (var key in r)
            {
                string captured = key;
                var b = new Button
                {
                    Width = 22,
                    Height = 14,
                    MinWidth = 22,
                    MinHeight = 14,
                    Padding = new Thickness(0),
                    CornerRadius = new CornerRadius(3),
                    BorderThickness = new Thickness(0.6)
                };
                ToolTipService.SetToolTip(b, LocalizationService.Tr(captured));
                b.Click += (_, _) =>
                {
                    active = captured;
                    Refresh();
                    onChanged(captured);
                };
                cells.Add((captured, b));
                line.Children.Add(b);
            }
            root.Children.Add(line);
        }
        Refresh();
        return root;
    }
}
