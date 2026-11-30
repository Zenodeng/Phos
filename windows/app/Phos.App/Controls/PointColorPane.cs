using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using Phos.App.Services;
using Phos.Core.Models;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Linq;
using Windows.UI;

namespace Phos.App.Controls;

/// <summary>Guid-keyed Point Color swatch pane (preserving macOS 4.7.1 index-crash prevention fix).</summary>
public sealed class PointColorPane : StackPanel
{
    private readonly ToggleButton _eyedropperBtn;
    private readonly Button _addNeutralBtn;
    private readonly Button _clearBtn;
    private readonly StackPanel _swatchList;
    private readonly StackPanel _editorHost;

    private List<PointColorSwatch> _swatches = new();
    private Guid? _activeId;
    private bool _pickerActive;
    private string _lastSwatchListSig = string.Empty;

    private readonly SliderRow _hueShift;
    private readonly SliderRow _chromaShift;
    private readonly SliderRow _lumaShift;
    private readonly SliderRow _range;

    public event Action<bool>? PickerToggled;
    public event Action<PointColorSwatch>? SwatchAdded;
    public event Action<Guid>? SwatchDeleted;
    public event Action? SwatchesCleared;
    public event Action<Guid, Action<PointColorSwatch>, bool>? SwatchEdited;

    public PointColorPane()
    {
        Spacing = 6;

        var bar = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6 };
        _eyedropperBtn = new ToggleButton { FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        _eyedropperBtn.Click += (_, _) =>
        {
            _pickerActive = _eyedropperBtn.IsChecked == true;
            PickerToggled?.Invoke(_pickerActive);
        };
        _addNeutralBtn = new Button { FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        _addNeutralBtn.Click += (_, _) =>
        {
            var sw = new PointColorSwatch { Name = $"色板 {_swatches.Count + 1}" };
            SwatchAdded?.Invoke(sw);
        };
        _clearBtn = new Button { FontSize = 11, Padding = new Thickness(8, 3, 8, 3) };
        _clearBtn.Click += (_, _) => SwatchesCleared?.Invoke();

        bar.Children.Add(_eyedropperBtn);
        bar.Children.Add(_addNeutralBtn);
        bar.Children.Add(_clearBtn);
        Children.Add(bar);

        _swatchList = new StackPanel { Spacing = 4 };
        Children.Add(_swatchList);

        _hueShift = new SliderRow("pcHue", "色相偏移", -180, 180, 0, "°");
        _chromaShift = new SliderRow("pcChroma", "彩度偏移", -100, 100, 0);
        _lumaShift = new SliderRow("pcLuma", "明度偏移", -100, 100, 0);
        _range = new SliderRow("pcRange", "颜色范围", 0.05, 1.0, 0.4, "", 2, 0.01);

        _hueShift.ValueLiveChanged += v => EditActive(s => s.HueShift = v, false);
        _hueShift.ValueCommitted += v => EditActive(s => s.HueShift = v, true);
        _chromaShift.ValueLiveChanged += v => EditActive(s => s.ChromaShift = v, false);
        _chromaShift.ValueCommitted += v => EditActive(s => s.ChromaShift = v, true);
        _lumaShift.ValueLiveChanged += v => EditActive(s => s.LumaShift = v, false);
        _lumaShift.ValueCommitted += v => EditActive(s => s.LumaShift = v, true);
        _range.ValueLiveChanged += v => EditActive(s => s.Range = v, false);
        _range.ValueCommitted += v => EditActive(s => s.Range = v, true);

        _editorHost = new StackPanel { Spacing = 2, Visibility = Visibility.Collapsed };
        _editorHost.Children.Add(_hueShift);
        _editorHost.Children.Add(_chromaShift);
        _editorHost.Children.Add(_lumaShift);
        _editorHost.Children.Add(_range);
        Children.Add(_editorHost);

        Loaded += (_, _) => { LocalizationService.Shared.LanguageChanged -= RefreshText; LocalizationService.Shared.LanguageChanged += RefreshText; };
        Unloaded += (_, _) => LocalizationService.Shared.LanguageChanged -= RefreshText;
        RefreshText();
    }

    public event Action<Guid?>? SwatchSelected;

    public void RefreshText()
    {
        _eyedropperBtn.Content = LocalizationService.Tr("点颜色取样");
        _addNeutralBtn.Content = LocalizationService.Tr("添加色板");
        _clearBtn.Content = LocalizationService.Tr("清空");
        _hueShift.RefreshText();
        _chromaShift.RefreshText();
        _lumaShift.RefreshText();
        _range.RefreshText();
    }

    public void Bind(IReadOnlyList<PointColorSwatch> swatches, Guid? activeId, bool pickerActive)
    {
        _swatches = swatches.Select(s => s.Clone()).ToList();
        _activeId = activeId.HasValue && _swatches.Any(s => s.Id == activeId.Value)
            ? activeId
            : _swatches.FirstOrDefault()?.Id;
        _pickerActive = pickerActive;
        _eyedropperBtn.IsChecked = pickerActive;
        _clearBtn.IsEnabled = _swatches.Count > 0;

        string sig = (_activeId?.ToString() ?? "") + "|" + string.Join(";", _swatches.Select(s =>
            $"{s.Id}:{s.Name}:{s.Enabled}:{s.SampleRGB[0]:F2},{s.SampleRGB[1]:F2},{s.SampleRGB[2]:F2}"));
        if (sig != _lastSwatchListSig)
        {
            _lastSwatchListSig = sig;
            RebuildList();
        }
        BindEditor();
    }

    private void EditActive(Action<PointColorSwatch> mutate, bool commit)
    {
        if (_activeId is not Guid id) return;
        SwatchEdited?.Invoke(id, mutate, commit);
    }

    private void RebuildList()
    {
        _swatchList.Children.Clear();
        foreach (var sw in _swatches)
        {
            Guid sid = sw.Id; // Captured by Guid, never by index!
            bool selected = sid == _activeId;
            var row = new Grid
            {
                Padding = new Thickness(6, 4, 6, 4),
                CornerRadius = new CornerRadius(6),
                BorderThickness = new Thickness(selected ? 1.2 : 0.6),
                BorderBrush = new SolidColorBrush(selected ? ThemeService.BrandGold : Color.FromArgb(80, 128, 128, 128)),
                Background = new SolidColorBrush(selected ? Color.FromArgb(30, 201, 168, 118) : Colors.Transparent)
            };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

            var swatchCircle = new Ellipse
            {
                Width = 14, Height = 14,
                Fill = new SolidColorBrush(Color.FromArgb(255,
                    (byte)Math.Clamp(sw.SampleRGB[0] * 255, 0, 255),
                    (byte)Math.Clamp(sw.SampleRGB[1] * 255, 0, 255),
                    (byte)Math.Clamp(sw.SampleRGB[2] * 255, 0, 255))),
                Stroke = new SolidColorBrush(Color.FromArgb(120, 255, 255, 255)),
                StrokeThickness = 1,
                Margin = new Thickness(0, 0, 6, 0)
            };
            Grid.SetColumn(swatchCircle, 0);
            row.Children.Add(swatchCircle);

            var nameBtn = new Button
            {
                Content = sw.Name,
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0),
                HorizontalAlignment = HorizontalAlignment.Left,
                Padding = new Thickness(2),
                FontSize = 11
            };
            nameBtn.Click += (_, _) =>
            {
                _activeId = sid;
                RebuildList();
                BindEditor();
                SwatchSelected?.Invoke(sid);
            };
            Grid.SetColumn(nameBtn, 1);
            row.Children.Add(nameBtn);

            var enCheck = new CheckBox { IsChecked = sw.Enabled, MinWidth = 0, Padding = new Thickness(0) };
            enCheck.Click += (_, _) =>
            {
                bool on = enCheck.IsChecked == true;
                SwatchEdited?.Invoke(sid, s => s.Enabled = on, true);
            };
            Grid.SetColumn(enCheck, 2);
            row.Children.Add(enCheck);

            var delBtn = new Button
            {
                Content = "✕",
                FontSize = 10,
                Padding = new Thickness(6, 2, 6, 2),
                Background = new SolidColorBrush(Colors.Transparent),
                BorderThickness = new Thickness(0)
            };
            delBtn.Click += (_, _) => SwatchDeleted?.Invoke(sid);
            Grid.SetColumn(delBtn, 3);
            row.Children.Add(delBtn);

            _swatchList.Children.Add(row);
        }
    }

    private void BindEditor()
    {
        var cur = _activeId.HasValue ? _swatches.FirstOrDefault(s => s.Id == _activeId.Value) : null;
        if (cur is null)
        {
            _editorHost.Visibility = Visibility.Collapsed;
            return;
        }
        _editorHost.Visibility = Visibility.Visible;
        _hueShift.SetValue(cur.HueShift);
        _chromaShift.SetValue(cur.ChromaShift);
        _lumaShift.SetValue(cur.LumaShift);
        _range.SetValue(cur.Range);
    }
}
