using Microsoft.UI;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Phos.Core.Services;
using System;
using System.Collections.Generic;
using System.Linq;
using Windows.UI;

namespace Phos.App.Controls;

/// <summary>
/// Hierarchical cascading LUT / CLUT menu button matching upstream macOS CLUTPopupButton:
/// splits relative LUT names on '/' into nested folder submenus (prioritizing 常用推荐 and 我的LUT),
/// falls back to a flat list when searching, shows checkmarks on the active LUT and a bullet marker
/// on folders containing the active selection, and supports an inline external LUT import item.
/// </summary>
public sealed class ClutMenuButton : Button
{
    private readonly TextBlock _titleText;
    private readonly MenuFlyout _flyout = new();

    private string _selectedName = string.Empty;
    private IReadOnlyList<string> _items = Array.Empty<string>();
    private bool _flatList;
    private string _emptyPlaceholder = "选择胶片…";
    private string _noneTitle = "无（不使用 LUT）";
    private readonly bool _compact;
    private readonly bool _includeImport;

    public event Action<string>? ClutSelected;
    public event Action? ImportRequested;

    public ClutMenuButton(bool compact = false, bool includeImport = false)
    {
        _compact = compact;
        _includeImport = includeImport;

        HorizontalAlignment = HorizontalAlignment.Stretch;
        HorizontalContentAlignment = HorizontalAlignment.Stretch;
        Padding = compact ? new Thickness(7, 3, 7, 3) : new Thickness(8, 4, 8, 4);
        CornerRadius = new CornerRadius(5);
        MinHeight = compact ? 24 : 28;
        BorderThickness = new Thickness(0.8);

        _titleText = new TextBlock
        {
            FontSize = compact ? 10.5 : 11,
            TextTrimming = TextTrimming.CharacterEllipsis,
            VerticalAlignment = VerticalAlignment.Center
        };

        var chevron = new FontIcon
        {
            FontFamily = new FontFamily("Segoe Fluent Icons"),
            Glyph = "\uE70D",
            FontSize = 9,
            Opacity = 0.72,
            VerticalAlignment = VerticalAlignment.Center
        };

        var layout = new Grid { ColumnSpacing = 6 };
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        layout.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(_titleText, 0);
        Grid.SetColumn(chevron, 1);
        layout.Children.Add(_titleText);
        layout.Children.Add(chevron);
        Content = layout;

        _flyout.Opening += (_, _) => RebuildFlyout();
        Flyout = _flyout;

        UpdateTitle();
    }

    public void UpdateState(string selectedName, IReadOnlyList<string> items, bool flatList = false,
        string? emptyPlaceholder = null, string? noneTitle = null)
    {
        _selectedName = selectedName ?? string.Empty;
        _items = items ?? Array.Empty<string>();
        _flatList = flatList;
        if (emptyPlaceholder != null) _emptyPlaceholder = emptyPlaceholder;
        if (noneTitle != null) _noneTitle = noneTitle;
        UpdateTitle();
    }

    public void RefreshText()
    {
        UpdateTitle();
    }

    private void UpdateTitle()
    {
        string display = string.IsNullOrEmpty(_selectedName)
            ? LocalizationService.Tr(_emptyPlaceholder)
            : _selectedName;
        _titleText.Text = display;
        ToolTipService.SetToolTip(this, display);
    }

    private void RebuildFlyout()
    {
        _flyout.Items.Clear();

        var noneItem = new ToggleMenuFlyoutItem
        {
            Text = LocalizationService.Tr(_noneTitle),
            IsChecked = string.IsNullOrEmpty(_selectedName)
        };
        noneItem.Click += (_, _) => ClutSelected?.Invoke(string.Empty);
        _flyout.Items.Add(noneItem);

        if (_includeImport)
        {
            var importItem = new MenuFlyoutItem
            {
                Text = LocalizationService.Tr("导入外部 LUT (.cube / HALD)…"),
                Icon = new FontIcon { FontFamily = new FontFamily("Segoe Fluent Icons"), Glyph = "\uE8F4" }
            };
            importItem.Click += (_, _) => ImportRequested?.Invoke();
            _flyout.Items.Add(importItem);
        }

        if (_items.Count == 0) return;

        _flyout.Items.Add(new MenuFlyoutSeparator());

        if (_flatList)
        {
            foreach (var name in _items)
            {
                string captured = name;
                var item = new ToggleMenuFlyoutItem
                {
                    Text = captured,
                    IsChecked = string.Equals(captured, _selectedName, StringComparison.Ordinal)
                };
                item.Click += (_, _) => ClutSelected?.Invoke(captured);
                _flyout.Items.Add(item);
            }
            return;
        }

        var root = ClutFolderNode.BuildTree(_items);
        PopulateNode(root, _flyout.Items, topLevel: true);
    }

    private void PopulateNode(ClutFolderNode node, IList<MenuFlyoutItemBase> target, bool topLevel)
    {
        foreach (var child in node.SortedSubfolders(topLevel))
        {
            bool hasSelection = child.ContainsSelection(_selectedName);
            var sub = new MenuFlyoutSubItem
            {
                Text = hasSelection ? $"• {child.Name}" : child.Name
            };
            PopulateNode(child, sub.Items, topLevel: false);
            target.Add(sub);
        }

        foreach (var (label, fullName) in node.Files)
        {
            string captured = fullName;
            var item = new ToggleMenuFlyoutItem
            {
                Text = label,
                IsChecked = string.Equals(captured, _selectedName, StringComparison.Ordinal)
            };
            item.Click += (_, _) => ClutSelected?.Invoke(captured);
            target.Add(item);
        }
    }
}
