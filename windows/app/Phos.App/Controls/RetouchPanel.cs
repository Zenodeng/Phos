using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Phos.Core.Models;
using Phos.Core.Services;

namespace Phos.App.Controls;

public sealed class RetouchPanel : StackPanel
{
    private readonly ComboBox _mode = new() { HorizontalAlignment = HorizontalAlignment.Stretch };
    private readonly ComboBox _regions = new() { HorizontalAlignment = HorizontalAlignment.Stretch };
    private readonly ToggleButton _paint = new();
    private readonly ToggleButton _sample = new();
    private readonly Button _remove = new();
    private readonly CheckBox _enabled = new();
    private readonly SliderRow _radius = new("retouchRadius", "画笔半径", 0.005, 0.35, 0.025, "", 3, 0.005);
    private readonly SliderRow _feather = new("retouchFeather", "羽化", 0, 1, 0.5, "", 2, 0.01);
    private readonly SliderRow _opacity = new("retouchOpacity", "不透明度", 0, 100, 100, "%");
    private Guid? _selected;
    private (double X, double Y)? _source;
    private (RetouchMode Mode, double Opacity, (double X, double Y)? Source)? _pending;
    private IReadOnlyList<RetouchSpot> _spots = Array.Empty<RetouchSpot>();
    private string _regionsSig = string.Empty;
    private bool _binding;
    private bool _hasPhoto;

    public event Action<Action<EditParams>, bool>? EditRequested;
    public event Action<bool>? PaintingToggled;

    public bool IsPainting
    {
        get => _paint.IsChecked == true;
        set
        {
            if (_paint.IsChecked == value) return;
            _paint.IsChecked = value;
            if (!value) _sample.IsChecked = false;
            UpdateSourceButton();
        }
    }

    public RetouchPanel()
    {
        Spacing = 6;
        Children.Add(_mode);
        Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { _paint, _sample } });
        Children.Add(_radius);
        Children.Add(_feather);
        Children.Add(_opacity);
        Children.Add(_regions);
        Children.Add(new StackPanel { Orientation = Orientation.Horizontal, Spacing = 6, Children = { _enabled, _remove } });
        _mode.SelectionChanged += (_, _) => UpdateSourceButton();
        _paint.Click += (_, _) =>
        {
            if (!_binding) PaintingToggled?.Invoke(_paint.IsChecked == true);
        };
        _regions.SelectionChanged += (_, _) =>
        {
            if (_binding) return;
            _selected = (_regions.SelectedItem as ComboBoxItem)?.Tag as Guid?;
            _enabled.IsChecked = _spots.FirstOrDefault(spot => spot.Id == _selected)?.Enabled ?? false;
        };
        _sample.Click += (_, _) =>
        {
            if (_sample.IsChecked == true)
            {
                ToolTipService.SetToolTip(_sample, LocalizationService.Tr("点击照片取样"));
                _source = null;
            }
            UpdateSourceButton();
        };
        _enabled.Click += (_, _) =>
        {
            if (_selected is not Guid id) return;
            EditRequested?.Invoke(p =>
            {
                var spot = p.RetouchSpots.FirstOrDefault(s => s.Id == id);
                if (spot != null) spot.Enabled = _enabled.IsChecked == true;
            }, true);
        };
        _remove.Click += (_, _) =>
        {
            if (_selected is Guid id) EditRequested?.Invoke(p => p.RetouchSpots.RemoveAll(s => s.Id == id), true);
        };
        RefreshText();
    }

    public void RefreshText()
    {
        _mode.Header = LocalizationService.Tr("修复方式");
        int mode = Math.Max(0, _mode.SelectedIndex);
        _mode.ItemsSource = Enum.GetValues<RetouchMode>().Select(ModeLabel).ToArray();
        _mode.SelectedIndex = mode;
        _paint.Content = LocalizationService.Tr("在画布上涂绘");
        _regions.Header = LocalizationService.Tr("修复区域");
        _remove.Content = LocalizationService.Tr("删除");
        _enabled.Content = LocalizationService.Tr("启用");
        _radius.RefreshText();
        _feather.RefreshText();
        _opacity.RefreshText();
        _regionsSig = string.Empty;
        UpdateSourceButton();
    }

    public void Bind(IReadOnlyList<RetouchSpot> spots, bool hasPhoto)
    {
        _spots = spots;
        _hasPhoto = hasPhoto;
        _binding = true;
        try
        {
            var selected = spots.FirstOrDefault(s => s.Id == _selected) ?? spots.LastOrDefault();
            _selected = selected?.Id;
            string sig = string.Join("|", spots.Select(s => s.Id + ":" + (int)s.Mode));
            if (sig != _regionsSig)
            {
                _regionsSig = sig;
                _regions.Items.Clear();
                for (int i = 0; i < spots.Count; i++)
                {
                    var s = spots[i];
                    _regions.Items.Add(new ComboBoxItem { Content = $"{i + 1}. {ModeLabel(s.Mode)}", Tag = s.Id });
                }
            }
            for (int i = 0; i < _regions.Items.Count; i++)
            {
                if (_regions.Items[i] is ComboBoxItem ci && ci.Tag is Guid gid && gid == _selected)
                {
                    if (_regions.SelectedIndex != i) _regions.SelectedIndex = i;
                    break;
                }
            }
            _enabled.IsEnabled = _remove.IsEnabled = _regions.IsEnabled = selected != null;
            _enabled.IsChecked = selected?.Enabled ?? false;
            _paint.IsEnabled = hasPhoto;
            if (!hasPhoto) ResetTool();
            UpdateSourceButton();
        }
        finally
        {
            _binding = false;
        }
    }

    public void ResetTool()
    {
        _source = null;
        _sample.IsChecked = _paint.IsChecked = false;
        UpdateSourceButton();
    }

    public bool TrySetSource(double x, double y)
    {
        if (_sample.IsChecked != true) return false;
        _source = (x, 1 - y);
        _sample.IsChecked = false;
        UpdateSourceButton();
        return true;
    }

    public Stroke? BeginStroke()
    {
        if (!_hasPhoto || _paint.IsChecked != true || _sample.IsChecked == true || _mode.SelectedIndex < 0) return null;
        _pending = ((RetouchMode)_mode.SelectedIndex, _opacity.Value / 100, _source);
        return new Stroke { Radius = _radius.Value, Feather = _feather.Value };
    }

    public void CommitStroke(Stroke stroke)
    {
        if (_pending is not { } pending) return;
        _pending = null;
        var spot = new RetouchSpot
        {
            Mode = pending.Mode, Radius = stroke.Radius, Feather = stroke.Feather, Opacity = pending.Opacity,
            Points = stroke.Pts, SourceX = pending.Source?.X, SourceY = pending.Source?.Y
        };
        _selected = spot.Id;
        EditRequested?.Invoke(p => p.RetouchSpots.Add(spot), true);
    }

    private void UpdateSourceButton()
    {
        _sample.IsEnabled = _hasPhoto && _mode.SelectedIndex is 0 or 1;
        if (!_sample.IsEnabled) _sample.IsChecked = false;
        _sample.Content = LocalizationService.Tr(_source.HasValue && _mode.SelectedIndex != 2 ? "重新取样" : "取样来源");
    }

    private static string ModeLabel(RetouchMode mode) => LocalizationService.Tr(mode switch
    {
        RetouchMode.Heal => "污点修复",
        RetouchMode.Clone => "仿制克隆",
        _ => "内容识别消除"
    });
}
