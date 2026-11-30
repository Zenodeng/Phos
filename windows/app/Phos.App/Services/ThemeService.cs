using Microsoft.UI;
using Microsoft.UI.Composition.SystemBackdrops;
using Microsoft.UI.Dispatching;
using Microsoft.UI.System;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
using System;
using Windows.UI;
using Windows.UI.ViewManagement;

namespace Phos.App.Services;

public sealed class ThemeService
{
    public static readonly Color BrandGold = Color.FromArgb(255, 201, 168, 118); // #C9A876

    private readonly UISettings _uiSettings = new();
    private readonly ThemeSettings _themeSettings;
    private readonly Window _window;
    private readonly FrameworkElement _root;
    private readonly DispatcherQueue _dispatcher;

    public bool ReduceTransparency => !_uiSettings.AdvancedEffectsEnabled;
    public bool ReduceMotion => !_uiSettings.AnimationsEnabled;
    public bool HighContrast => _themeSettings.HighContrast;

    public event Action? AccessibilityChanged;

    public ThemeService(Window window, FrameworkElement root)
    {
        _window = window;
        _root = root;
        _dispatcher = window.DispatcherQueue;

        _themeSettings = ThemeSettings.CreateForWindowId(window.AppWindow.Id);
        _uiSettings.AdvancedEffectsEnabledChanged += OnSystemChanged;
        _uiSettings.AnimationsEnabledChanged += OnSystemChanged;
        _uiSettings.ColorValuesChanged += OnSystemChanged;
        _themeSettings.Changed += OnHighContrastChanged;
        _root.ActualThemeChanged += (_, _) => UpdateTitleBarColors();

        TryEnableBorderlessTitleBar();
    }

    private void TryEnableBorderlessTitleBar()
    {
        try
        {
            _window.ExtendsContentIntoTitleBar = true;
            if (AppWindowTitleBar.IsCustomizationSupported())
            {
                var tb = _window.AppWindow.TitleBar;
                tb.ExtendsContentIntoTitleBar = true;
                tb.PreferredHeightOption = TitleBarHeightOption.Tall;
            }
            UpdateTitleBarColors();
        }
        catch { }
    }

    public void UpdateTitleBarColors()
    {
        try
        {
            if (!AppWindowTitleBar.IsCustomizationSupported()) return;
            bool dark = _root.ActualTheme != ElementTheme.Light;
            var tb = _window.AppWindow.TitleBar;
            tb.ButtonBackgroundColor = Colors.Transparent;
            tb.ButtonInactiveBackgroundColor = Colors.Transparent;
            tb.ButtonForegroundColor = dark ? Color.FromArgb(255, 240, 240, 240) : Color.FromArgb(255, 26, 26, 26);
            tb.ButtonInactiveForegroundColor = dark ? Color.FromArgb(160, 180, 180, 180) : Color.FromArgb(160, 96, 96, 96);
            tb.ButtonHoverBackgroundColor = dark ? Color.FromArgb(28, 255, 255, 255) : Color.FromArgb(22, 0, 0, 0);
            tb.ButtonHoverForegroundColor = dark ? Colors.White : Colors.Black;
            tb.ButtonPressedBackgroundColor = dark ? Color.FromArgb(45, 255, 255, 255) : Color.FromArgb(35, 0, 0, 0);
        }
        catch { }
    }

    private void OnSystemChanged(UISettings sender, object args)
    {
        _dispatcher.TryEnqueue(() =>
        {
            ApplyBackdrop();
            UpdateTitleBarColors();
            AccessibilityChanged?.Invoke();
        });
    }

    private void OnHighContrastChanged(ThemeSettings sender, object args)
    {
        _dispatcher.TryEnqueue(() =>
        {
            ApplyBackdrop();
            UpdateTitleBarColors();
            AccessibilityChanged?.Invoke();
        });
    }

    public void ApplyAppearance(string choice)
    {
        _root.RequestedTheme = choice switch
        {
            "dark" => ElementTheme.Dark,
            "light" => ElementTheme.Light,
            _ => ElementTheme.Default
        };
        ApplyBackdrop();
        UpdateTitleBarColors();
    }

    public void ApplyBackdrop()
    {
        if (ReduceTransparency || HighContrast)
        {
            _window.SystemBackdrop = null;
        }
        else if (MicaController.IsSupported())
        {
            if (_window.SystemBackdrop is not MicaBackdrop)
                _window.SystemBackdrop = new MicaBackdrop { Kind = MicaKind.Base };
        }
        else if (DesktopAcrylicController.IsSupported())
        {
            if (_window.SystemBackdrop is not DesktopAcrylicBackdrop)
                _window.SystemBackdrop = new DesktopAcrylicBackdrop();
        }
    }

    public void Detach()
    {
        _uiSettings.AdvancedEffectsEnabledChanged -= OnSystemChanged;
        _uiSettings.AnimationsEnabledChanged -= OnSystemChanged;
        _uiSettings.ColorValuesChanged -= OnSystemChanged;
        _themeSettings.Changed -= OnHighContrastChanged;
    }
}
