using Microsoft.UI.Input;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Controls.Primitives;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Phos.App.Views;
using Phos.App.Interop;
using Phos.Core.Models;
using Phos.Core.Services;
using System.Text.Json;
using Windows.Storage.Pickers;
using Windows.System;
using Windows.UI.Core;
using WinRT.Interop;

namespace Phos.App;

public sealed partial class MainWindow
{
    private void BindStudioEvents()
    {
        CanvasView.ViewportRenderRequested += () => { QueueRender(); RefreshCanvasOverlay(); };
        CanvasView.ImagePointClicked += SampleCanvas;
        CanvasView.BeginMaskStroke = () => _workspace.CropMode || _workspace.ShowBefore ||
            _workspace.StraightenLineMode || _workspace.UprightGuideMode ||
            _workspace.WhiteBalancePicker || _workspace.PointColorPicker || Inspector.IsPickingFocus ? null : Inspector.BeginCanvasStroke();
        CanvasView.MaskStrokeCommitted += Inspector.CommitCanvasStroke;
        CanvasView.CropRectChanged += SetCropRectangle;
        CanvasView.CropAspectPresetRequested += ApplyCropAspectPreset;
        CanvasView.CropAspectFlipRequested += FlipCropAspectRatio;
        CanvasView.CropAspectLockToggled += locked =>
        {
            _workspace.CropAspectLocked = locked;
            if (locked && _workspace.CropAspectRatio == null && HasPhoto && _imageInfo.Height > 0)
            {
                var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
                _workspace.CropAspectRatio = (pw * _workspace.Params.CropW) / Math.Max(1.0, ph * _workspace.Params.CropH);
            }
            RefreshControls();
            RefreshCanvasOverlay();
        };
        CanvasView.CropResetRequested += () =>
        {
            if (!HasPhoto) return;
            _workspace.CropAspectPresetId = "free";
            _workspace.CropAspectRatio = null;
            _workspace.CropAspectLocked = false;
            Edit(p =>
            {
                p.CropX = 0; p.CropY = 0; p.CropW = 1; p.CropH = 1;
                p.Straighten = 0; p.Rotation = 0; p.Flipped = false;
            }, commit: true);
            RefreshCanvasOverlay();
        };
        CanvasView.StraightenAngleChanged += ApplyStraighten;
        CanvasView.LevelDragStateChanged += dragging =>
        {
            _workspace.LevelDragging = dragging;
            RefreshCanvasOverlay();
        };
        CanvasView.ConstrainRotateToggled += on =>
        {
            _workspace.ConstrainRotateCrop = on;
            if (on && HasPhoto && Math.Abs(_workspace.Params.Straighten) >= 0.05)
                ApplyStraighten(_workspace.Params.Straighten, commit: true);
            else
            {
                RefreshControls();
                RefreshCanvasOverlay();
            }
        };
        CanvasView.SampleCanvasRgb = (u, v) =>
        {
            if (!HasPhoto) return null;
            return _engine.SampleColor(_image, _workspace.Params.ToJson(), u, v, false, out double r, out double g, out double b)
                ? [Math.Clamp(r, 0, 1), Math.Clamp(g, 0, 1), Math.Clamp(b, 0, 1)]
                : null;
        };
        CanvasView.MaskDraftChanged += draft =>
        {
            _activeMaskDraft = PhosJson.DeepClone(draft);
            QueueRender();
        };
        CanvasView.MaskDraftCommitted += draft =>
        {
            _activeMaskDraft = null;
            _workspace.MaskDrawingKind = null;
            var added = PhosJson.DeepClone(draft);
            _workspace.SelectedMaskId = added.Id;
            _workspace.SelectedMaskComponentId = null;
            _workspace.ShowMaskOverlay = true;
            _workspace.MaskTool = MaskTool.Position;
            Edit(p => p.Masks.Add(added), commit: true);
            RefreshCanvasOverlay();
        };
        CanvasView.MaskGeometryChanged += (updated, isComp, commit) =>
        {
            if (!HasPhoto || _workspace.SelectedMaskId is not Guid mid) return;
            Edit(p =>
            {
                var target = p.Masks.FirstOrDefault(m => m.Id == mid);
                if (target == null) return;
                if (isComp && _workspace.SelectedMaskComponentId is Guid cid)
                {
                    var comp = target.Components.FirstOrDefault(c => c.Id == cid);
                    comp?.ApplyGeometryFrom(updated);
                }
                else
                {
                    target.X0 = updated.X0; target.Y0 = updated.Y0;
                    target.X1 = updated.X1; target.Y1 = updated.Y1;
                    target.Radius = updated.Radius; target.RadiusX = updated.RadiusX; target.RadiusY = updated.RadiusY;
                    target.RadialAngle = updated.RadialAngle; target.Feather = updated.Feather;
                    target.GradientVersion = updated.GradientVersion;
                }
            }, commit);
            if (commit) RefreshCanvasOverlay();
        };
        CanvasView.MaskColorSampleRequested += (u, v, compId, commit) =>
        {
            if (!HasPhoto || _workspace.SelectedMaskId is not Guid mid) return;
            if (!_engine.SampleColor(_image, _workspace.Params.ToJson(), u, v, false, out double r, out double g, out double b))
                return;
            r = Math.Clamp(r, 0, 1); g = Math.Clamp(g, 0, 1); b = Math.Clamp(b, 0, 1);
            double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            Edit(p =>
            {
                var target = p.Masks.FirstOrDefault(m => m.Id == mid);
                if (target == null) return;
                if (compId is Guid cid && target.Components.FirstOrDefault(c => c.Id == cid) is { } comp)
                {
                    if (comp.Kind == MaskKind.ColorRange) comp.SampleRGB = [r, g, b];
                    else if (comp.Kind == MaskKind.LuminanceRange)
                    {
                        double half = Math.Max(comp.LumSoft, 0.08) * 0.7;
                        comp.LumLow = Math.Clamp(lum - half, 0, 1);
                        comp.LumHigh = Math.Clamp(lum + half, 0, 1);
                    }
                }
                else
                {
                    if (target.Kind == MaskKind.ColorRange) target.SampleRGB = [r, g, b];
                    else if (target.Kind == MaskKind.LuminanceRange)
                    {
                        double half = Math.Max(target.LumSoft, 0.08) * 0.7;
                        target.LumLow = Math.Clamp(lum - half, 0, 1);
                        target.LumHigh = Math.Clamp(lum + half, 0, 1);
                    }
                }
            }, commit);
        };
        CanvasView.MaskPaintStrokeUpdated += (stroke, isRefining, compId, isNew, commit) =>
        {
            if (!HasPhoto || _workspace.SelectedMaskId is not Guid mid) return;
            var copy = PhosJson.DeepClone(stroke);
            Edit(p =>
            {
                var target = p.Masks.FirstOrDefault(m => m.Id == mid);
                if (target == null) return;
                List<Stroke> list;
                if (isRefining) list = target.Refinements;
                else if (compId is Guid cid && target.Components.FirstOrDefault(c => c.Id == cid) is { } comp) list = comp.Strokes;
                else list = target.Strokes;
                if (isNew || list.Count == 0) list.Add(copy);
                else list[^1] = copy;
            }, commit);
        };
        CanvasView.StraightenLineToggleRequested += () => SetStraightenLineMode(!_workspace.StraightenLineMode);
        CanvasView.StraightenLineCompleted += deltaDeg =>
        {
            _workspace.StraightenLineMode = false;
            ApplyStraighten(_workspace.Params.Straighten + deltaDeg, commit: true);
        };
        CanvasView.UprightGuidesChanged += (guides, commit) =>
        {
            if (!HasPhoto) return;
            Edit(p =>
            {
                p.UprightGuides = guides;
                if (guides.Count >= 2) p.PerspectiveAuto = false;
            }, commit);
            RefreshUprightSolution();
            RefreshCanvasOverlay();
        };
        CanvasView.SoftProofChanged += (enabled, profileId, intent, paperInk, gamutWarn) =>
        {
            _workspace.SoftProofEnabled = enabled;
            _workspace.SoftProofProfileId = profileId;
            _workspace.SoftProofIntent = intent == "relativeColorimetric" ? 1 : 0;
            _workspace.SoftProofSimulatePaper = paperInk;
            _workspace.SoftProofGamutWarning = gamutWarn;
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
        };
        CanvasView.ImportIccRequested += ImportIccProfileAsync;
        CanvasView.CropAccepted += () => EndCrop(accept: true);
        CanvasView.CropCancelled += () => EndCrop(accept: false);
        CanvasView.CropRotateRequested += delta =>
        {
            if (!HasPhoto) return;
            int d = ((delta % 360) + 360) % 360;
            if ((d == 90 || d == 270) && _workspace.CropAspectRatio is { } ar && ar > 0.05)
                _workspace.CropAspectRatio = 1.0 / ar;
            Edit(p => TransformCropOnRotate90(p, delta), commit: true);
        };
        CanvasView.CropFlipRequested += () =>
        {
            if (HasPhoto) Edit(TransformCropOnFlip, commit: true);
        };
        CanvasView.CropAutoStraightenRequested += RunAutoStraighten;
        CanvasView.SplitPositionChanged += position =>
        {
            _workspace.SplitPosition = position;
            QueueRender();
        };
        CanvasView.GridPhotoActivated += index =>
        {
            SelectPhoto(index, returnToSingle: true);
            RefreshBrowser();
        };
        CanvasView.LockReferenceRequested += () =>
        {
            _workspace.ReferencePhotoPath = _workspace.CurrentItem?.FilePath;
            Inspector.SetQuickColorMatchReference(_workspace.ReferencePhotoPath, isLockedReference: true);
            RefreshDisplayMode();
        };
        CanvasView.BackToSingleRequested += () => SwitchDisplay(CanvasDisplayMode.Single);
        CanvasView.EmptyOpenFolderRequested += () => OpenFolderClick(this, new RoutedEventArgs());
        CanvasView.EmptyOpenPhotosRequested += () => OpenPhotosClick(this, new RoutedEventArgs());

        ZoomFlyout.Opening += (_, _) => RebuildZoomFlyout();
        LanguageFlyout.Opening += (_, _) => RebuildLanguageFlyout();
        MoreFlyout.Opening += (_, _) => RebuildMoreFlyout();
        FilterFlyout.Opening += (_, _) => RebuildFilterFlyout();

        Inspector.EditRequested += Edit;
        Inspector.GroupResetRequested += group => Commit(ParameterGroupSchema.Reset(group, _workspace.Params));
        Inspector.ResetAllRequested += async () =>
        {
            if (!HasPhoto) return;
            if (await StudioDialogs.ShowConfirmDialogAsync(
                StudioRoot.XamlRoot, "恢复所有默认参数？", "此操作可撤销，原始照片不会改变。", "恢复默认"))
            {
                _workspace.SelectedMaskId = null;
                Commit(new EditParams());
            }
        };
        Inspector.OpenAiWorkspaceRequested += () => OpenNativeAiWorkbench(0);
        Inspector.OpenColorMatchWorkbenchRequested += () => OpenNativeAiWorkbench(1);
        Inspector.PickColorMatchReferenceRequested += async () =>
        {
            var picker = new FileOpenPicker();
            foreach (var ext in WorkspaceStateModel.SupportedExtensions) picker.FileTypeFilter.Add(ext);
            InitializeWithWindow.Initialize(picker, Hwnd);
            var f = await picker.PickSingleFileAsync();
            if (f != null && !_closed)
                Inspector.SetQuickColorMatchReference(f.Path, isLockedReference: false);
        };
        Inspector.QuickColorMatchRequested += async (refPath, protectSkin, strength) =>
        {
            if (!HasPhoto || _workspace.CropMode) return;
            int epoch = _renderEpoch;
            Guid? itemId = _workspace.CurrentItem?.Id;
            IntPtr imgHandle = _image;
            var baselineJson = _workspace.Params.ToJson();
            var optsJson = JsonSerializer.Serialize(new
            {
                matchExposure = true,
                matchToneCurve = true,
                matchColorGrade = true,
                matchHSL = true,
                matchFilmTexture = false,
                protectSkinTones = protectSkin,
                strength
            });
            StatusText.Text = Tr("正在计算参考图 OKLab 色彩统计与色偏矩阵");
            var (ok, resJson, err) = await Task.Run(() =>
            {
                lock (_nativeLifetimeLock)
                {
                    if (_closed || epoch != _renderEpoch || _image != imgHandle || imgHandle == IntPtr.Zero)
                        return (false, string.Empty, "已取消");
                    return _engine.ColorMatchJson(imgHandle, baselineJson, refPath, optsJson, out string rj, out string er)
                        ? (true, rj, string.Empty)
                        : (false, string.Empty, er);
                }
            });
            if (_closed || epoch != _renderEpoch || _workspace.CurrentItem?.Id != itemId) return;
            if (!ok)
            {
                StatusText.Text = $"{Tr("对色失败")} · {err}";
                return;
            }
            try
            {
                using var doc = JsonDocument.Parse(resJson);
                var r = doc.RootElement;
                double d0 = r.TryGetProperty("initialDeltaE", out var e0) ? e0.GetDouble() : 0;
                double d1 = r.TryGetProperty("finalDeltaE", out var e1) ? e1.GetDouble() : 0;
                double ms = r.TryGetProperty("elapsedMs", out var ems) ? ems.GetDouble() : 0;
                var pal = new List<double[]>();
                if (r.TryGetProperty("referencePalette", out var pArr) && pArr.ValueKind == JsonValueKind.Array)
                {
                    foreach (var sw in pArr.EnumerateArray())
                        if (sw.GetArrayLength() >= 3)
                            pal.Add([sw[0].GetDouble(), sw[1].GetDouble(), sw[2].GetDouble()]);
                }
                Inspector.SetQuickColorMatchResult(d0, d1, ms, pal);
                if (r.TryGetProperty("params", out var pEl))
                {
                    Commit(EditParams.FromJson(pEl.GetRawText()));
                    StatusText.Text = $"{Tr("已完成参考图对色")} · ΔE {d0:F1} → {d1:F1}";
                }
            }
            catch (Exception ex) { StatusText.Text = ex.Message; }
        };
        Inspector.OpenPresetsRequested += async () => await StudioDialogs.ShowPresetsDialogAsync(
            StudioRoot.XamlRoot, Hwnd, _engine, _image, HasPhoto, _workspace.Params, Commit);
        Inspector.OpenPhotoInfoRequested += async () =>
        {
            if (_workspace.CurrentItem is { } photo)
            {
                await StudioDialogs.ShowPhotoInfoDialogAsync(
                    StudioRoot.XamlRoot,
                    photo,
                    _imageInfo,
                    _renderedWidth,
                    _renderedHeight,
                    _isHdr && _workspace.EdrEnabled,
                    keywords =>
                    {
                        photo.Keywords = keywords;
                        _workspace.SaveCurrentSidecar();
                        RefreshBrowser();
                        ReportSaveFailure();
                    });
            }
        };
        Inspector.PointColorSwatchSelected += id => _workspace.ActivePointColorSwatchId = id;
        Inspector.WhiteBalancePickerToggled += on =>
        {
            _workspace.WhiteBalancePicker = on;
            if (on) { _workspace.PointColorPicker = false; Inspector.IsPickingFocus = false; }
            RefreshControls();
            if (on) SwitchDisplay(CanvasDisplayMode.Single);
            RefreshCanvasOverlay();
        };
        Inspector.PointColorPickerToggled += on =>
        {
            _workspace.LocalPointColorMaskId = null;
            _workspace.PointColorPicker = on;
            if (on) { _workspace.WhiteBalancePicker = false; _workspace.RetouchActive = false; Inspector.IsPickingFocus = false; }
            RefreshControls();
            if (on) SwitchDisplay(CanvasDisplayMode.Single);
            RefreshCanvasOverlay();
        };
        Inspector.ClutSelected += name =>
        {
            if (!HasPhoto) return;
            _workspace.ApplyClut(name);
            InvalidateCurrentThumbnails();
            RefreshPresentation();
            ReportSaveFailure();
        };
        Inspector.FilmPrintPresetSelected += preset =>
        {
            if (!HasPhoto) return;
            _workspace.ApplyFilmPrintPreset(preset);
            InvalidateCurrentThumbnails();
            RefreshPresentation();
            ReportSaveFailure();
        };
        Inspector.RetouchPaintingToggled += on =>
        {
            _workspace.RetouchActive = on;
            if (on)
            {
                _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
                _workspace.LocalPointColorMaskId = null;
                _workspace.MaskDrawingKind = null;
            }
            RefreshControls();
            RefreshCanvasOverlay();
        };
        BindMaskPanelEvents();
        Inspector.FocusPickerToggled += () =>
        {
            if (Inspector.IsPickingFocus)
            {
                _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
                SwitchDisplay(CanvasDisplayMode.Single);
            }
            RefreshControls();
            RefreshCanvasOverlay();
        };
        Inspector.DepthOverlayToggled += () => { SwitchDisplay(CanvasDisplayMode.Single); QueueRender(); };
        Inspector.AutoToneRequested += ApplyAutoTone;
        Inspector.AutoStrengthChanged += SetAutoToneStrength;
        Inspector.AutoUndoRequested += UndoAutoTone;
        Inspector.ClutRefreshRequested += () =>
        {
            _engine.ClutReload();
            RefreshCluts();
            QueueRender();
        };
        Inspector.ClutImportRequested += ImportClutFileAsync;
        Inspector.DcpImportRequested += ImportDcpProfileAsync;
        Inspector.LensConfigDialogRequested += async () =>
        {
            if (HasPhoto)
                await StudioDialogs.ShowLensProfileDialogAsync(StudioRoot.XamlRoot, Hwnd, _engine, _imageInfo,
                    _workspace.Params.LensCorrection, HasPhoto, lens => Edit(p => p.LensCorrection = lens, commit: true));
        };
        Inspector.LensCompareToggled += on =>
        {
            _workspace.LensCompare = on;
            RefreshPresentation();
        };
        Inspector.LensGridToggled += on =>
        {
            _workspace.LensGrid = on;
            RefreshCanvasOverlay();
        };
        Inspector.ToggleCropModeRequested += ToggleCrop;
        Inspector.AutoStraightenRequested += RunAutoStraighten;
        Inspector.StraightenAngleChanged += ApplyStraighten;
        Inspector.LevelDragStateChanged += dragging =>
        {
            _workspace.LevelDragging = dragging;
            RefreshCanvasOverlay();
        };
        Inspector.StraightenLineToolToggled += SetStraightenLineMode;
        Inspector.ConstrainRotateToggled += on =>
        {
            _workspace.ConstrainRotateCrop = on;
            if (on && HasPhoto && Math.Abs(_workspace.Params.Straighten) >= 0.05)
                ApplyStraighten(_workspace.Params.Straighten, commit: true);
            else
                RefreshControls();
        };
        Inspector.CropAspectPresetRequested += ApplyCropAspectPreset;
        Inspector.CropAspectFlipRequested += FlipCropAspectRatio;
        Inspector.CropAspectLockToggled += locked =>
        {
            _workspace.CropAspectLocked = locked;
            if (locked && _workspace.CropAspectRatio == null && HasPhoto && _imageInfo.Height > 0)
            {
                var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
                _workspace.CropAspectRatio = (pw * _workspace.Params.CropW) / Math.Max(1.0, ph * _workspace.Params.CropH);
            }
            RefreshControls();
            RefreshCanvasOverlay();
        };
        Inspector.CropRotateRequested += delta =>
        {
            if (HasPhoto) Edit(p => TransformCropOnRotate90(p, delta), commit: true);
        };
        Inspector.CropFlipRequested += () =>
        {
            if (HasPhoto) Edit(TransformCropOnFlip, commit: true);
        };
        Inspector.UprightGuideModeToggled += SetUprightGuideMode;
        Inspector.CategoryChanged += OnInspectorCategoryChanged;
    }

    private void OnInspectorCategoryChanged(InspectorCategory cat)
    {
        _workspace.Category = cat;
        if (cat != InspectorCategory.Masks)
        {
            _workspace.ClearTransientMaskModes();
            _activeMaskDraft = null;
        }
        RefreshControls();
        RefreshCanvasOverlay();
        QueueRender();
    }

    private void BindMaskPanelEvents()
    {
        var mp = Inspector.MaskPanel;
        mp.CreateMaskRequested += kind =>
        {
            if (!HasPhoto || _workspace.CropMode) return;
            _workspace.ShowBefore = false;
            _workspace.WhiteBalancePicker = _workspace.PointColorPicker = _workspace.RetouchActive = false;
            _workspace.LocalPointColorMaskId = null;
            Inspector.IsPickingFocus = false;
            SwitchDisplay(CanvasDisplayMode.Single);

            if (kind is MaskKind.Linear or MaskKind.Radial)
            {
                _workspace.MaskDrawingKind = kind;
                _workspace.MaskTool = MaskTool.Position;
                _workspace.ShowMaskOverlay = true;
                StatusText.Text = Tr(kind == MaskKind.Linear
                    ? "在画布上拖动绘制线性渐变（Esc 取消）"
                    : "在画布上拖动绘制径向渐变（Esc 取消）");
                RefreshControls();
                RefreshCanvasOverlay();
                return;
            }

            _workspace.MaskDrawingKind = null;
            var mask = new Mask { Kind = kind, Name = kind.Label(), GradientVersion = 1 };
            _workspace.SelectedMaskId = mask.Id;
            _workspace.SelectedMaskComponentId = null;
            _workspace.ShowMaskOverlay = true;
            _workspace.MaskTool = kind is MaskKind.Brush or MaskKind.Depth ? MaskTool.Paint : MaskTool.Position;
            Edit(p => p.Masks.Add(mask), commit: true);
            RefreshCanvasOverlay();
        };

        mp.MaskSelected += id =>
        {
            _workspace.SelectedMaskId = id;
            _workspace.SelectedMaskComponentId = null;
            _workspace.MaskDrawingKind = null;
            _activeMaskDraft = null;
            if (id.HasValue) _workspace.MaskTool = MaskTool.Position;
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
        };

        mp.ComponentSelected += id =>
        {
            _workspace.SelectedMaskComponentId = id;
            RefreshControls();
            RefreshCanvasOverlay();
        };

        mp.RenameMaskRequested += async id =>
        {
            var target = _workspace.Params.Masks.FirstOrDefault(m => m.Id == id);
            if (target == null) return;
            var name = await StudioDialogs.ShowTextPromptAsync(StudioRoot.XamlRoot, "重命名蒙版", "蒙版名称", target.Name, "保存");
            if (_closed || string.IsNullOrWhiteSpace(name)) return;
            string trimmed = name.Trim();
            Edit(p =>
            {
                var found = p.Masks.FirstOrDefault(m => m.Id == id);
                if (found != null) found.Name = trimmed;
            }, commit: true);
        };

        mp.DuplicateMaskRequested += id =>
        {
            var src = _workspace.Params.Masks.FirstOrDefault(m => m.Id == id);
            if (src == null) return;
            var copy = PhosJson.DeepClone(src);
            copy.Id = Guid.NewGuid();
            copy.Name = (src.Name == src.Kind.Label() ? Tr(src.Name) : src.Name) + Tr(" 副本");
            foreach (var c in copy.Components) c.Id = Guid.NewGuid();
            _workspace.SelectedMaskId = copy.Id;
            _workspace.SelectedMaskComponentId = null;
            Edit(p => p.Masks.Add(copy), commit: true);
            RefreshCanvasOverlay();
        };

        mp.RemoveMaskRequested += id =>
        {
            Edit(p => p.Masks.RemoveAll(m => m.Id == id), commit: true);
            if (_workspace.SelectedMaskId == id)
            {
                _workspace.SelectedMaskId = _workspace.Params.Masks.FirstOrDefault()?.Id;
                _workspace.SelectedMaskComponentId = null;
                if (!_workspace.SelectedMaskId.HasValue) _workspace.ShowMaskOverlay = false;
            }
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
        };

        mp.RecomputeAiMaskRequested += id =>
        {
            if (!HasPhoto) return;
            lock (_nativeLifetimeLock)
            {
                if (_image != IntPtr.Zero) _engine.InvalidateAiMaskCache(_image);
            }
            Guid nextId = Guid.NewGuid();
            Edit(p =>
            {
                var target = p.Masks.FirstOrDefault(m => m.Id == id);
                if (target != null) target.Id = nextId;
            }, commit: true);
            if (_workspace.SelectedMaskId == id) _workspace.SelectedMaskId = nextId;
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
            StatusText.Text = Tr("已重新计算 AI 蒙版");
        };

        mp.RecomputeAiComponentRequested += (maskId, compId) =>
        {
            if (!HasPhoto) return;
            lock (_nativeLifetimeLock)
            {
                if (_image != IntPtr.Zero) _engine.InvalidateAiMaskCache(_image);
            }
            Guid nextCid = Guid.NewGuid();
            Edit(p =>
            {
                var target = p.Masks.FirstOrDefault(m => m.Id == maskId);
                var comp = target?.Components.FirstOrDefault(c => c.Id == compId);
                if (comp != null) comp.Id = nextCid;
            }, commit: true);
            if (_workspace.SelectedMaskComponentId == compId) _workspace.SelectedMaskComponentId = nextCid;
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
            StatusText.Text = Tr("已重新计算 AI 子蒙版");
        };

        mp.ShowOverlayToggled += on =>
        {
            _workspace.ShowMaskOverlay = on;
            RefreshControls();
            QueueRender();
        };

        mp.MaskToolChanged += tool =>
        {
            _workspace.MaskTool = tool;
            if (tool != MaskTool.Position)
            {
                _workspace.ShowMaskOverlay = true;
                _workspace.RetouchActive = false;
                _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
                _workspace.LocalPointColorMaskId = null;
            }
            RefreshControls();
            RefreshCanvasOverlay();
            QueueRender();
        };

        mp.BrushSettingsChanged += (radius, feather, autoMask) =>
        {
            _workspace.BrushRadius = radius;
            _workspace.BrushFeather = feather;
            _workspace.BrushAutoMask = autoMask;
            RefreshCanvasOverlay();
        };

        mp.LocalPointColorPickToggled += (maskId, on) =>
        {
            _workspace.LocalPointColorMaskId = on ? maskId : null;
            _workspace.PointColorPicker = on;
            if (on)
            {
                _workspace.WhiteBalancePicker = false;
                _workspace.RetouchActive = false;
                Inspector.IsPickingFocus = false;
                SwitchDisplay(CanvasDisplayMode.Single);
            }
            RefreshControls();
            RefreshCanvasOverlay();
        };

        mp.ImportSkyModelRequested += async () =>
        {
            var picker = new FileOpenPicker();
            picker.FileTypeFilter.Add(".onnx");
            InitializeWithWindow.Initialize(picker, Hwnd);
            var file = await picker.PickSingleFileAsync();
            if (file is null || _closed) return;
            try
            {
                Directory.CreateDirectory(AppPaths.ModelsDirectory);
                File.Copy(file.Path, OptionalOnnxModel.Sky.ModelPath, overwrite: true);
                lock (_nativeLifetimeLock)
                {
                    if (_image != IntPtr.Zero) _engine.InvalidateAiMaskCache(_image);
                }
                Inspector.MaskPanel.RefreshSkyModelStatus();
                QueueRender();
                StatusText.Text = Tr("已启用 ONNX 天空模型");
            }
            catch (Exception ex)
            {
                StatusText.Text = $"{Tr("导入天空模型失败")} · {ex.Message}";
            }
        };

        mp.RemoveSkyModelRequested += () =>
        {
            try
            {
                if (File.Exists(OptionalOnnxModel.Sky.ModelPath))
                    File.Delete(OptionalOnnxModel.Sky.ModelPath);
                lock (_nativeLifetimeLock)
                {
                    if (_image != IntPtr.Zero) _engine.InvalidateAiMaskCache(_image);
                }
                Inspector.MaskPanel.RefreshSkyModelStatus();
                QueueRender();
                StatusText.Text = Tr("已移除 ONNX 天空模型，切回内置分割");
            }
            catch (Exception ex)
            {
                StatusText.Text = ex.Message;
            }
        };
    }

    private void RefreshText()
    {
        ModeAButton.Content = Tr("A 沉浸");
        ModeBButton.Content = Tr("B 选片");
        LanguageText.Text = LocalizationService.Shared.IsEnglish ? "EN" : "简中";
        SearchBox.PlaceholderText = FilmSearchBox.PlaceholderText = Tr("搜索照片");

        ToolTipService.SetToolTip(BrowserToggleButton, Tr("显示或隐藏照片浏览器"));
        ToolTipService.SetToolTip(UndoButton, Tr("撤销"));
        ToolTipService.SetToolTip(RedoButton, Tr("重做"));
        ToolTipService.SetToolTip(PrevPhotoButton, Tr("上一张照片"));
        ToolTipService.SetToolTip(NextPhotoButton, Tr("下一张照片"));
        ToolTipService.SetToolTip(ZoomModeButton, Tr("画布观看方式"));
        ToolTipService.SetToolTip(ModeAButton, Tr("A 沉浸编辑：铺满画布与紧凑列表"));
        ToolTipService.SetToolTip(ModeBButton, Tr("B 连续选片：完整画布与横向胶片条"));
        ToolTipService.SetToolTip(FullResButton, Tr("切换全像素 / 交互预览"));
        ToolTipService.SetToolTip(StatusFullResButton, Tr("切换全像素 / 交互预览"));
        StatusCancelJobLabel.Text = Tr("取消处理");
        ToolTipService.SetToolTip(BeforeButton, Tr("原图与调整后对比"));
        ToolTipService.SetToolTip(OpenFolderButton, Tr("打开文件夹"));
        ToolTipService.SetToolTip(ExportButton, Tr("导出当前照片"));
        ToolTipService.SetToolTip(InspectorToggleButton, Tr("显示或隐藏调整面板"));
        ToolTipService.SetToolTip(LanguageButton, Tr("语言"));
        ToolTipService.SetToolTip(MoreButton, Tr("更多操作与外观"));
        ToolTipService.SetToolTip(RailCropButton, Tr("裁剪"));
        ToolTipService.SetToolTip(RailWbButton, Tr("白平衡灰点取样"));
        ToolTipService.SetToolTip(RailAutoToneButton, Tr("自动影调"));
        ToolTipService.SetToolTip(RailMasksButton, Tr("局部蒙版"));
        ToolTipService.SetToolTip(RailOneToOneButton, Tr("1:1 检查"));
        ToolTipService.SetToolTip(RailBrushButton, Tr("局部画笔"));
        ToolTipService.SetToolTip(FilterMenuButton, Tr("筛选与选择操作"));
        ToolTipService.SetToolTip(BrowserPickButton, Tr("标记当前照片"));
        ToolTipService.SetToolTip(FilmPickButton, Tr("标记当前照片"));
        ToolTipService.SetToolTip(BrowserSyncButton, Tr("同步调整"));
        ToolTipService.SetToolTip(FilmSyncButton, Tr("同步调整"));
        ToolTipService.SetToolTip(StatusClippingButton, Tr("高光/暗部溢出警示 (J)"));
        ToolTipService.SetToolTip(StatusEdrButton, Tr("切换 HDR 扩展动态范围显示"));
        ToolTipService.SetToolTip(StatusColorRed, Tr("红色标签 (6)"));
        ToolTipService.SetToolTip(StatusColorYellow, Tr("黄色标签 (7)"));
        ToolTipService.SetToolTip(StatusColorGreen, Tr("绿色标签 (8)"));
        ToolTipService.SetToolTip(StatusColorBlue, Tr("蓝色标签 (9)"));
        ToolTipService.SetToolTip(StatusColorPurple, Tr("紫色标签"));

        _topMenuSig = string.Empty;
        RebuildTopMenuBar();
        RebuildZoomFlyout();
        RebuildLanguageFlyout();
        RebuildFilterFlyout();
        RebuildMoreFlyout();
        RefreshBrowser();
        RefreshPresentation();
    }

    private string _topMenuSig = string.Empty;

    private void RebuildTopMenuBar()
    {
        bool ready = HasPhoto && !_workspace.CropMode;
        bool busy = _exportRunning || _fusionRunning;
        bool inMasks = IsMaskUiActive;
        string sig = string.Join("|",
            LocalizationService.Shared.Choice, HasPhoto, _workspace.CropMode, _workspace.History.CanUndo, _workspace.History.CanRedo,
            _workspace.CopiedParams != null, _workspace.SelectedPhotoIds.Count, _workspace.Items.Count,
            _workspace.CurrentItem?.IsVirtualCopy == true, busy, _cancelRequested,
            _workspace.Preferences.AutoSyncXmp, _workspace.Mode, _workspace.Preferences.BrowserVisible,
            _workspace.Preferences.InspectorVisible, Inspector.ActiveCategory, inMasks, _workspace.OneToOne, _workspace.FullResPreview,
            _workspace.DisplayMode, _workspace.CompareSubMode, _workspace.ShowBefore, _workspace.SplitComparison,
            _workspace.ShowClippingWarning, _workspace.SoftProofEnabled, _workspace.UprightGuideMode,
            _workspace.EdrEnabled, _workspace.RetouchActive, _workspace.PointColorPicker, _workspace.WhiteBalancePicker,
            _workspace.SelectedMaskId.HasValue, _workspace.ShowMaskOverlay, _workspace.CurrentItem?.Rejected == true);
        if (sig == _topMenuSig) return;
        _topMenuSig = sig;

        MenuFile.Title = Tr("文件");
        MenuEdit.Title = Tr("编辑");
        MenuView.Title = Tr("视图");
        MenuAi.Title = "AI";

        MenuFlyoutItem Item(string text, bool enabled, Action onClick, string? shortcut = null)
        {
            var mi = new MenuFlyoutItem
            {
                Text = shortcut is null ? Tr(text) : $"{Tr(text)} ({shortcut})",
                IsEnabled = enabled
            };
            mi.Click += (_, _) => onClick();
            return mi;
        }
        ToggleMenuFlyoutItem TItem(string text, bool enabled, bool isChecked, Action onClick, string? shortcut = null)
        {
            var mi = new ToggleMenuFlyoutItem
            {
                Text = shortcut is null ? Tr(text) : $"{Tr(text)} ({shortcut})",
                IsEnabled = enabled,
                IsChecked = isChecked
            };
            mi.Click += (_, _) => onClick();
            return mi;
        }

        // 文件 (File) — matching WorkspaceCommands.swift
        MenuFile.Items.Clear();
        MenuFile.Items.Add(Item("打开文件夹…", !busy, () => OpenFolderClick(this, new RoutedEventArgs()), "Ctrl+O"));
        MenuFile.Items.Add(Item("打开照片…", !busy, () => OpenPhotosClick(this, new RoutedEventArgs()), "Ctrl+Shift+O"));
        MenuFile.Items.Add(new MenuFlyoutSeparator());
        MenuFile.Items.Add(Item("导出当前照片…", ready && !busy, () => ExportClick(this, new RoutedEventArgs()), "Ctrl+E"));
        MenuFile.Items.Add(Item("批量导出…", _workspace.Items.Count > 0 && !busy && !_workspace.CropMode, () => BatchExportClick(this, new RoutedEventArgs())));
        MenuFile.Items.Add(Item("取消当前处理", busy && !_cancelRequested, () => CancelJobClick(this, new RoutedEventArgs())));
        MenuFile.Items.Add(Item("多重曝光与全景合成…", !_fusionRunning && !_workspace.CropMode, () => FusionClick(this, new RoutedEventArgs()), "Ctrl+Shift+M"));
        MenuFile.Items.Add(new MenuFlyoutSeparator());
        MenuFile.Items.Add(Item("创建虚拟副本", HasPhoto && !_workspace.CropMode, () => VirtualCopyClick(this, new RoutedEventArgs()), "Ctrl+'"));
        MenuFile.Items.Add(Item("删除虚拟副本", _workspace.CurrentItem?.IsVirtualCopy == true && !_workspace.CropMode, () => DeleteVirtualCopyClick(this, new RoutedEventArgs())));
        MenuFile.Items.Add(Item("导出当前 XMP 旁档", HasPhoto, ExportCurrentXmp));
        MenuFile.Items.Add(Item("从 XMP 旁档读取", ready, ImportCurrentXmp));
        MenuFile.Items.Add(Item("批量导出 XMP 旁档", _workspace.Items.Count > 0 && !busy, ExportFolderXmp));
        MenuFile.Items.Add(TItem("自动写入 XMP 旁档", true, _workspace.Preferences.AutoSyncXmp, () =>
        {
            _workspace.Preferences.AutoSyncXmp = !_workspace.Preferences.AutoSyncXmp;
            _workspace.Preferences.Save();
            RefreshControls();
        }));
        MenuFile.Items.Add(new MenuFlyoutSeparator());
        MenuFile.Items.Add(Item("偏好设置…", true, () => SettingsClick(this, new RoutedEventArgs())));

        // 编辑 (Edit)
        MenuEdit.Items.Clear();
        MenuEdit.Items.Add(Item("撤销", HasPhoto && _workspace.History.CanUndo && !_workspace.CropMode, () => StepHistory(redo: false), "Ctrl+Z"));
        MenuEdit.Items.Add(Item("重做", HasPhoto && _workspace.History.CanRedo && !_workspace.CropMode, () => StepHistory(redo: true), "Ctrl+Shift+Z"));
        MenuEdit.Items.Add(new MenuFlyoutSeparator());
        MenuEdit.Items.Add(Item("裁剪", HasPhoto, ToggleCrop, "R"));
        MenuEdit.Items.Add(TItem("前后对比", ready, _workspace.ShowBefore, ToggleBefore, "B"));
        MenuEdit.Items.Add(TItem("同几何分割对比", ready, _workspace.SplitComparison, () => SplitClick(this, new RoutedEventArgs()), "Ctrl+Alt+B"));
        MenuEdit.Items.Add(Item("复制调整", ready, () => CopyClick(this, new RoutedEventArgs()), "Ctrl+Shift+C"));
        MenuEdit.Items.Add(Item("粘贴调整", ready && _workspace.CopiedParams != null, () => PasteClick(this, new RoutedEventArgs()), "Ctrl+V"));
        MenuEdit.Items.Add(Item("同步调整…", ready && (_workspace.SelectedPhotoIds.Count > 1 || (_workspace.CopiedParams != null && _workspace.SelectedPhotoIds.Count >= 1)), () => SyncClick(this, new RoutedEventArgs()), "Ctrl+Shift+V"));
        MenuEdit.Items.Add(Item("命名快照…", ready, () => SnapshotsClick(this, new RoutedEventArgs()), "Ctrl+Shift+S"));
        MenuEdit.Items.Add(new MenuFlyoutSeparator());
        MenuEdit.Items.Add(TItem("白平衡灰点取样", ready, _workspace.WhiteBalancePicker, () => RailWbClick(this, new RoutedEventArgs())));
        MenuEdit.Items.Add(Item("自动影调", ready, () => ApplyAutoTone("")));
        MenuEdit.Items.Add(Item("局部蒙版", ready, () => RailMasksClick(this, new RoutedEventArgs())));
        MenuEdit.Items.Add(Item("局部画笔", ready, () => RailBrushClick(this, new RoutedEventArgs())));
        MenuEdit.Items.Add(TItem("显示或隐藏当前蒙版", inMasks && _workspace.SelectedMaskId.HasValue, inMasks && _workspace.ShowMaskOverlay, ToggleMaskOverlay));
        MenuEdit.Items.Add(TItem("污点修复画笔", ready, _workspace.RetouchActive, ToggleRetouchTool));
        MenuEdit.Items.Add(TItem("点颜色取样", ready, _workspace.PointColorPicker, TogglePointColorTool));
        MenuEdit.Items.Add(TItem("淘汰 / 取消淘汰", HasPhoto && !_workspace.CropMode, _workspace.CurrentItem?.Rejected == true, () => RejectToggleClick(this, new RoutedEventArgs()), "X"));
        MenuEdit.Items.Add(new MenuFlyoutSeparator());
        var langSub = new MenuFlyoutSubItem { Text = Tr("界面语言") };
        foreach (var (lbl, code) in new[] { ("跟随系统", "system"), ("简体中文", "zh-Hans"), ("English", "en") })
        {
            string c = code;
            langSub.Items.Add(TItem(lbl, true, LocalizationService.Shared.Choice == c, () =>
            {
                _workspace.Preferences.Language = c;
                _workspace.Preferences.Save();
                LocalizationService.Shared.SelectLanguage(c);
            }));
        }
        MenuEdit.Items.Add(langSub);

        // 视图 (View)
        MenuView.Items.Clear();
        MenuView.Items.Add(TItem("A · 沉浸编辑", true, _workspace.Mode == WorkspaceMode.Immersive, () => SetWorkspaceMode(WorkspaceMode.Immersive)));
        MenuView.Items.Add(TItem("B · 连续选片", true, _workspace.Mode == WorkspaceMode.Filmstrip, () => SetWorkspaceMode(WorkspaceMode.Filmstrip)));
        MenuView.Items.Add(TItem("显示或隐藏照片浏览器", true, _workspace.Preferences.BrowserVisible, () => BrowserToggleClick(this, new RoutedEventArgs()), "Ctrl+Alt+1"));
        MenuView.Items.Add(TItem("显示或隐藏调整面板", true, _workspace.Preferences.InspectorVisible, () => InspectorToggleClick(this, new RoutedEventArgs()), "Ctrl+Alt+2"));
        MenuView.Items.Add(new MenuFlyoutSeparator());
        MenuView.Items.Add(TItem("适合窗口", ready, _workspace.ViewMode == CanvasViewMode.Fit && !_workspace.OneToOne, FitWindowView, "Ctrl+0"));
        MenuView.Items.Add(TItem("1:1 检查", ready, _workspace.OneToOne, () => RailOneToOneClick(this, new RoutedEventArgs()), "Ctrl+1"));
        MenuView.Items.Add(TItem("全像素预览", ready, _workspace.FullResPreview, () => FullResToggleClick(this, new RoutedEventArgs()), "Ctrl+Shift+1"));
        MenuView.Items.Add(new MenuFlyoutSeparator());
        MenuView.Items.Add(TItem("单张视图", true, _workspace.DisplayMode == CanvasDisplayMode.Single, () => SwitchDisplay(CanvasDisplayMode.Single)));
        MenuView.Items.Add(TItem("网格看片视图", _workspace.Items.Count > 0, _workspace.DisplayMode == CanvasDisplayMode.Grid, () => ToggleDisplay(CanvasDisplayMode.Grid), "G"));
        MenuView.Items.Add(TItem("双图同步对比", HasPhoto, _workspace.DisplayMode == CanvasDisplayMode.Compare && _workspace.CompareSubMode == CompareSubMode.SideBySide, () => Compare(CompareSubMode.SideBySide), "C"));
        MenuView.Items.Add(TItem("多图同屏选片", _workspace.Items.Count > 0, _workspace.DisplayMode == CanvasDisplayMode.Compare && _workspace.CompareSubMode == CompareSubMode.Survey, () => Compare(CompareSubMode.Survey), "N"));
        MenuView.Items.Add(TItem("参考锁定视图", HasPhoto, _workspace.DisplayMode == CanvasDisplayMode.Reference, () => ToggleDisplay(CanvasDisplayMode.Reference), "Shift+R"));
        MenuView.Items.Add(TItem("高光/暗部溢出警示", ready, _workspace.ShowClippingWarning, () => ClippingToggleClick(this, new RoutedEventArgs()), "J"));
        MenuView.Items.Add(TItem("软打样", ready, _workspace.SoftProofEnabled, () => SoftProofToggleClick(this, new RoutedEventArgs()), "Shift+S"));
        MenuView.Items.Add(TItem("参考线透视校正", ready, _workspace.UprightGuideMode, () =>
        {
            _workspace.Preferences.InspectorVisible = true;
            Inspector.SelectCategory(InspectorCategory.Geometry);
            ResizePanes();
            SetUprightGuideMode(!_workspace.UprightGuideMode);
        }));
        MenuView.Items.Add(TItem("切换 EDR 动态范围", true, _workspace.EdrEnabled, () => EdrToggleClick(this, new RoutedEventArgs())));

        // AI
        MenuAi.Items.Clear();
        MenuAi.Items.Add(Item("端侧原生 AI 工作台…", !_workspace.CropMode, () => OpenNativeAiWorkbench(0)));
        MenuAi.Items.Add(Item("参考图智能对色…", ready, () => OpenNativeAiWorkbench(1)));
        MenuAi.Items.Add(Item("智能挑片分析…", _workspace.Items.Count > 0 && !_workspace.CropMode, () => OpenNativeAiWorkbench(2)));
        MenuAi.Items.Add(Item("端侧 AI 模型中心…", true, () => OpenNativeAiWorkbench(3)));
    }

    private void FitWindowView()
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.OneToOne = false;
        _workspace.ViewMode = CanvasViewMode.Fit;
        CanvasView.ResetZoomPan();
        ResizePanes();
        RefreshControls();
    }

    private void CancelJobClick(object sender, RoutedEventArgs e)
    {
        if (_exportRunning || _fusionRunning)
        {
            _cancelRequested = true;
            StatusText.Text = Tr("正在取消当前处理…");
            RefreshControls();
        }
    }

    private void ToggleMaskOverlay()
    {
        if (!IsMaskUiActive || !_workspace.SelectedMaskId.HasValue) return;
        _workspace.ShowMaskOverlay = !_workspace.ShowMaskOverlay;
        RefreshControls();
        QueueRender();
    }

    private void ToggleRetouchTool()
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.Preferences.InspectorVisible = true;
        Inspector.SelectCategory(InspectorCategory.Detail);
        _workspace.RetouchActive = !_workspace.RetouchActive;
        if (_workspace.RetouchActive)
        {
            _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
            _workspace.LocalPointColorMaskId = null;
        }
        ResizePanes();
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void TogglePointColorTool()
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.Preferences.InspectorVisible = true;
        Inspector.SelectCategory(InspectorCategory.Color);
        _workspace.LocalPointColorMaskId = null;
        _workspace.PointColorPicker = !_workspace.PointColorPicker;
        if (_workspace.PointColorPicker)
        {
            _workspace.WhiteBalancePicker = _workspace.RetouchActive = false;
            Inspector.IsPickingFocus = false;
            SwitchDisplay(CanvasDisplayMode.Single);
        }
        ResizePanes();
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void ExportFolderXmp()
    {
        if (_workspace.Items.Count == 0) return;
        int okCount = 0;
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var item in _workspace.Items)
        {
            if (item.IsVirtualCopy || !seen.Add(item.FilePath)) continue;
            EditParams p = item.Id == _workspace.CurrentItem?.Id
                ? _workspace.Params.Clone()
                : SidecarStore.Load(item.FilePath).Sidecar.Params;
            if (XmpSidecar.Write(item.FilePath, new XmpMetadata
            {
                Rating = item.Rating,
                Picked = item.Picked,
                Rejected = item.Rejected,
                ColorLabel = item.ColorLabel,
                Keywords = new List<string>(item.Keywords),
                Params = p
            }, out _))
            {
                okCount++;
            }
        }
        StatusText.Text = $"{Tr("已批量导出 XMP 旁档")} · {okCount}/{seen.Count}";
    }

    private async void SaveCurrentAsPresetAsync()
    {
        if (!HasPhoto || _workspace.CropMode) return;
        var name = await StudioDialogs.ShowTextPromptAsync(StudioRoot.XamlRoot, "保存当前调整为预设", "输入预设名称", "", "保存");
        if (_closed || string.IsNullOrWhiteSpace(name)) return;
        var loaded = PresetStore.Load();
        var list = loaded.Presets.ToList();
        list.Add(new Preset { Name = name, Params = _workspace.Params.Clone(), Builtin = false });
        if (PresetStore.Save(list, out var err))
            StatusText.Text = $"{Tr("已保存预设")} · {name}";
        else
            StatusText.Text = $"{Tr("保存预设失败")} · {err}";
    }

    private void BrowserToggleClick(object sender, RoutedEventArgs e)
    {
        var prefs = _workspace.Preferences;
        prefs.BrowserVisible = !prefs.BrowserVisible;
        prefs.Save();
        ResizePanes();
        RefreshControls();
    }

    private void InspectorToggleClick(object sender, RoutedEventArgs e)
    {
        var prefs = _workspace.Preferences;
        prefs.InspectorVisible = !prefs.InspectorVisible;
        prefs.Save();
        if (!prefs.InspectorVisible)
        {
            _workspace.ClearTransientMaskModes();
            _activeMaskDraft = null;
        }
        ResizePanes();
        RefreshControls();
        RefreshCanvasOverlay();
        QueueRender();
    }

    private void ModeAClick(object sender, RoutedEventArgs e) => SetWorkspaceMode(WorkspaceMode.Immersive);
    private void ModeBClick(object sender, RoutedEventArgs e) => SetWorkspaceMode(WorkspaceMode.Filmstrip);

    private void SetWorkspaceMode(WorkspaceMode mode)
    {
        if (_workspace.Mode == mode) return;
        _workspace.Mode = mode;
        _workspace.Preferences.WorkspaceMode = mode == WorkspaceMode.Filmstrip ? "filmstrip" : "immersive";
        _workspace.Preferences.Save();
        ResizePanes();
        RefreshBrowser();
        RefreshControls();
    }

    private void PrevPhotoClick(object sender, RoutedEventArgs e) => StepVisiblePhoto(-1);
    private void NextPhotoClick(object sender, RoutedEventArgs e) => StepVisiblePhoto(1);

    private void StepVisiblePhoto(int delta)
    {
        var visible = _workspace.VisibleIndices;
        if (visible.Count == 0) return;
        int pos = -1;
        for (int i = 0; i < visible.Count; i++)
        {
            if (visible[i] == _workspace.CurrentIndex) { pos = i; break; }
        }
        int nextPos = pos < 0 ? 0 : Math.Clamp(pos + delta, 0, visible.Count - 1);
        if (visible[nextPos] != _workspace.CurrentIndex)
        {
            SelectPhoto(visible[nextPos]);
            RefreshBrowser();
        }
    }

    private void RailCropClick(object sender, RoutedEventArgs e) => ToggleCrop();

    private void RailWbClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.WhiteBalancePicker = !_workspace.WhiteBalancePicker;
        if (_workspace.WhiteBalancePicker)
        {
            _workspace.PointColorPicker = false;
            Inspector.IsPickingFocus = false;
            SwitchDisplay(CanvasDisplayMode.Single);
        }
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void RailAutoToneClick(object sender, RoutedEventArgs e) => ApplyAutoTone("");

    private void RailMasksClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.Preferences.InspectorVisible = true;
        _workspace.Category = InspectorCategory.Masks;
        Inspector.SelectCategory(InspectorCategory.Masks);
        ResizePanes();
        RefreshControls();
        RefreshCanvasOverlay();
        QueueRender();
    }

    private void RailOneToOneClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.OneToOne = !_workspace.OneToOne;
        if (_workspace.OneToOne) _workspace.FullResPreview = true;
        RefreshControls();
        QueueRender();
    }

    private void RailBrushClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.Preferences.InspectorVisible = true;
        Inspector.SelectCategory(InspectorCategory.Masks);
        _workspace.WhiteBalancePicker = _workspace.PointColorPicker = _workspace.RetouchActive = false;
        _workspace.ShowBefore = _workspace.SplitComparison = false;
        _workspace.MaskDrawingKind = null;
        if (!_workspace.SelectedMaskId.HasValue || !_workspace.Params.Masks.Any(m => m.Id == _workspace.SelectedMaskId.Value))
        {
            if (_workspace.Params.Masks.FirstOrDefault() is { } existing)
                _workspace.SelectedMaskId = existing.Id;
            else
            {
                var created = new Mask { Name = MaskKind.Brush.Label(), Kind = MaskKind.Brush, GradientVersion = 1 };
                _workspace.SelectedMaskId = created.Id;
                Edit(p => p.Masks.Add(created), commit: true);
            }
        }
        _workspace.MaskTool = _workspace.MaskTool == MaskTool.Position ? MaskTool.Paint : MaskTool.Position;
        if (_workspace.MaskTool != MaskTool.Position) _workspace.ShowMaskOverlay = true;
        ResizePanes();
        RefreshControls();
        RefreshCanvasOverlay();
        QueueRender();
    }

    private void RateStarClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        if (sender is FrameworkElement fe && int.TryParse(fe.Tag?.ToString(), out int stars))
        {
            UpdatePhotoMarks(photo => photo.Rating = photo.Rating == stars ? 0 : stars);
        }
    }

    private void PickToggleClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        UpdatePhotoMarks(photo => { photo.Picked = !photo.Picked; photo.Rejected = false; });
    }

    private void RejectToggleClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        UpdatePhotoMarks(photo => { photo.Rejected = !photo.Rejected; if (photo.Rejected) photo.Picked = false; });
    }

    private void ColorLabelClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        if (sender is FrameworkElement fe && Enum.TryParse<ColorLabel>(fe.Tag?.ToString(), out var lbl))
            UpdatePhotoMarks(photo => photo.ColorLabel = photo.ColorLabel == lbl ? ColorLabel.None : lbl);
    }

    private void ClippingToggleClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.ShowClippingWarning = !_workspace.ShowClippingWarning;
        RefreshControls();
        QueueRender();
    }

    private void EdrToggleClick(object sender, RoutedEventArgs e)
    {
        _workspace.Preferences.EdrEnabled = _workspace.EdrEnabled = !_workspace.EdrEnabled;
        _workspace.Preferences.Save();
        UpdateDisplayStatus();
        RefreshControls();
        QueueRender();
    }

    private void RebuildZoomFlyout()
    {
        ZoomFlyout.Items.Clear();
        void AddOpt(string title, bool checkedState, Action onClick)
        {
            var mi = new ToggleMenuFlyoutItem { Text = Tr(title), IsChecked = checkedState, IsEnabled = HasPhoto && !_workspace.CropMode };
            mi.Click += (_, _) => onClick();
            ZoomFlyout.Items.Add(mi);
        }
        AddOpt("适合窗口", _workspace.ViewMode == CanvasViewMode.Fit && !_workspace.OneToOne, () =>
        {
            _workspace.OneToOne = false;
            _workspace.ViewMode = CanvasViewMode.Fit;
            ResizePanes();
            RefreshControls();
        });
        AddOpt("铺满窗口", _workspace.ViewMode == CanvasViewMode.Fill && !_workspace.OneToOne, () =>
        {
            _workspace.OneToOne = false;
            _workspace.ViewMode = CanvasViewMode.Fill;
            ResizePanes();
            RefreshControls();
        });
        AddOpt("跟随布局", _workspace.ViewMode == CanvasViewMode.Automatic && !_workspace.OneToOne, () =>
        {
            _workspace.OneToOne = false;
            _workspace.ViewMode = CanvasViewMode.Automatic;
            ResizePanes();
            RefreshControls();
        });
        ZoomFlyout.Items.Add(new MenuFlyoutSeparator());
        AddOpt("1:1 检查", _workspace.OneToOne, () => RailOneToOneClick(this, new RoutedEventArgs()));
        AddOpt("全像素预览", _workspace.FullResPreview, () =>
        {
            _workspace.FullResPreview = !_workspace.FullResPreview;
            QueueRender();
            RefreshControls();
        });
    }

    private void RebuildLanguageFlyout()
    {
        LanguageFlyout.Items.Clear();
        foreach (var (label, code) in new[] { ("跟随系统", "system"), ("简体中文", "zh-Hans"), ("English", "en") })
        {
            var item = new ToggleMenuFlyoutItem
            {
                Text = Tr(label),
                IsChecked = LocalizationService.Shared.Choice == code
            };
            string c = code;
            item.Click += (_, _) =>
            {
                _workspace.Preferences.Language = c;
                _workspace.Preferences.Save();
                LocalizationService.Shared.SelectLanguage(c);
            };
            LanguageFlyout.Items.Add(item);
        }
    }

    private void RebuildFilterFlyout()
    {
        FilterFlyout.Items.Clear();
        for (int stars = 0; stars <= 5; stars++)
        {
            int s = stars;
            var mi = new ToggleMenuFlyoutItem
            {
                Text = s == 0 ? Tr("所有评分") : new string('★', s) + "+",
                IsChecked = _workspace.FilterRating == s
            };
            mi.Click += (_, _) =>
            {
                _workspace.FilterRating = s;
                RefreshBrowser();
                RefreshDisplayMode();
            };
            FilterFlyout.Items.Add(mi);
        }
        FilterFlyout.Items.Add(new MenuFlyoutSeparator());

        var pickedOnly = new ToggleMenuFlyoutItem { Text = Tr("仅已标记"), IsChecked = _workspace.FilterPicked };
        pickedOnly.Click += (_, _) => { _workspace.FilterPicked = !_workspace.FilterPicked; RefreshBrowser(); RefreshDisplayMode(); };
        FilterFlyout.Items.Add(pickedOnly);

        var hideRej = new ToggleMenuFlyoutItem { Text = Tr("隐藏已淘汰"), IsChecked = _workspace.HideRejected };
        hideRej.Click += (_, _) => { _workspace.HideRejected = !_workspace.HideRejected; RefreshBrowser(); RefreshDisplayMode(); };
        FilterFlyout.Items.Add(hideRej);

        var includeSub = new ToggleMenuFlyoutItem { Text = Tr("包含子文件夹"), IsChecked = _workspace.IncludeSubfolders };
        includeSub.Click += (_, _) =>
        {
            _workspace.IncludeSubfolders = !_workspace.IncludeSubfolders;
            if (!string.IsNullOrEmpty(_workspace.FolderPath))
                LoadPhotos(Array.Empty<string>(), _workspace.FolderPath);
        };
        FilterFlyout.Items.Add(includeSub);

        var cameras = _workspace.Items.Select(p => p.CameraModel).Where(s => !string.IsNullOrWhiteSpace(s)).Distinct().Order().ToList();
        if (cameras.Count > 0)
        {
            var camSub = new MenuFlyoutSubItem { Text = Tr("按相机筛选") };
            var allCam = new ToggleMenuFlyoutItem { Text = Tr("全部相机"), IsChecked = string.IsNullOrEmpty(_workspace.FilterCamera) };
            allCam.Click += (_, _) => { _workspace.FilterCamera = null; RefreshBrowser(); RefreshDisplayMode(); };
            camSub.Items.Add(allCam);
            foreach (var cam in cameras)
            {
                string c = cam;
                var ci = new ToggleMenuFlyoutItem { Text = c, IsChecked = _workspace.FilterCamera == c };
                ci.Click += (_, _) => { _workspace.FilterCamera = c; RefreshBrowser(); RefreshDisplayMode(); };
                camSub.Items.Add(ci);
            }
            FilterFlyout.Items.Add(camSub);
        }

        var lenses = _workspace.Items.Select(p => p.LensModel).Where(s => !string.IsNullOrWhiteSpace(s)).Distinct().Order().ToList();
        if (lenses.Count > 0)
        {
            var lensSub = new MenuFlyoutSubItem { Text = Tr("按镜头筛选") };
            var allLens = new ToggleMenuFlyoutItem { Text = Tr("全部镜头"), IsChecked = string.IsNullOrEmpty(_workspace.FilterLens) };
            allLens.Click += (_, _) => { _workspace.FilterLens = null; RefreshBrowser(); RefreshDisplayMode(); };
            lensSub.Items.Add(allLens);
            foreach (var l in lenses)
            {
                string ln = l;
                var li = new ToggleMenuFlyoutItem { Text = ln, IsChecked = _workspace.FilterLens == ln };
                li.Click += (_, _) => { _workspace.FilterLens = ln; RefreshBrowser(); RefreshDisplayMode(); };
                lensSub.Items.Add(li);
            }
            FilterFlyout.Items.Add(lensSub);
        }

        var colorSub = new MenuFlyoutSubItem { Text = Tr("颜色标签") };
        var allColor = new ToggleMenuFlyoutItem { Text = Tr("所有颜色标签"), IsChecked = _workspace.FilterColorLabel == null };
        allColor.Click += (_, _) => { _workspace.FilterColorLabel = null; RefreshBrowser(); RefreshDisplayMode(); };
        colorSub.Items.Add(allColor);
        foreach (var lbl in new[] { ColorLabel.Red, ColorLabel.Yellow, ColorLabel.Green, ColorLabel.Blue, ColorLabel.Purple })
        {
            var captured = lbl;
            var ci = new ToggleMenuFlyoutItem { Text = Tr(captured.Label()), IsChecked = _workspace.FilterColorLabel == captured };
            ci.Click += (_, _) => { _workspace.FilterColorLabel = captured; RefreshBrowser(); RefreshDisplayMode(); };
            colorSub.Items.Add(ci);
        }
        FilterFlyout.Items.Add(colorSub);

        var cullSub = new MenuFlyoutSubItem { Text = Tr("智能挑片") };
        var openAiCull = new MenuFlyoutItem { Text = Tr("打开智能挑片工作台…"), IsEnabled = !_workspace.CropMode };
        openAiCull.Click += (_, _) => OpenNativeAiWorkbench(2);
        cullSub.Items.Add(openAiCull);
        cullSub.Items.Add(new MenuFlyoutSeparator());
        var cullLabels = new[] { ("全部照片", CullingFilter.All), ("推荐佳片", CullingFilter.BestShots), ("闭眼检测", CullingFilter.EyesClosed), ("模糊筛选", CullingFilter.Blurry), ("连拍精选", CullingFilter.Bursts) };
        foreach (var (text, cf) in cullLabels)
        {
            var capturedCf = cf;
            var fi = new ToggleMenuFlyoutItem { Text = Tr(text), IsChecked = _workspace.CullingFilter == capturedCf };
            fi.Click += (_, _) => { _workspace.CullingFilter = capturedCf; RefreshBrowser(); RefreshDisplayMode(); };
            cullSub.Items.Add(fi);
        }
        if (_workspace.CullMetrics.Count > 0)
        {
            cullSub.Items.Add(new MenuFlyoutSeparator());
            var pickBest = new MenuFlyoutItem { Text = Tr("一键精选最佳照片") };
            pickBest.Click += (_, _) =>
            {
                int n = 0;
                foreach (var it in _workspace.Items)
                {
                    if (_workspace.CullMetrics.TryGetValue(it.Id, out var m) && !m.EyesClosed && !m.IsBlurry && (m.OverallScore >= 60 || m.IsBurstBest))
                    {
                        it.Picked = true; it.Rejected = false; n++;
                        _workspace.SaveItemMetadataSidecar(it);
                    }
                }
                RefreshBrowser(); RefreshControls();
                StatusText.Text = $"{Tr("已一键精选")} {n} {Tr("张照片")}";
            };
            cullSub.Items.Add(pickBest);
            var rejBad = new MenuFlyoutItem { Text = Tr("一键淘汰闭眼/跑焦") };
            rejBad.Click += (_, _) =>
            {
                int n = 0;
                foreach (var it in _workspace.Items)
                {
                    if (_workspace.CullMetrics.TryGetValue(it.Id, out var m) && (m.EyesClosed || m.IsBlurry))
                    {
                        it.Rejected = true; it.Picked = false; n++;
                        _workspace.SaveItemMetadataSidecar(it);
                    }
                }
                RefreshBrowser(); RefreshControls();
                StatusText.Text = $"{Tr("已一键淘汰")} {n} {Tr("张照片")}";
            };
            cullSub.Items.Add(rejBad);
        }
        FilterFlyout.Items.Add(cullSub);

        if (_workspace.SimilarPhotoOrder != null)
        {
            var clearSim = new MenuFlyoutItem { Text = Tr("清除相似排序") };
            clearSim.Click += (_, _) => { _workspace.SimilarPhotoOrder = null; RefreshBrowser(); RefreshDisplayMode(); };
            FilterFlyout.Items.Add(clearSim);
        }

        FilterFlyout.Items.Add(new MenuFlyoutSeparator());
        var selectAll = new MenuFlyoutItem { Text = Tr("全选筛选结果") };
        selectAll.Click += (_, _) =>
        {
            foreach (int idx in _workspace.VisibleIndices)
                _workspace.SelectedPhotoIds.Add(_workspace.Items[idx].Id);
            RefreshBrowser();
            RefreshControls();
        };
        FilterFlyout.Items.Add(selectAll);

        var clearSel = new MenuFlyoutItem { Text = Tr("清除多选") };
        clearSel.Click += (_, _) =>
        {
            _workspace.SelectedPhotoIds.Clear();
            RefreshBrowser();
            RefreshControls();
        };
        FilterFlyout.Items.Add(clearSel);
    }

    private void RebuildMoreFlyout()
    {
        MoreFlyout.Items.Clear();
        MenuFlyoutItem Cmd(string text, bool enabled, Action onClick)
        {
            var mi = new MenuFlyoutItem { Text = Tr(text), IsEnabled = enabled };
            mi.Click += (_, _) => onClick();
            return mi;
        }
        ToggleMenuFlyoutItem Toggle(string text, bool enabled, bool checkedState, Action onClick)
        {
            var mi = new ToggleMenuFlyoutItem { Text = Tr(text), IsEnabled = enabled, IsChecked = checkedState };
            mi.Click += (_, _) => onClick();
            return mi;
        }

        // Exact 1:1 macOS WorkspaceHost.swift moreMenu structure
        MoreFlyout.Items.Add(Toggle("A · 沉浸编辑", true, _workspace.Mode == WorkspaceMode.Immersive, () => SetWorkspaceMode(WorkspaceMode.Immersive)));
        MoreFlyout.Items.Add(Toggle("B · 连续选片", true, _workspace.Mode == WorkspaceMode.Filmstrip, () => SetWorkspaceMode(WorkspaceMode.Filmstrip)));

        var widthsSub = new MenuFlyoutSubItem { Text = Tr("面板宽度") };
        foreach (double bw in new[] { 196.0, 212.0, 240.0, 260.0 })
        {
            double w = bw;
            var wi = new ToggleMenuFlyoutItem { Text = $"{Tr("照片列表")} {(int)w}", IsChecked = Math.Abs(_workspace.Preferences.BrowserWidth - w) < 1 };
            wi.Click += (_, _) => { _workspace.Preferences.BrowserWidth = w; _workspace.Preferences.Save(); ResizePanes(); };
            widthsSub.Items.Add(wi);
        }
        widthsSub.Items.Add(new MenuFlyoutSeparator());
        foreach (double iw in new[] { 248.0, 264.0, 304.0 })
        {
            double w = iw;
            var wi = new ToggleMenuFlyoutItem { Text = $"{Tr("调整面板")} {(int)w}", IsChecked = Math.Abs(_workspace.Preferences.InspectorWidth - w) < 1 };
            wi.Click += (_, _) => { _workspace.Preferences.InspectorWidth = w; _workspace.Preferences.Save(); ResizePanes(); };
            widthsSub.Items.Add(wi);
        }
        MoreFlyout.Items.Add(widthsSub);
        MoreFlyout.Items.Add(new MenuFlyoutSeparator());

        bool ready = HasPhoto && !_workspace.CropMode;
        bool busy = _exportRunning || _fusionRunning;

        MoreFlyout.Items.Add(Cmd("浏览预设…", ready, async () =>
            await StudioDialogs.ShowPresetsDialogAsync(StudioRoot.XamlRoot, Hwnd, _engine, _image, HasPhoto, _workspace.Params, Commit)));
        MoreFlyout.Items.Add(Cmd("照片信息…", _workspace.CurrentItem != null, async () =>
        {
            if (_workspace.CurrentItem is { } photo)
            {
                await StudioDialogs.ShowPhotoInfoDialogAsync(
                    StudioRoot.XamlRoot, photo, _imageInfo, _renderedWidth, _renderedHeight,
                    _isHdr && _workspace.EdrEnabled,
                    kw => { photo.Keywords = kw; _workspace.SaveCurrentSidecar(); RefreshBrowser(); ReportSaveFailure(); });
            }
        }));

        // Direct Presets submenu (matching WorkspaceHost.swift lines 791-797)
        var presetsSub = new MenuFlyoutSubItem { Text = Tr("预设") };
        foreach (var preset in PresetStore.Load().Presets)
        {
            var captured = preset;
            var pi = new MenuFlyoutItem { Text = captured.Builtin ? Tr(captured.Name) : captured.Name, IsEnabled = ready };
            pi.Click += (_, _) => Commit(captured.Params);
            presetsSub.Items.Add(pi);
        }
        presetsSub.Items.Add(new MenuFlyoutSeparator());
        presetsSub.Items.Add(Cmd("保存当前调整为预设…", ready, SaveCurrentAsPresetAsync));
        MoreFlyout.Items.Add(presetsSub);

        MoreFlyout.Items.Add(Cmd("命名快照…", ready, () => SnapshotsClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("同步调整…", ready && (_workspace.SelectedPhotoIds.Count > 1 || (_workspace.CopiedParams != null && _workspace.SelectedPhotoIds.Count >= 1)), () => SyncClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("批量导出…", _workspace.Items.Count > 0 && !busy && !_workspace.CropMode, () => BatchExportClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("多重曝光与全景合成…", !_fusionRunning && !_workspace.CropMode, () => FusionClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("同几何分割对比", ready, _workspace.SplitComparison, () => SplitClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("参考线透视校正", ready, _workspace.UprightGuideMode, () =>
        {
            _workspace.Preferences.InspectorVisible = true;
            Inspector.SelectCategory(InspectorCategory.Geometry);
            ResizePanes();
            SetUprightGuideMode(!_workspace.UprightGuideMode);
        }));
        MoreFlyout.Items.Add(Cmd("局部画笔", ready, () => RailBrushClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("显示或隐藏当前蒙版", IsMaskUiActive && _workspace.SelectedMaskId.HasValue, IsMaskUiActive && _workspace.ShowMaskOverlay, ToggleMaskOverlay));
        MoreFlyout.Items.Add(Toggle("污点修复画笔", ready, _workspace.RetouchActive, ToggleRetouchTool));
        MoreFlyout.Items.Add(Toggle("点颜色取样", ready, _workspace.PointColorPicker, TogglePointColorTool));
        MoreFlyout.Items.Add(Toggle("高光/暗部溢出警示 (J)", ready, _workspace.ShowClippingWarning, () => ClippingToggleClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("软打样 (Shift+S)", ready, _workspace.SoftProofEnabled, () => SoftProofToggleClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("网格看片视图 (G)", _workspace.Items.Count > 0, () => ToggleDisplay(CanvasDisplayMode.Grid)));
        MoreFlyout.Items.Add(Cmd("双图同步对比 (C)", HasPhoto, () => Compare(CompareSubMode.SideBySide)));
        MoreFlyout.Items.Add(Toggle("多图同屏选片 (N)", _workspace.Items.Count > 0, _workspace.DisplayMode == CanvasDisplayMode.Compare && _workspace.CompareSubMode == CompareSubMode.Survey, () => Compare(CompareSubMode.Survey)));
        MoreFlyout.Items.Add(Cmd("参考锁定视图 (Shift+R)", HasPhoto, () => ToggleDisplay(CanvasDisplayMode.Reference)));
        MoreFlyout.Items.Add(Cmd("创建虚拟副本", HasPhoto && !_workspace.CropMode, () => VirtualCopyClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("删除虚拟副本", _workspace.CurrentItem?.IsVirtualCopy == true && !_workspace.CropMode, () => DeleteVirtualCopyClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("导出当前 XMP 旁档", HasPhoto, ExportCurrentXmp));
        MoreFlyout.Items.Add(Cmd("从 XMP 旁档读取", ready, ImportCurrentXmp));
        MoreFlyout.Items.Add(Cmd("批量导出 XMP 旁档", _workspace.Items.Count > 0 && !busy, ExportFolderXmp));
        MoreFlyout.Items.Add(Toggle("自动写入 XMP 旁档", true, _workspace.Preferences.AutoSyncXmp, () =>
        {
            _workspace.Preferences.AutoSyncXmp = !_workspace.Preferences.AutoSyncXmp;
            _workspace.Preferences.Save();
            RefreshControls();
        }));
        MoreFlyout.Items.Add(Cmd("取消当前处理", busy && !_cancelRequested, () => CancelJobClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("切换 EDR 动态范围", true, _workspace.EdrEnabled, () => EdrToggleClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("复制调整", ready, () => CopyClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Cmd("粘贴调整", ready && _workspace.CopiedParams != null, () => PasteClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(Toggle("全像素预览", ready, _workspace.FullResPreview, () => FullResToggleClick(this, new RoutedEventArgs())));
        MoreFlyout.Items.Add(new MenuFlyoutSeparator());

        MoreFlyout.Items.Add(Cmd("端侧原生 AI 工作台…", !_workspace.CropMode, () => OpenNativeAiWorkbench(0)));
        MoreFlyout.Items.Add(Cmd("参考图智能对色…", ready, () => OpenNativeAiWorkbench(1)));
        MoreFlyout.Items.Add(Cmd("智能挑片分析", _workspace.Items.Count > 0, () => OpenNativeAiWorkbench(2)));
        MoreFlyout.Items.Add(Cmd("端侧 AI 模型中心…", true, () => OpenNativeAiWorkbench(3)));
        MoreFlyout.Items.Add(new MenuFlyoutSeparator());

        var appSub = new MenuFlyoutSubItem { Text = Tr("外观") };
        foreach (var (name, val) in new[] { ("跟随系统", "system"), ("浅色", "light"), ("深色", "dark") })
        {
            string v = val;
            var ai = new ToggleMenuFlyoutItem { Text = Tr(name), IsChecked = _workspace.Preferences.Appearance == v };
            ai.Click += (_, _) =>
            {
                _workspace.Preferences.Appearance = v;
                _workspace.Preferences.Save();
                _theme.ApplyAppearance(v);
            };
            appSub.Items.Add(ai);
        }
        MoreFlyout.Items.Add(appSub);

        var langSub = new MenuFlyoutSubItem { Text = Tr("语言") };
        foreach (var (name, val) in new[] { ("跟随系统", "system"), ("简体中文", "zh-Hans"), ("English", "en") })
        {
            string v = val;
            var li = new ToggleMenuFlyoutItem { Text = Tr(name), IsChecked = LocalizationService.Shared.Choice == v };
            li.Click += (_, _) =>
            {
                _workspace.Preferences.Language = v;
                _workspace.Preferences.Save();
                LocalizationService.Shared.SelectLanguage(v);
            };
            langSub.Items.Add(li);
        }
        MoreFlyout.Items.Add(langSub);

        MoreFlyout.Items.Add(Cmd("检查更新…", true, async () => await StudioDialogs.ShowUpdateDialogAsync(StudioRoot.XamlRoot)));
        MoreFlyout.Items.Add(Cmd("偏好设置…", true, () => SettingsClick(this, new RoutedEventArgs())));
    }

    private void PhotoItemRightTapped(object sender, RightTappedRoutedEventArgs e)
    {
        if (sender is not FrameworkElement fe || fe.DataContext is not BrowserRow row) return;
        if (row.Index < 0 || row.Index >= _workspace.Items.Count) return;
        var item = _workspace.Items[row.Index];
        var flyout = new MenuFlyout();

        var pickItem = new ToggleMenuFlyoutItem { Text = Tr("标记"), IsChecked = item.Picked };
        pickItem.Click += (_, _) => { item.Picked = !item.Picked; item.Rejected = false; _workspace.SaveItemMetadataSidecar(item); RefreshBrowser(); RefreshControls(); };
        flyout.Items.Add(pickItem);

        var rejItem = new ToggleMenuFlyoutItem { Text = Tr("淘汰"), IsChecked = item.Rejected };
        rejItem.Click += (_, _) => { item.Rejected = !item.Rejected; item.Picked = false; _workspace.SaveItemMetadataSidecar(item); RefreshBrowser(); RefreshControls(); };
        flyout.Items.Add(rejItem);

        var colorSub = new MenuFlyoutSubItem { Text = Tr("颜色标签") };
        foreach (ColorLabel lbl in Enum.GetValues<ColorLabel>())
        {
            var captured = lbl;
            var ci = new ToggleMenuFlyoutItem { Text = Tr(lbl.Label()), IsChecked = item.ColorLabel == lbl };
            ci.Click += (_, _) => { item.ColorLabel = captured; _workspace.SaveItemMetadataSidecar(item); RefreshBrowser(); RefreshControls(); };
            colorSub.Items.Add(ci);
        }
        flyout.Items.Add(colorSub);
        flyout.Items.Add(new MenuFlyoutSeparator());

        var cmpPrimary = new MenuFlyoutItem { Text = Tr("设为双图对比基准") };
        cmpPrimary.Click += (_, _) =>
        {
            _workspace.ComparePrimaryId = item.Id;
            _workspace.SelectedPhotoIds.Add(item.Id);
            Compare(CompareSubMode.SideBySide);
        };
        flyout.Items.Add(cmpPrimary);

        var refItem = new MenuFlyoutItem { Text = Tr("设为参考图"), IsEnabled = !item.IsVirtualCopy };
        refItem.Click += (_, _) =>
        {
            _workspace.ReferencePhotoPath = item.FilePath;
            Inspector.SetQuickColorMatchReference(_workspace.ReferencePhotoPath, isLockedReference: true);
            RefreshDisplayMode();
        };
        flyout.Items.Add(refItem);

        var simItem = new MenuFlyoutItem { Text = Tr("找相似照片"), IsEnabled = _workspace.Items.Count > 1 };
        simItem.Click += (_, _) => FindSimilarPhotos(item);
        flyout.Items.Add(simItem);

        flyout.Items.Add(new MenuFlyoutSeparator());

        var vcItem = new MenuFlyoutItem { Text = Tr("创建虚拟副本") };
        vcItem.Click += (_, _) => { SelectPhoto(row.Index); VirtualCopyClick(this, new RoutedEventArgs()); };
        flyout.Items.Add(vcItem);

        if (item.IsVirtualCopy && item.VirtualCopyId is Guid vcId)
        {
            var renVc = new MenuFlyoutItem { Text = Tr("重命名虚拟副本…") };
            renVc.Click += async (_, _) =>
            {
                var nextName = await StudioDialogs.ShowTextPromptAsync(StudioRoot.XamlRoot, "重命名虚拟副本", "输入副本名称", item.VirtualCopyName ?? "", "保存");
                if (!_closed && !string.IsNullOrWhiteSpace(nextName) && _workspace.RenameVirtualCopy(vcId, nextName))
                {
                    RefreshBrowser();
                    RefreshPresentation();
                }
            };
            flyout.Items.Add(renVc);

            var delVc = new MenuFlyoutItem { Text = Tr("删除虚拟副本") };
            delVc.Click += (_, _) => { SelectPhoto(row.Index); DeleteVirtualCopyClick(this, new RoutedEventArgs()); };
            flyout.Items.Add(delVc);
        }

        flyout.Items.Add(new MenuFlyoutSeparator());
        var expXmp = new MenuFlyoutItem { Text = Tr("导出当前 XMP 旁档") };
        expXmp.Click += (_, _) => { SelectPhoto(row.Index); ExportCurrentXmp(); };
        flyout.Items.Add(expXmp);
        var impXmp = new MenuFlyoutItem { Text = Tr("从 XMP 旁档读取") };
        impXmp.Click += (_, _) => { SelectPhoto(row.Index); ImportCurrentXmp(); };
        flyout.Items.Add(impXmp);

        flyout.ShowAt(fe, e.GetPosition(fe));
        e.Handled = true;
    }

    private void FindSimilarPhotos(PhotoItem anchor)
    {
        _workspace.CullMetrics.TryGetValue(anchor.Id, out var anchorM);
        static double HistDist(float[]? a, float[]? b)
        {
            if (a == null || b == null || a.Length != b.Length || a.Length == 0) return 10.0;
            double sum = 0;
            for (int i = 0; i < a.Length; i++) { double d = a[i] - b[i]; sum += d * d; }
            return Math.Sqrt(sum);
        }
        var ranked = _workspace.Items
            .OrderBy(it =>
            {
                if (it.Id == anchor.Id) return -1.0;
                _workspace.CullMetrics.TryGetValue(it.Id, out var m);
                double d = HistDist(anchorM?.ColorHist, m?.ColorHist);
                if (d >= 9.9)
                {
                    d = string.Equals(it.CameraModel, anchor.CameraModel, StringComparison.OrdinalIgnoreCase) ? 1.0 : 2.0;
                    if (string.Equals(it.LensModel, anchor.LensModel, StringComparison.OrdinalIgnoreCase)) d -= 0.4;
                    d += Math.Abs(it.FocalLengthMm - anchor.FocalLengthMm) * 0.01;
                }
                return d;
            })
            .Select(it => it.Id)
            .ToList();
        _workspace.SimilarPhotoOrder = ranked;
        RefreshBrowser();
        RefreshDisplayMode();
        StatusText.Text = $"{Tr("已按相似度排序")} · {anchor.DisplayName}";
    }

    private void Edit(Action<EditParams> update, bool commit)
    {
        if (!HasPhoto) return;
        bool rawLensWasEnabled = _workspace.Params.RawEmbeddedLensCorrection;
        int rawHighlightWas = _workspace.Params.LibRawHighlightMode;
        update(_workspace.Params);
        if (commit)
        {
            _workspace.IsInteractiveDraft = false;
            _draftSettleTimer.Stop();
            if (!_workspace.CropMode)
                _workspace.PushHistoryOnly();
            InvalidateCurrentThumbnails();
            if (rawLensWasEnabled != _workspace.Params.RawEmbeddedLensCorrection ||
                rawHighlightWas != _workspace.Params.LibRawHighlightMode)
            {
                LoadCurrentImage(resetViewport: false);
                return;
            }
            RefreshControls();
            RefreshCanvasOverlay();
            if (_workspace.DisplayMode != CanvasDisplayMode.Single)
                RefreshDisplayMode();
        }
        else
        {
            _workspace.IsInteractiveDraft = true;
            _draftSettleTimer.Stop();
            _draftSettleTimer.Start();
        }
        QueueRender();
        QueueHistogram();
        ReportSaveFailure();
    }

    private void Commit(EditParams next)
    {
        if (!HasPhoto) return;
        _workspace.IsInteractiveDraft = false;
        _draftSettleTimer.Stop();
        bool reload = next.RawEmbeddedLensCorrection != _workspace.Params.RawEmbeddedLensCorrection ||
            next.LibRawHighlightMode != _workspace.Params.LibRawHighlightMode;
        if (_workspace.CropMode)
            _workspace.Params = next.Clone();
        else
            _workspace.CommitParams(next);
        InvalidateCurrentThumbnails();
        if (reload)
            LoadCurrentImage(resetViewport: false);
        else
            RefreshPresentation();
        ReportSaveFailure();
    }

    private void CommitAiCandidate(EditParams candidate)
    {
        if (!HasPhoto) return;
        _workspace.IsInteractiveDraft = false;
        _draftSettleTimer.Stop();
        bool reload = candidate.RawEmbeddedLensCorrection != _workspace.Params.RawEmbeddedLensCorrection ||
            candidate.LibRawHighlightMode != _workspace.Params.LibRawHighlightMode;
        bool geomChanged = _workspace.ApplyAiCandidate(candidate);
        InvalidateCurrentThumbnails();
        if (geomChanged) CanvasView.ResetZoomPan();
        if (reload)
            LoadCurrentImage(resetViewport: false);
        else
            RefreshPresentation();
        ReportSaveFailure();
    }

    private void ReportSaveFailure()
    {
        if (_workspace.LastSaveFailed)
            StatusText.Text = Tr("无法保存旁档");
    }

    private void InvalidateCurrentThumbnails()
    {
        if (_workspace.CurrentItem is { } photo)
        {
            _thumbnails.Remove((photo.Id, 160));
            _thumbnails.Remove((photo.Id, 192));
            _thumbnails.Remove((photo.Id, 768));
        }
    }

    private void RefreshCluts()
    {
        var names = JsonSerializer.Deserialize<string[]>(_engine.ClutListJson()) ?? Array.Empty<string>();
        Inspector.SetAvailableCluts(names);
    }

    private void RefreshDcpProfiles()
    {
        var list = new List<(string id, string name, string subtitle, bool isDcp)>();
        try
        {
            using var doc = JsonDocument.Parse(_engine.DcpListJson());
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                string id = el.TryGetProperty("id", out var i) ? (i.GetString() ?? "") : "";
                string name = el.TryGetProperty("name", out var n) ? (n.GetString() ?? id) : id;
                string sub = el.TryGetProperty("subtitle", out var s) ? (s.GetString() ?? "") : "";
                bool isDcp = el.TryGetProperty("isDCP", out var d) && d.GetBoolean();
                list.Add((id, name, sub, isDcp));
            }
        }
        catch { }
        Inspector.SetAvailableDcpProfiles(list);
    }

    private void RefreshIccProfiles()
    {
        var list = new List<(string id, string name)>();
        try
        {
            using var doc = JsonDocument.Parse(_engine.IccListJson());
            foreach (var el in doc.RootElement.EnumerateArray())
            {
                string id = el.TryGetProperty("id", out var i) ? (i.GetString() ?? "") : "";
                string name = el.TryGetProperty("name", out var n) ? (n.GetString() ?? id) : id;
                if (!string.IsNullOrEmpty(id)) list.Add((id, name));
            }
        }
        catch { }
        if (list.Count == 0)
        {
            list.Add(("sRGB", "sRGB（网页/社媒）"));
            list.Add(("displayP3", "Display P3（Apple 广色域）"));
            list.Add(("adobeRGB", "Adobe RGB (1998)"));
            list.Add(("genericCMYK", "Generic CMYK（四色胶印）"));
        }
        _iccProfiles = list;
        CanvasView.UpdateSoftProofState(_workspace.SoftProofEnabled, _workspace.SoftProofProfileId,
            _workspace.SoftProofIntent == 1 ? "relativeColorimetric" : "perceptual",
            _workspace.SoftProofSimulatePaper, _workspace.SoftProofGamutWarning, _iccProfiles);
    }

    private void RefreshUprightSolution()
    {
        if (!HasPhoto || _workspace.Params.UprightGuides.Count < 2 || _imageInfo.Width <= 0 || _imageInfo.Height <= 0)
        {
            CanvasView.UpdateUprightSolution(null, null, Math.Max(1, _imageInfo.Width), Math.Max(1, _imageInfo.Height),
                Math.Max(1, _imageInfo.Width), Math.Max(1, _imageInfo.Height));
            return;
        }
        var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
        string guidesJson = JsonSerializer.Serialize(_workspace.Params.UprightGuides, PhosJson.SerializerOptions);
        string solJson = NativeEngine.SolveUprightJson(guidesJson, pw, ph, _workspace.Params.UprightConstrainCrop);
        try
        {
            using var doc = JsonDocument.Parse(solJson);
            var r = doc.RootElement;
            if (r.TryGetProperty("valid", out var v) && v.GetBoolean())
            {
                double[] Read9(string prop) =>
                    r.TryGetProperty(prop, out var arr) && arr.GetArrayLength() == 9
                        ? arr.EnumerateArray().Select(x => x.GetDouble()).ToArray()
                        : [];
                var hom = Read9("homography");
                var inv = Read9("inverseHomography");
                double sw = r.TryGetProperty("sourceWidth", out var swEl) ? swEl.GetDouble() : pw;
                double sh = r.TryGetProperty("sourceHeight", out var shEl) ? shEl.GetDouble() : ph;
                double ow = r.TryGetProperty("outputWidth", out var owEl) ? owEl.GetDouble() : pw;
                double oh = r.TryGetProperty("outputHeight", out var ohEl) ? ohEl.GetDouble() : ph;
                CanvasView.UpdateUprightSolution(hom.Length == 9 ? hom : null, inv.Length == 9 ? inv : null, sw, sh, ow, oh);
                return;
            }
        }
        catch { }
        CanvasView.UpdateUprightSolution(null, null, pw, ph, pw, ph);
    }

    private void FullResToggleClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.FullResPreview = !_workspace.FullResPreview;
        RefreshControls();
        QueueRender();
    }

    private void SoftProofToggleClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.SoftProofEnabled = !_workspace.SoftProofEnabled;
        if (_workspace.SoftProofEnabled) SwitchDisplay(CanvasDisplayMode.Single);
        RefreshControls();
        RefreshCanvasOverlay();
        QueueRender();
    }

    private async void ImportClutFileAsync()
    {
        var picker = new FileOpenPicker();
        picker.FileTypeFilter.Add(".cube");
        picker.FileTypeFilter.Add(".png");
        picker.FileTypeFilter.Add(".tif");
        picker.FileTypeFilter.Add(".tiff");
        InitializeWithWindow.Initialize(picker, Hwnd);
        var f = await picker.PickSingleFileAsync();
        if (f is null || _closed) return;
        if (_engine.ImportClut(f.Path, out string relName, out string err))
        {
            RefreshCluts();
            if (HasPhoto)
            {
                _workspace.ApplyClut(relName);
                InvalidateCurrentThumbnails();
                RefreshPresentation();
                ReportSaveFailure();
            }
            StatusText.Text = $"{Tr("已导入 LUT")} · {relName}";
        }
        else
        {
            StatusText.Text = $"{Tr("LUT 导入失败")} · {err}";
        }
    }

    private async void ImportDcpProfileAsync()
    {
        var picker = new FileOpenPicker();
        picker.FileTypeFilter.Add(".dcp");
        InitializeWithWindow.Initialize(picker, Hwnd);
        var f = await picker.PickSingleFileAsync();
        if (f is null || _closed) return;
        if (_engine.ImportDcp(f.Path, out string profileId, out string err))
        {
            RefreshDcpProfiles();
            if (HasPhoto)
                Edit(p => p.CameraProfileName = profileId, commit: true);
            StatusText.Text = $"{Tr("已导入相机配置文件")} · {profileId}";
        }
        else
        {
            StatusText.Text = $"{Tr("DCP 导入失败")} · {err}";
        }
    }

    private async void ImportIccProfileAsync()
    {
        var picker = new FileOpenPicker();
        picker.FileTypeFilter.Add(".icc");
        picker.FileTypeFilter.Add(".icm");
        InitializeWithWindow.Initialize(picker, Hwnd);
        var f = await picker.PickSingleFileAsync();
        if (f is null || _closed) return;
        if (_engine.ImportIcc(f.Path, out string profileId, out string err))
        {
            _workspace.SoftProofProfileId = profileId;
            _workspace.SoftProofEnabled = true;
            RefreshIccProfiles();
            RefreshControls();
            QueueRender();
            StatusText.Text = $"{Tr("已导入 ICC 配置文件")} · {profileId}";
        }
        else
        {
            StatusText.Text = $"{Tr("ICC 导入失败")} · {err}";
        }
    }

    private void ApplyStraighten(double angle, bool commit)
    {
        if (!HasPhoto) return;
        double clamped = Math.Clamp(angle, -45.0, 45.0);
        double prevAngle = _workspace.Params.Straighten;
        var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
        double? aspect = _workspace.CropAspectLocked ? _workspace.CropAspectRatio : null;

        Edit(p =>
        {
            bool autoTrim = _workspace.ConstrainRotateCrop &&
                CropGeometryMath.IsAutoTrimCrop(p.CropX, p.CropY, p.CropW, p.CropH, pw, ph, prevAngle, aspect);
            p.Straighten = clamped;
            if (_workspace.ConstrainRotateCrop)
            {
                if (Math.Abs(clamped) < 0.05 && autoTrim)
                {
                    if (aspect is { } ar && ar > 0.05)
                    {
                        var r = CropGeometryMath.CenteredAspectRect(pw, ph, ar);
                        p.CropX = r.X; p.CropY = r.Y; p.CropW = r.W; p.CropH = r.H;
                    }
                    else
                    {
                        p.CropX = 0; p.CropY = 0; p.CropW = 1; p.CropH = 1;
                    }
                }
                else if (autoTrim)
                {
                    var ins = CropGeometryMath.InscribedCrop(pw, ph, clamped, aspect);
                    p.CropX = ins.X; p.CropY = ins.Y; p.CropW = ins.W; p.CropH = ins.H;
                }
                else
                {
                    var c = CropGeometryMath.ConstrainCropRect(p.CropX, p.CropY, p.CropW, p.CropH, pw, ph, clamped);
                    p.CropX = c.X; p.CropY = c.Y; p.CropW = c.W; p.CropH = c.H;
                }
            }
        }, commit);
        RefreshCanvasOverlay();
    }

    private void RunAutoStraighten()
    {
        if (!HasPhoto) return;
        var (valid, angle, _, source) = _engine.AutoStraightenDetail(_image);
        if (!valid)
        {
            StatusText.Text = Tr("未检测到可靠水平或竖直参照线");
            return;
        }
        ApplyStraighten(angle, commit: true);
        StatusText.Text = $"{Tr("自动水平")} {(angle >= 0 ? "+" : "")}{angle:0.0}°" +
            (string.IsNullOrEmpty(source) ? "" : $" · {source}");
    }

    private void SetStraightenLineMode(bool on)
    {
        if (!HasPhoto) return;
        _workspace.StraightenLineMode = on;
        if (on)
        {
            _workspace.UprightGuideMode = false;
            _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
            Inspector.IsPickingFocus = false;
            SwitchDisplay(CanvasDisplayMode.Single);
        }
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void SetUprightGuideMode(bool on)
    {
        if (!HasPhoto) return;
        _workspace.UprightGuideMode = on;
        if (on)
        {
            _workspace.StraightenLineMode = false;
            _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;
            Inspector.IsPickingFocus = false;
            if (_workspace.CropMode) EndCrop(accept: true);
            SwitchDisplay(CanvasDisplayMode.Single);
        }
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void ApplyCropAspectPreset(string id, double? ratio)
    {
        if (!HasPhoto) return;
        _workspace.CropAspectPresetId = id;
        var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
        if (id == "free")
        {
            _workspace.CropAspectRatio = null;
            _workspace.CropAspectLocked = false;
        }
        else
        {
            double target = id == "original" ? (pw / Math.Max(1.0, ph)) : (ratio ?? (pw / Math.Max(1.0, ph)));
            _workspace.CropAspectRatio = target;
            _workspace.CropAspectLocked = true;
            var ins = _workspace.ConstrainRotateCrop && Math.Abs(_workspace.Params.Straighten) >= 0.05
                ? CropGeometryMath.InscribedCrop(pw, ph, _workspace.Params.Straighten, target)
                : CropGeometryMath.CenteredAspectRect(pw, ph, target);
            if (!_workspace.CropMode) ToggleCrop();
            _workspace.Params.CropX = ins.X;
            _workspace.Params.CropY = ins.Y;
            _workspace.Params.CropW = ins.W;
            _workspace.Params.CropH = ins.H;
        }
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private void FlipCropAspectRatio()
    {
        if (!HasPhoto || _workspace.CropAspectRatio is not { } ar || ar <= 0.05) return;
        double flipped = 1.0 / ar;
        _workspace.CropAspectRatio = flipped;
        _workspace.CropAspectLocked = true;
        var (pw, ph) = CropGeometryMath.PreStraightenSize(_imageInfo.Width, _imageInfo.Height, _workspace.Params.Rotation);
        var ins = _workspace.ConstrainRotateCrop && Math.Abs(_workspace.Params.Straighten) >= 0.05
            ? CropGeometryMath.InscribedCrop(pw, ph, _workspace.Params.Straighten, flipped)
            : CropGeometryMath.CenteredAspectRect(pw, ph, flipped);
        if (!_workspace.CropMode) ToggleCrop();
        _workspace.Params.CropX = ins.X;
        _workspace.Params.CropY = ins.Y;
        _workspace.Params.CropW = ins.W;
        _workspace.Params.CropH = ins.H;
        RefreshControls();
        RefreshCanvasOverlay();
    }

    private static void TransformCropOnRotate90(EditParams p, int deltaDeg)
    {
        int d = ((deltaDeg % 360) + 360) % 360;
        p.Rotation = (p.Rotation + d) % 360;
        bool isFull = Math.Abs(p.CropX) < 1e-4 && Math.Abs(p.CropY) < 1e-4 &&
                      Math.Abs(p.CropW - 1.0) < 1e-4 && Math.Abs(p.CropH - 1.0) < 1e-4;
        if (isFull) return;
        // CropY is Y-up normalized [0..1]
        double x = p.CropX, y = p.CropY, w = p.CropW, h = p.CropH;
        if (d == 90) // 90° clockwise
        {
            p.CropX = Math.Clamp(y, 0, 1);
            p.CropY = Math.Clamp(1.0 - x - w, 0, 1);
            p.CropW = h;
            p.CropH = w;
        }
        else if (d == 270) // 90° counter-clockwise
        {
            p.CropX = Math.Clamp(1.0 - y - h, 0, 1);
            p.CropY = Math.Clamp(x, 0, 1);
            p.CropW = h;
            p.CropH = w;
        }
    }

    private static void TransformCropOnFlip(EditParams p)
    {
        p.Flipped = !p.Flipped;
        p.CropX = Math.Clamp(1.0 - p.CropX - p.CropW, 0.0, 1.0 - p.CropW);
    }

    private void SampleCanvas(double x, double y)
    {
        if (Inspector.IsPickingFocus && HasPhoto && !_workspace.CropMode && !_workspace.ShowBefore)
        {
            Inspector.IsPickingFocus = false;
            var edit = _workspace.Params.Clone();
            if (_engine.SampleDepth(_image, edit.ToJson(), x, y,
                _workspace.FullResPreview || _workspace.OneToOne, _workspace.LensCompare, out double focus))
            {
                edit.BokehFocusDepth = focus;
                Commit(edit);
            }
            else
            {
                RefreshCanvasOverlay();
                StatusText.Text = Tr("取样无效");
            }
            return;
        }
        if (HasPhoto && !_workspace.CropMode && Inspector.TrySetRetouchSource(x, y))
            return;
        bool whiteBalance = _workspace.WhiteBalancePicker;
        if (!HasPhoto || !whiteBalance && !_workspace.PointColorPicker || _workspace.CropMode) return;
        _workspace.WhiteBalancePicker = _workspace.PointColorPicker = false;

        var p = _workspace.Params.Clone();
        if (whiteBalance)
        {
            p.Temperature = p.Tint = 0;
            p.WhiteBalanceGains = [1, 1, 1];
        }
        if (!_engine.SampleColor(_image, p.ToJson(), x, y, whiteBalance || _workspace.ShowBefore,
            out double r, out double g, out double b))
        {
            RefreshPresentation();
            StatusText.Text = Tr("取样无效");
            return;
        }

        if (whiteBalance)
        {
            double[] rgb = [r, g, b];
            double luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b;
            double[] gains = rgb.Select(value => luminance / value).ToArray();
            if (rgb.Any(v => !double.IsFinite(v) || v <= 0.005 || v >= 0.98) ||
                gains.Any(v => !double.IsFinite(v) || v < 0.125 || v > 8))
            {
                RefreshPresentation();
                StatusText.Text = Tr("取样无效：请避开过曝、纯黑和强烈彩色区域");
                return;
            }
            p.WhiteBalanceGains = gains;
            Commit(p);
        }
        else
        {
            var targetMaskId = _workspace.LocalPointColorMaskId;
            _workspace.LocalPointColorMaskId = null;
            double[] rgb = [Math.Clamp(r, 0, 1), Math.Clamp(g, 0, 1), Math.Clamp(b, 0, 1)];
            if (targetMaskId is Guid lpcId && p.Masks.FirstOrDefault(m => m.Id == lpcId) is { } targetMask)
            {
                targetMask.Adjust.PointColor = new PointColorSwatch
                {
                    Name = Tr("局部取样"),
                    SampleRGB = rgb,
                    Enabled = true
                };
                Commit(p);
            }
            else
            {
                var swatch = new PointColorSwatch
                {
                    Name = $"{Tr("色板")} {p.PointColors.Count + 1}",
                    SampleRGB = rgb
                };
                p.PointColors.Add(swatch);
                _workspace.ActivePointColorSwatchId = swatch.Id;
                Commit(p);
            }
        }
    }

    private static readonly string[] AutoToneParameterIds =
    [
        "exposure", "contrast", "highlights", "shadows", "whites", "blacks",
        "dehaze", "vibrance", "saturation", "temperature", "tint"
    ];

    private void ApplyAutoTone(string scene)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        string json = _engine.AutoToneJson(_image, scene);
        if (string.IsNullOrWhiteSpace(json)) return;
        using var document = JsonDocument.Parse(json);
        if (!document.RootElement.TryGetProperty("scene", out var detectedScene)) return;
        _workspace.AutoToneBaseline ??= _workspace.Params.Clone();
        _workspace.AutoToneDelta = EditParams.FromJson(json);
        _workspace.AutoToneScene = detectedScene.GetString() ?? "other";
        _workspace.AutoToneConfidence = document.RootElement.TryGetProperty("confidence", out var confEl) && confEl.ValueKind == JsonValueKind.Number
            ? confEl.GetDouble() : 0.0;
        SetAutoToneStrength(_workspace.AutoToneStrength * 100, commit: true);
    }

    private void SetAutoToneStrength(double strength, bool commit)
    {
        if (_workspace.AutoToneBaseline is not { } baseline || _workspace.AutoToneDelta is not { } delta) return;
        _workspace.AutoToneStrength = strength / 100;
        Edit(p =>
        {
            foreach (var id in AutoToneParameterIds)
            {
                var d = ParameterDescriptor.Named(id);
                double next = d.Get(baseline) + d.Get(delta) * _workspace.AutoToneStrength;
                d.Set(p, Math.Clamp(next, d.Min, d.Max));
            }
        }, commit);
    }

    private void UndoAutoTone()
    {
        var baseline = _workspace.AutoToneBaseline;
        _workspace.AutoToneBaseline = _workspace.AutoToneDelta = null;
        _workspace.AutoToneConfidence = 0.0;
        if (baseline is null) return;
        Edit(p =>
        {
            foreach (var id in AutoToneParameterIds)
            {
                var d = ParameterDescriptor.Named(id);
                d.Set(p, d.Get(baseline));
            }
        }, commit: true);
    }

    private void ToggleCrop()
    {
        if (!HasPhoto) return;
        if (_workspace.CropMode)
        {
            EndCrop(accept: true);
            return;
        }
        _cropBaseline = _workspace.Params.Clone();
        _workspace.CropMode = true;
        _workspace.PointColorPicker = _workspace.WhiteBalancePicker = false;
        _workspace.ShowBefore = false;
        SwitchDisplay(CanvasDisplayMode.Single);
        RefreshPresentation();
    }

    private void SetCropRectangle(double x, double y, double w, double h, bool _)
    {
        if (!_workspace.CropMode) return;
        _workspace.Params.CropX = x;
        _workspace.Params.CropY = y;
        _workspace.Params.CropW = w;
        _workspace.Params.CropH = h;
        RefreshCanvasOverlay();
    }

    private void EndCrop(bool accept)
    {
        if (_cropBaseline is not { } baseline) return;
        _cropBaseline = null;
        _workspace.CropMode = false;
        _workspace.StraightenLineMode = false;
        if (accept)
            Commit(_workspace.Params);
        else
        {
            bool reload = _workspace.Params.RawEmbeddedLensCorrection != baseline.RawEmbeddedLensCorrection ||
                _workspace.Params.LibRawHighlightMode != baseline.LibRawHighlightMode;
            _workspace.Params = baseline;
            if (reload)
                LoadCurrentImage(resetViewport: false);
            else
                RefreshPresentation();
        }
    }

    private void UndoClick(object sender, RoutedEventArgs e) => StepHistory(redo: false);
    private void RedoClick(object sender, RoutedEventArgs e) => StepHistory(redo: true);

    private void StepHistory(bool redo)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        bool rawLens = _workspace.Params.RawEmbeddedLensCorrection;
        int rawHl = _workspace.Params.LibRawHighlightMode;
        if (!(redo ? _workspace.Redo() : _workspace.Undo())) return;
        _workspace.AutoToneBaseline = _workspace.AutoToneDelta = null;
        InvalidateCurrentThumbnails();
        if (rawLens != _workspace.Params.RawEmbeddedLensCorrection || rawHl != _workspace.Params.LibRawHighlightMode)
            LoadCurrentImage(resetViewport: false);
        else
            RefreshPresentation();
        ReportSaveFailure();
    }

    private void GridClick(object sender, RoutedEventArgs e) => ToggleDisplay(CanvasDisplayMode.Grid);
    private void BeforeClick(object sender, RoutedEventArgs e) => ToggleBefore();
    private void ReferenceClick(object sender, RoutedEventArgs e) => ToggleDisplay(CanvasDisplayMode.Reference);
    private void CompareClick(object sender, RoutedEventArgs e) => Compare(CompareSubMode.SideBySide);
    private void SurveyClick(object sender, RoutedEventArgs e) => Compare(CompareSubMode.Survey);

    private void Compare(CompareSubMode mode)
    {
        if (!HasPhoto) return;
        if (_workspace.DisplayMode == CanvasDisplayMode.Compare && _workspace.CompareSubMode == mode)
            SwitchDisplay(CanvasDisplayMode.Single);
        else
        {
            _workspace.CompareSubMode = mode;
            SwitchDisplay(CanvasDisplayMode.Compare);
        }
    }

    private void ToggleDisplay(CanvasDisplayMode mode) =>
        SwitchDisplay(_workspace.DisplayMode == mode ? CanvasDisplayMode.Single : mode);

    private void ToggleBefore()
    {
        if (!HasPhoto) return;
        if (_workspace.CropMode) EndCrop(accept: false);
        _workspace.ShowBefore = !_workspace.ShowBefore;
        SwitchDisplay(CanvasDisplayMode.Single);
        RefreshPresentation();
    }

    private void SplitClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto) return;
        if (_workspace.CropMode) EndCrop(accept: false);
        _workspace.ShowBefore = false;
        _workspace.SplitComparison = !_workspace.SplitComparison;
        SwitchDisplay(CanvasDisplayMode.Single);
        RefreshPresentation();
    }

    private async void SnapshotsClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        await StudioDialogs.ShowSnapshotsDialogAsync(
            StudioRoot.XamlRoot,
            _workspace.Snapshots,
            _workspace.Params,
            HasPhoto,
            drafts =>
            {
                bool ok = _workspace.ReplaceSnapshots(drafts);
                ReportSaveFailure();
                return ok;
            },
            Commit);
    }

    private void CopyClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        _workspace.CopiedParams = _workspace.Params.Clone();
        _workspace.CopiedFromName = _workspace.CurrentItem!.DisplayName;
        RefreshControls();
        StatusText.Text = $"{Tr("已复制调整")} · {_workspace.CopiedFromName}";
    }

    private void PasteClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode) return;
        if (_workspace.CopiedParams is { } saved)
            Commit(EditGroupExtensions.Apply(saved, _workspace.Params, EditGroup.Defaults));
    }

    private async void SyncClick(object sender, RoutedEventArgs e)
    {
        var current = _workspace.CurrentItem;
        if (current is null || _workspace.CropMode) return;
        var currentTargets = _workspace.Items
            .Where(p => !p.IsVirtualCopy && _workspace.SelectedPhotoIds.Contains(p.Id) &&
                !string.Equals(p.FilePath, current.FilePath, StringComparison.OrdinalIgnoreCase))
            .Select(p => p.FilePath).ToArray();
        var copiedTargets = _workspace.Items
            .Where(p => !p.IsVirtualCopy && _workspace.SelectedPhotoIds.Contains(p.Id))
            .Select(p => p.FilePath).ToArray();
        if (currentTargets.Length == 0 && (_workspace.CopiedParams == null || copiedTargets.Length == 0)) return;

        var dialogResult = await StudioDialogs.ShowSyncDialogAsync(
            StudioRoot.XamlRoot,
            current.FileName,
            _workspace.CopiedParams != null,
            _workspace.CopiedFromName,
            currentTargets.Length,
            copiedTargets.Length);
        if (_closed || dialogResult is null) return;

        var sourceParams = dialogResult.UseCopied && _workspace.CopiedParams != null
            ? _workspace.CopiedParams
            : _workspace.Params;
        var paths = dialogResult.UseCopied ? copiedTargets : currentTargets;
        if (paths.Length == 0) return;

        var result = BatchEditor.Apply(sourceParams, paths, dialogResult.Groups);
        Interlocked.Increment(ref _thumbGeneration);
        _thumbnails.Clear();
        _thumbLru.Clear();
        if (result.Succeeded.Any(p => string.Equals(p, current.FilePath, StringComparison.OrdinalIgnoreCase)))
        {
            _workspace.SelectIndex(_workspace.CurrentIndex);
            RefreshPresentation();
        }
        RefreshBrowser();
        RefreshDisplayMode();
        StatusText.Text = $"{Tr("同步调整")} · {result.Succeeded.Count}/{paths.Length}";
        if (result.Failures.Count > 0)
            await StudioDialogs.ShowInfoMessageAsync(StudioRoot.XamlRoot, "同步调整", string.Join(Environment.NewLine, result.Failures), isError: true);
    }

    private void ExportCurrentXmp()
    {
        if (_workspace.CurrentItem is not { } item) return;
        bool ok = XmpSidecar.Write(item.FilePath, new XmpMetadata
        {
            Rating = item.Rating,
            Picked = item.Picked,
            Rejected = item.Rejected,
            ColorLabel = item.ColorLabel,
            Keywords = new List<string>(item.Keywords),
            Params = _workspace.Params.Clone()
        }, out var err);
        StatusText.Text = ok
            ? $"{Tr("已导出 XMP 旁档")} · {Path.GetFileName(XmpSidecar.XmpPath(item.FilePath))}"
            : $"{Tr("XMP 导出失败")} · {err}";
    }

    private void ImportCurrentXmp()
    {
        if (_workspace.CurrentItem is not { } item || _workspace.CropMode) return;
        var xmp = XmpSidecar.Read(item.FilePath);
        if (xmp is null)
        {
            StatusText.Text = Tr("未找到对应的 Adobe XMP 旁档文件");
            return;
        }
        item.Rating = xmp.Rating;
        item.Picked = xmp.Picked;
        item.Rejected = xmp.Rejected;
        item.ColorLabel = xmp.ColorLabel;
        item.Keywords = new List<string>(xmp.Keywords);
        Commit(xmp.Params);
        RefreshBrowser();
        StatusText.Text = $"{Tr("已从 XMP 读取调整")} · {item.FileName}";
    }

    private void VirtualCopyClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode || _workspace.SidecarReadFailed) return;
        if (_workspace.CreateVirtualCopy() is null)
        {
            ReportSaveFailure();
            return;
        }
        _workspace.SelectedPhotoIds.Clear();
        LoadCurrentImage();
        RefreshBrowser();
        ReportSaveFailure();
    }

    private async void DeleteVirtualCopyClick(object sender, RoutedEventArgs e)
    {
        if (!HasPhoto || _workspace.CropMode || _workspace.CurrentItem is not { IsVirtualCopy: true } copy) return;
        if (!await StudioDialogs.ShowConfirmDialogAsync(StudioRoot.XamlRoot, "删除虚拟副本", copy.DisplayName, "删除") ||
            _closed || _workspace.CurrentItem != copy) return;
        if (_workspace.DeleteCurrentVirtualCopy())
        {
            _workspace.SelectedPhotoIds.Remove(copy.Id);
            _thumbnails.Clear();
            LoadCurrentImage();
            RefreshBrowser();
        }
        ReportSaveFailure();
    }

    private ExportSettings _lastExportSettings = new();

    private void ExportClick(object sender, RoutedEventArgs e) => RunOutputSheet(batch: false);

    private void BatchExportClick(object sender, RoutedEventArgs e) => RunOutputSheet(batch: true);

    private async void RunOutputSheet(bool batch)
    {
        if ((!batch && !HasPhoto) || _workspace.CropMode || _exportRunning) return;
        var photo = _workspace.CurrentItem;
        int pickedCount = _workspace.Items.Count(p => p.Picked);
        int selectedCount = _workspace.SelectedPhotoIds.Count;
        bool hasForeground = _workspace.Params.Masks.Any(m => m.Enabled && m.Kind == MaskKind.Foreground);

        var res = await StudioSheets.ShowOutputSheetAsync(
            StudioRoot.XamlRoot,
            Hwnd,
            batch,
            _workspace,
            photo,
            selectedCount,
            pickedCount,
            hasForeground,
            _lastExportSettings,
            _workspace.Params.SuperResolution);
        if (_closed || res is null) return;

        string extension = res.Settings.Format switch
        {
            ExportFormat.Png => ".png",
            ExportFormat.Tiff => ".tif",
            ExportFormat.Heic => ".heic",
            _ => ".jpg"
        };
        var json = JsonSerializer.Serialize(res.Settings, PhosJson.SerializerOptions);
        string suffix = res.Settings.ExportHDR ? "_hdr" : res.Settings.Suffix;
        string OutputName(PhotoItem item)
        {
            string copy = item.VirtualCopyName is { Length: > 0 } name
                ? "_" + string.Join("-", name.Split(Path.GetInvalidFileNameChars())) : "";
            return item.BaseName + copy + suffix;
        }
        void RememberSettings()
        {
            _lastExportSettings = PhosJson.DeepClone(res.Settings);
            _workspace.Preferences.ExportDirectory = res.OutputDirectory;
            _workspace.Preferences.Save();
        }

        if (batch)
        {
            var targets = _workspace.Items.AsEnumerable();
            if (res.OnlySelected && selectedCount > 1)
                targets = targets.Where(p => _workspace.SelectedPhotoIds.Contains(p.Id));
            else if (res.OnlyPicked)
                targets = targets.Where(p => p.Picked);
            var batchItems = targets.ToList();
            if (batchItems.Count == 0) return;

            _exportRunning = true;
            _cancelRequested = false;
            RefreshControls();
            int okCount = 0;
            var failures = new List<string>();
            try
            {
                Directory.CreateDirectory(res.OutputDirectory);
                RememberSettings();
                var reserved = _workspace.Items.Select(item => Path.GetFullPath(item.FilePath))
                    .ToHashSet(StringComparer.OrdinalIgnoreCase);
                var activeEdits = _workspace.Params.Clone();
                for (int i = 0; i < batchItems.Count; i++)
                {
                    if (_cancelRequested || _closed) break;
                    var item = batchItems[i];
                    StatusText.Text = $"{Tr("正在批量导出")} {i + 1}/{batchItems.Count} · {item.FileName}";
                    EditParams itemParams;
                    if (item.Id == photo?.Id)
                        itemParams = activeEdits.Clone();
                    else
                    {
                        var saved = SidecarStore.Load(item.FilePath);
                        if (saved.ReadFailed)
                        {
                            failures.Add($"{item.DisplayName} · {Tr("无法读取旁档")}");
                            continue;
                        }
                        if (item.VirtualCopyId is { } copyId)
                        {
                            var copy = saved.Sidecar.VirtualCopies.FirstOrDefault(v => v.Id == copyId);
                            if (copy == null)
                            {
                                failures.Add($"{item.DisplayName} · {Tr("找不到虚拟副本")}");
                                continue;
                            }
                            itemParams = copy.Params;
                        }
                        else itemParams = saved.Exists ? saved.Sidecar.Params : XmpSidecar.Read(item.FilePath)?.Params ?? new EditParams();
                    }
                    itemParams.SuperResolution = res.Upscale2x;
                    string itemEditJson = itemParams.ToJson();
                    string stem = Path.Combine(res.OutputDirectory, OutputName(item));
                    string destPath = stem + extension;
                    for (int number = 2; File.Exists(destPath) || !reserved.Add(destPath); number++)
                        destPath = stem + "_" + number + extension;

                    var (exported, detail) = await Task.Run(() =>
                        NativeEngine.ExportFile(item.FilePath, destPath, itemParams.RawEmbeddedLensCorrection, itemEditJson, json, itemParams.LibRawHighlightMode));
                    if (exported) okCount++;
                    else failures.Add($"{item.FileName}: {detail}");
                }
            }
            catch (Exception ex) { failures.Add(ex.Message); }
            finally
            {
                _exportRunning = false;
                _cancelRequested = false;
                if (!_closed) RefreshControls();
            }
            if (_closed) return;
            StatusText.Text = failures.Count == 0
                ? $"{Tr("已批量导出")} {okCount}/{batchItems.Count}"
                : $"{Tr("已导出")} {okCount}/{batchItems.Count} · {failures[0]}";
            return;
        }

        if (photo is null || _workspace.CurrentItem != photo) return;
        string label = res.Settings.ExportHDR ? "Ultra HDR JPEG" : res.Settings.Format.ToString().ToUpperInvariant();
        string? outputPath;
        try { outputPath = ExportSavePicker.Pick(Hwnd, res.OutputDirectory, OutputName(photo) + extension, label, extension); }
        catch (System.ComponentModel.Win32Exception ex) { StatusText.Text = $"{Tr("导出失败")} · {ex.Message}"; return; }
        if (outputPath is null || _closed || _workspace.CurrentItem != photo) return;
        if (_workspace.Items.Any(item => string.Equals(Path.GetFullPath(item.FilePath), outputPath, StringComparison.OrdinalIgnoreCase)))
        {
            StatusText.Text = Tr("请选择与原始照片不同的导出路径");
            return;
        }

        RememberSettings();
        var edits = _workspace.Params.Clone();
        edits.SuperResolution = res.Upscale2x;
        string editJson = edits.ToJson();
        _exportRunning = true;
        RefreshControls();
        StatusText.Text = Tr("正在导出");
        (bool exported, string detail) singleResult;
        try
        {
            singleResult = await Task.Run(() => NativeEngine.ExportFile(photo.FilePath, outputPath, edits.RawEmbeddedLensCorrection, editJson, json, edits.LibRawHighlightMode));
        }
        finally
        {
            _exportRunning = false;
            _cancelRequested = false;
            if (!_closed) RefreshControls();
        }
        if (_closed) return;
        var (ok, detailMsg) = singleResult;
        StatusText.Text = ok ? $"{Tr("已导出")} · {Path.GetFileName(outputPath)}" + (detailMsg.Length == 0 ? "" : $" · {detailMsg}")
            : $"{Tr("导出失败")} · {detailMsg}";
    }

    private async void FusionClick(object sender, RoutedEventArgs e)
    {
        if (_fusionRunning || _workspace.CropMode) return;
        var mergeResult = await StudioSheets.ShowMergeSheetAsync(
            StudioRoot.XamlRoot,
            Hwnd,
            _workspace,
            item => GetThumbnail(_workspace.Items.IndexOf(item), 160));
        if (_closed || mergeResult is null || mergeResult.Paths.Length < 2) return;

        bool isPanorama = mergeResult.ModeIndex == 3;
        var picker = new FileSavePicker
        {
            SuggestedFileName = Path.GetFileNameWithoutExtension(mergeResult.Paths[0]) + (isPanorama ? "_全景" : "_合成")
        };
        picker.FileTypeChoices.Add("TIFF (16-bit)", [".tif"]);
        InitializeWithWindow.Initialize(picker, Hwnd);
        var file = await picker.PickSaveFileAsync();
        if (file == null || _closed) return;
        if (mergeResult.Paths.Any(path => string.Equals(Path.GetFullPath(path), Path.GetFullPath(file.Path), StringComparison.OrdinalIgnoreCase)))
        {
            StatusText.Text = Tr("请选择与原始照片不同的导出路径");
            return;
        }

        string? openedFolder = _workspace.FolderPath;
        _fusionRunning = true;
        RefreshControls();
        StatusText.Text = Tr(isPanorama ? "正在拼接全景照片" : "正在合成照片");
        (bool success, int used, int dropped, string error) result;
        try
        {
            if (isPanorama)
            {
                result = await Task.Run(() => NativeEngine.StitchPanorama(
                    mergeResult.Paths, file.Path, mergeResult.PanoramaProjectionIndex, mergeResult.PanoramaAutoCrop));
            }
            else
            {
                var r = await Task.Run(() => NativeEngine.FuseFiles(mergeResult.Paths, file.Path, mergeResult.ModeIndex, mergeResult.AlignmentIndex));
                result = (r.success, r.framesUsed, Math.Max(0, mergeResult.Paths.Length - r.framesUsed), r.error);
            }
        }
        finally
        {
            _fusionRunning = false;
            _cancelRequested = false;
            if (!_closed) RefreshControls();
        }
        if (_closed) return;

        if (!result.success)
        {
            StatusText.Text = $"{Tr(isPanorama ? "全景拼接失败" : "合成失败")} · {result.error}";
            return;
        }

        if (openedFolder != null && openedFolder == _workspace.FolderPath &&
            string.Equals(Path.GetDirectoryName(file.Path), Path.TrimEndingDirectorySeparator(openedFolder), StringComparison.OrdinalIgnoreCase))
        {
            int index = _workspace.AppendFile(file.Path);
            if (index >= 0)
            {
                _workspace.SelectedPhotoIds.Clear();
                SelectPhoto(index, returnToSingle: true);
                RefreshBrowser();
            }
        }
        StatusText.Text = isPanorama
            ? $"{Tr("已拼接全景")} · {result.used}/{mergeResult.Paths.Length}" + (result.dropped > 0 ? $" ({Tr("已跳过")} {result.dropped})" : "") + $" · {file.Name}"
            : $"{Tr("已合成")} · {result.used}/{mergeResult.Paths.Length} · {file.Name}";
    }

    private async void OpenNativeAiWorkbench(int initialTab)
    {
        if (_workspace.CropMode) return;
        await AiWorkbenchDialogs.ShowNativeWorkbenchAsync(
            StudioRoot.XamlRoot,
            Hwnd,
            _engine,
            _workspace,
            _image,
            HasPhoto,
            initialTab,
            CommitAiCandidate,
            () => { RefreshBrowser(); RefreshDisplayMode(); },
            () => ShowQwenPhotoAi());
        QueueRender();
    }

    private async void ShowQwenPhotoAi()
    {
        if (!HasPhoto || _workspace.CropMode) return;
        await AiWorkbenchDialogs.ShowQwenPhotoAiAsync(
            StudioRoot.XamlRoot,
            _engine,
            _image,
            _workspace.CurrentItem,
            _workspace,
            CaptureAiJpegAsync,
            CommitAiCandidate,
            () => OpenNativeAiWorkbench(0));
        QueueRender();
    }

    private async Task<byte[]> CaptureAiJpegAsync(EditParams baseline)
    {
        int width, height;
        byte[] bgra;
        string error;
        bool ok;
        lock (_nativeLifetimeLock)
        {
            if (_closed || _image == IntPtr.Zero)
                throw new InvalidOperationException("No active photo");
            ok = _engine.RenderThumbnailBgra8(_image, baseline.ToJson(), 448,
                out width, out height, out bgra, out error);
        }
        if (!ok)
            throw new InvalidOperationException(error);
        using var stream = new Windows.Storage.Streams.InMemoryRandomAccessStream();
        var encoder = await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.JpegEncoderId, stream);
        encoder.SetPixelData(Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,
            Windows.Graphics.Imaging.BitmapAlphaMode.Ignore, (uint)width, (uint)height, 96, 96, bgra);
        await encoder.FlushAsync();
        stream.Seek(0);
        using var reader = new Windows.Storage.Streams.DataReader(stream);
        var size = checked((uint)stream.Size);
        await reader.LoadAsync(size);
        var jpeg = new byte[size];
        reader.ReadBytes(jpeg);
        return jpeg;
    }

    private void ModelsClick(object sender, RoutedEventArgs e) => OpenNativeAiWorkbench(3);

    private async void SettingsClick(object sender, RoutedEventArgs e)
    {
        var (_, gpuReport) = _engine.SelfTest();
        var outcome = await StudioSheets.ShowSettingsSheetAsync(
            StudioRoot.XamlRoot,
            Hwnd,
            _workspace,
            gpuReport,
            app => _theme.ApplyAppearance(app),
            () =>
            {
                _workspace.Mode = string.Equals(_workspace.Preferences.WorkspaceMode, "filmstrip", StringComparison.OrdinalIgnoreCase)
                    ? WorkspaceMode.Filmstrip
                    : WorkspaceMode.Immersive;
                _theme.ApplyAppearance(_workspace.Preferences.Appearance);
                LocalizationService.Shared.SelectLanguage(_workspace.Preferences.Language);
                ResizePanes();
                RefreshBrowser();
                RefreshControls();
                UpdateDisplayStatus();
                QueueRender();
            });
        if (_closed) return;

        if (outcome.Action == SettingsDialogAction.OpenModelHub)
            OpenNativeAiWorkbench(3);
        else if (outcome.Action == SettingsDialogAction.CheckUpdates)
            await StudioDialogs.ShowUpdateDialogAsync(StudioRoot.XamlRoot);
    }

    private void OnWorkspaceKeyDown(object sender, KeyRoutedEventArgs e)
    {
        if (StudioDialogChrome.IsDialogOpen) return;

        bool KeyDown(VirtualKey key) =>
            InputKeyboardSource.GetKeyStateForCurrentThread(key).HasFlag(CoreVirtualKeyStates.Down);

        bool control = KeyDown(VirtualKey.Control);
        bool shift = KeyDown(VirtualKey.Shift);
        bool alt = KeyDown(VirtualKey.Menu);
        var source = e.OriginalSource as DependencyObject;
        bool insideInteractiveControl = false;
        for (var current = source; current != null && current != StudioRoot; current = VisualTreeHelper.GetParent(current))
        {
            if (current is TextBox or RichEditBox or PasswordBox or ContentDialog or MenuFlyoutPresenter) return;
            if (current is Slider or ComboBox or NumberBox or MenuBarItem) insideInteractiveControl = true;
        }
        if (insideInteractiveControl && !control && !alt &&
            e.Key is VirtualKey.Left or VirtualKey.Right or VirtualKey.Up or VirtualKey.Down or VirtualKey.Space or VirtualKey.Enter)
            return;

        if (alt && !control) return;

        switch (e.Key)
        {
            case VirtualKey.O when control && shift && !alt: OpenPhotosClick(sender, e); break;
            case VirtualKey.O when control && !alt: OpenFolderClick(sender, e); break;
            case VirtualKey.E when control && !alt: ExportClick(sender, e); break;
            case VirtualKey.M when control && shift && !alt: FusionClick(sender, e); break;
            case VirtualKey.Z when control && !alt: StepHistory(redo: shift); break;
            case VirtualKey.Y when control && !alt: StepHistory(redo: true); break;
            case VirtualKey.C when control && !alt: CopyClick(sender, e); break;
            case VirtualKey.V when control && shift && !alt: SyncClick(sender, e); break;
            case VirtualKey.V when control && !alt: PasteClick(sender, e); break;
            case VirtualKey.S when control && shift && !alt: SnapshotsClick(sender, e); break;
            case VirtualKey.S when control && !alt: ExportClick(sender, e); break;
            case VirtualKey.B when control && alt: SplitClick(sender, e); break;
            case VirtualKey.Number1 when control && alt: BrowserToggleClick(sender, e); break;
            case VirtualKey.Number2 when control && alt: InspectorToggleClick(sender, e); break;
            case VirtualKey.Number0 when control && !alt: FitWindowView(); break;
            case VirtualKey.Number1 when control && shift && !alt: FullResToggleClick(sender, e); break;
            case VirtualKey.Number1 when control && !alt: RailOneToOneClick(sender, e); break;
            case (VirtualKey)222 when control && !alt: VirtualCopyClick(sender, e); break; // Ctrl+'
            case VirtualKey.S when shift && !control && HasPhoto && !_workspace.CropMode: SoftProofToggleClick(sender, e); break;
            case VirtualKey.G when !control && _workspace.Items.Count > 0: ToggleDisplay(CanvasDisplayMode.Grid); break;
            case VirtualKey.C when !control: Compare(CompareSubMode.SideBySide); break;
            case VirtualKey.N when !control: Compare(CompareSubMode.Survey); break;
            case VirtualKey.J when !control: ClippingToggleClick(sender, e); break;
            case VirtualKey.B when !control: ToggleBefore(); break;
            case VirtualKey.H when !control: ToggleBefore(); break;
            case VirtualKey.R when shift && !control && HasPhoto: ToggleDisplay(CanvasDisplayMode.Reference); break;
            case VirtualKey.R when !control: ToggleCrop(); break;
            case VirtualKey.Escape when _workspace.MaskDrawingKind.HasValue:
                _workspace.MaskDrawingKind = null;
                _activeMaskDraft = null;
                RefreshControls();
                RefreshCanvasOverlay();
                QueueRender();
                break;
            case VirtualKey.Escape when _workspace.StraightenLineMode: SetStraightenLineMode(false); break;
            case VirtualKey.Escape when _workspace.UprightGuideMode: SetUprightGuideMode(false); break;
            case VirtualKey.Escape when _workspace.CropMode: EndCrop(accept: false); break;
            case VirtualKey.Escape when _workspace.DisplayMode != CanvasDisplayMode.Single: SwitchDisplay(CanvasDisplayMode.Single); break;
            case VirtualKey.Enter when _workspace.CropMode: EndCrop(accept: true); break;
            case VirtualKey.Left when !control && !shift && !_workspace.CropMode: StepVisiblePhoto(-1); break;
            case VirtualKey.Right when !control && !shift && !_workspace.CropMode: StepVisiblePhoto(1); break;
            case >= VirtualKey.Number0 and <= VirtualKey.Number5 when !control && !shift && HasPhoto:
                UpdatePhotoMarks(photo => photo.Rating = e.Key - VirtualKey.Number0);
                break;
            case VirtualKey.Number6 when !control && !shift && HasPhoto:
                UpdatePhotoMarks(photo => photo.ColorLabel = ColorLabel.Red);
                break;
            case VirtualKey.Number7 when !control && !shift && HasPhoto:
                UpdatePhotoMarks(photo => photo.ColorLabel = ColorLabel.Yellow);
                break;
            case VirtualKey.Number8 when !control && !shift && HasPhoto:
                UpdatePhotoMarks(photo => photo.ColorLabel = ColorLabel.Green);
                break;
            case VirtualKey.Number9 when !control && !shift && HasPhoto:
                UpdatePhotoMarks(photo => photo.ColorLabel = ColorLabel.Blue);
                break;
            case VirtualKey.P when !control:
                UpdatePhotoMarks(photo => { photo.Picked = !photo.Picked; photo.Rejected = false; });
                break;
            case VirtualKey.X when !control:
                UpdatePhotoMarks(photo => { photo.Rejected = !photo.Rejected; photo.Picked = false; });
                break;
            default: return;
        }
        e.Handled = true;
    }

    private void UpdatePhotoMarks(Action<PhotoItem> update)
    {
        if (_workspace.CurrentItem is not { } photo || _workspace.CropMode) return;
        update(photo);
        _workspace.SaveCurrentSidecar();
        RefreshControls();
        RefreshBrowser();
        RefreshDisplayMode();
        ReportSaveFailure();
    }
}
