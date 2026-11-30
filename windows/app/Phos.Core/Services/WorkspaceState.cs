using Phos.Core.Models;
using System.Text;
using System.Text.Json;

namespace Phos.Core.Services;

public sealed class PhotoItem
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public string FilePath { get; set; } = string.Empty;
    public int Rating { get; set; }
    public bool Picked { get; set; }
    public ColorLabel ColorLabel { get; set; } = ColorLabel.None;
    public bool Rejected { get; set; }
    public Guid? VirtualCopyId { get; set; }
    public string? VirtualCopyName { get; set; }
    public List<string> Keywords { get; set; } = new();
    public string CameraModel { get; set; } = string.Empty;
    public string LensModel { get; set; } = string.Empty;
    public double Iso { get; set; }
    public double ShutterSeconds { get; set; }
    public double Aperture { get; set; }
    public double FocalLengthMm { get; set; }

    public bool IsVirtualCopy => VirtualCopyId.HasValue;
    public string FileName => Path.GetFileName(FilePath);
    public string BaseName => Path.GetFileNameWithoutExtension(FilePath);
    public string ExtensionUpper => Path.GetExtension(FilePath).TrimStart('.').ToUpperInvariant();
    public string DisplayName => !string.IsNullOrWhiteSpace(VirtualCopyName)
        ? $"{BaseName} [{VirtualCopyName}]"
        : BaseName;
}

public enum WorkspaceMode
{
    Immersive,
    Filmstrip
}

public enum CanvasViewMode
{
    Automatic,
    Fit,
    Fill,
    Manual
}

public enum CanvasDisplayMode
{
    Single,
    Grid,
    Compare,
    Reference
}

public enum CompareSubMode
{
    SideBySide,
    Survey,
    BeforeAfter
}

public enum CullingFilter
{
    All,
    BestShots,
    EyesClosed,
    Blurry,
    Bursts
}

public sealed class PhotoCullMetrics
{
    public double SharpnessScore { get; set; }
    public double ExposureScore { get; set; }
    public double OverallScore { get; set; }
    public bool EyesClosed { get; set; }
    public bool IsBlurry { get; set; }
    public bool IsBurstBest { get; set; }
    public List<string> Tags { get; set; } = new();
    public string OcrText { get; set; } = string.Empty;
    public string FeatureHex { get; set; } = string.Empty;
    public float[]? ColorHist { get; set; }
    public float[]? ClipEmbedding { get; set; }
}

public sealed class AppPreferences
{
    public string Appearance { get; set; } = "system"; // system | light | dark
    public string Language { get; set; } = "system";   // system | zh-Hans | en
    public string WorkspaceMode { get; set; } = "immersive";
    public bool BrowserVisible { get; set; } = true;
    public bool InspectorVisible { get; set; } = true;
    public double BrowserWidth { get; set; } = 212;
    public double InspectorWidth { get; set; } = 264;
    public bool AutoSyncXmp { get; set; }
    public bool EdrEnabled { get; set; } = true;
    public string ExportDirectory { get; set; } = string.Empty;

    public static AppPreferences Load()
    {
        try
        {
            if (File.Exists(AppPaths.SettingsFilePath))
            {
                var json = File.ReadAllText(AppPaths.SettingsFilePath, Encoding.UTF8);
                var prefs = JsonSerializer.Deserialize<AppPreferences>(json, PhosJson.SerializerOptions);
                if (prefs != null) return prefs;
            }
        }
        catch { }
        return new AppPreferences();
    }

    public void Save()
    {
        try
        {
            var dir = Path.GetDirectoryName(AppPaths.SettingsFilePath);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            var json = JsonSerializer.Serialize(this, PhosJson.PrettyOptions);
            File.WriteAllText(AppPaths.SettingsFilePath, json, new UTF8Encoding(false));
        }
        catch { }
    }
}

public sealed class WorkspaceStateModel
{
    public static readonly HashSet<string> SupportedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".arw", ".cr2", ".cr3", ".nef", ".nrw", ".raf", ".orf", ".rw2", ".dng", ".pef", ".erf", ".sr2", ".srf", ".srw",
        ".jpg", ".jpeg", ".png", ".tif", ".tiff", ".heic", ".heif", ".hif", ".avif", ".bmp", ".webp"
    };

    public AppPreferences Preferences { get; } = AppPreferences.Load();
    public HistoryStack History { get; } = new();

    public string? FolderPath { get; set; }
    public List<PhotoItem> Items { get; } = new();
    public int CurrentIndex { get; set; } = -1;
    public HashSet<Guid> SelectedPhotoIds { get; } = new();
    public EditParams Params { get; set; } = new();
    public EditParams? CopiedParams { get; set; }
    public string CopiedFromName { get; set; } = string.Empty;
    public List<EditSnapshot> Snapshots { get; } = new();
    public List<VirtualCopy> VirtualCopies { get; } = new();
    public Dictionary<Guid, PhotoCullMetrics> CullMetrics { get; } = new();

    public int FilterRating { get; set; }
    public bool FilterPicked { get; set; }
    public ColorLabel? FilterColorLabel { get; set; }
    public bool HideRejected { get; set; }
    public string? FilterCamera { get; set; }
    public string? FilterLens { get; set; }
    public CullingFilter CullingFilter { get; set; } = CullingFilter.All;
    public string SearchText { get; set; } = string.Empty;
    public bool IncludeSubfolders { get; set; }

    public WorkspaceMode Mode { get; set; } = WorkspaceMode.Immersive;
    public CanvasViewMode ViewMode { get; set; } = CanvasViewMode.Automatic;
    public CanvasDisplayMode DisplayMode { get; set; } = CanvasDisplayMode.Single;
    public CompareSubMode CompareSubMode { get; set; } = CompareSubMode.SideBySide;
    public Guid? ComparePrimaryId { get; set; }
    public string? ReferencePhotoPath { get; set; }

    public InspectorCategory Category { get; set; } = InspectorCategory.Light;
    public bool FullResPreview { get; set; }
    public bool OneToOne { get; set; }
    public bool ShowBefore { get; set; }
    public bool SplitComparison { get; set; }
    public double SplitPosition { get; set; } = 0.5;
    public bool ShowClippingWarning { get; set; }
    public bool EdrEnabled { get; set; } = true;
    public bool CropMode { get; set; }
    public bool StraightenLineMode { get; set; }
    public bool UprightGuideMode { get; set; }
    public bool ConstrainRotateCrop { get; set; } = true;
    public string CropAspectPresetId { get; set; } = "free";
    public double? CropAspectRatio { get; set; }
    public bool CropAspectLocked { get; set; }
    public bool IsInteractiveDraft { get; set; }
    public bool LevelDragging { get; set; }

    public bool SoftProofEnabled { get; set; }
    public string SoftProofProfileId { get; set; } = "sRGB";
    public string SoftProofCustomIccPath { get; set; } = string.Empty;
    public int SoftProofIntent { get; set; } = 0; // 0=perceptual, 1=relativeColorimetric
    public bool SoftProofSimulatePaper { get; set; }
    public bool SoftProofGamutWarning { get; set; }

    public bool WhiteBalancePicker { get; set; }
    public bool PointColorPicker { get; set; }
    public Guid? LocalPointColorMaskId { get; set; }
    public bool RetouchActive { get; set; }
    public bool ShowMaskOverlay { get; set; }
    public MaskTool MaskTool { get; set; } = MaskTool.Position;
    public MaskKind? MaskDrawingKind { get; set; }
    public double BrushRadius { get; set; } = 0.05;
    public double BrushFeather { get; set; } = 0.5;
    public bool BrushAutoMask { get; set; }
    public bool LensGrid { get; set; }
    public bool LensCompare { get; set; }
    public Guid? SelectedMaskId { get; set; }
    public Guid? SelectedMaskComponentId { get; set; }
    public Guid? SelectedRetouchSpotId { get; set; }
    public Guid? ActivePointColorSwatchId { get; set; }
    public List<Guid>? SimilarPhotoOrder { get; set; }
    public bool SidecarReadFailed { get; private set; }
    public bool LastSaveFailed { get; private set; }

    public double AutoToneStrength { get; set; } = 1.0;
    public string AutoToneScene { get; set; } = "other";
    public double AutoToneConfidence { get; set; }
    public EditParams? AutoToneBaseline { get; set; }
    public EditParams? AutoToneDelta { get; set; }

    public PhotoItem? CurrentItem =>
        CurrentIndex >= 0 && CurrentIndex < Items.Count ? Items[CurrentIndex] : null;

    /// <summary>
    /// Mask-related UI (red selection overlay, gradient handles/guides, canvas mask interactions, and mask badges)
    /// must ONLY be shown while the user is actively inside the Masks inspector category with the inspector visible.
    /// </summary>
    public bool IsMaskUiVisible(bool hasPhoto) =>
        hasPhoto &&
        Preferences.InspectorVisible &&
        Category == InspectorCategory.Masks &&
        DisplayMode == CanvasDisplayMode.Single &&
        !CropMode &&
        !ShowBefore;

    public void ClearTransientMaskModes()
    {
        MaskDrawingKind = null;
        MaskTool = MaskTool.Position;
        if (LocalPointColorMaskId.HasValue)
        {
            LocalPointColorMaskId = null;
            PointColorPicker = false;
        }
    }

    public IReadOnlyList<int> VisibleIndices
    {
        get
        {
            var q = SearchText.Trim();
            var queryGroups = string.IsNullOrEmpty(q) ? Array.Empty<string[]>() : SemanticSearchService.ExpandQueryGroups(q);
            var list = new List<int>();
            for (int i = 0; i < Items.Count; i++)
            {
                var it = Items[i];
                CullMetrics.TryGetValue(it.Id, out var cm);
                bool cullOk = CullingFilter switch
                {
                    CullingFilter.All => true,
                    CullingFilter.BestShots => cm != null && !cm.EyesClosed && !cm.IsBlurry && (cm.OverallScore >= 60 || cm.IsBurstBest),
                    CullingFilter.EyesClosed => cm?.EyesClosed == true,
                    CullingFilter.Blurry => cm?.IsBlurry == true,
                    CullingFilter.Bursts => cm?.IsBurstBest == true,
                    _ => true
                };
                if (!cullOk) continue;
                if (FilterRating > 0 && it.Rating < FilterRating) continue;
                if (FilterPicked && !it.Picked) continue;
                if (FilterColorLabel.HasValue && it.ColorLabel != FilterColorLabel.Value) continue;
                if (HideRejected && it.Rejected) continue;
                if (!string.IsNullOrEmpty(FilterCamera) && !string.Equals(it.CameraModel, FilterCamera, StringComparison.Ordinal)) continue;
                if (!string.IsNullOrEmpty(FilterLens) && !string.Equals(it.LensModel, FilterLens, StringComparison.Ordinal)) continue;

                if (queryGroups.Count > 0)
                {
                    if (!SemanticSearchService.Matches(it, cm, queryGroups)) continue;
                }
                list.Add(i);
            }
            if (SimilarPhotoOrder is { Count: > 0 } simOrder)
            {
                var rank = new Dictionary<Guid, int>(simOrder.Count);
                for (int r = 0; r < simOrder.Count; r++) rank[simOrder[r]] = r;
                list.Sort((a, b) =>
                {
                    int ra = rank.TryGetValue(Items[a].Id, out var va) ? va : int.MaxValue;
                    int rb = rank.TryGetValue(Items[b].Id, out var vb) ? vb : int.MaxValue;
                    return ra != rb ? ra.CompareTo(rb) : a.CompareTo(b);
                });
            }
            return list;
        }
    }

    public int LoadFolder(string folderPath)
    {
        var options = new EnumerationOptions { RecurseSubdirectories = IncludeSubfolders, IgnoreInaccessible = true };
        var paths = Directory.EnumerateFiles(folderPath, "*", options).Order(StringComparer.OrdinalIgnoreCase);
        return LoadFiles(paths, folderPath);
    }

    public int LoadFiles(IEnumerable<string> paths, string? folderPath = null)
    {
        var files = paths.Where(f => SupportedExtensions.Contains(Path.GetExtension(f)))
            .Distinct(StringComparer.OrdinalIgnoreCase).ToArray();
        FolderPath = folderPath;
        Items.Clear();
        SelectedPhotoIds.Clear();
        CullMetrics.Clear();
        FilterColorLabel = null;
        FilterCamera = null;
        FilterLens = null;
        HideRejected = false;
        SimilarPhotoOrder = null;
        ComparePrimaryId = null;

        foreach (var file in files) AddFile(file);

        SelectIndex(Items.Count > 0 ? 0 : -1);
        return Items.Count;
    }

    public int AppendFile(string file)
    {
        if (!SupportedExtensions.Contains(Path.GetExtension(file))) return -1;
        int existing = Items.FindIndex(photo => !photo.IsVirtualCopy &&
            string.Equals(photo.FilePath, file, StringComparison.OrdinalIgnoreCase));
        return existing >= 0 ? existing : AddFile(file);
    }

    private int AddFile(string file)
    {
        int index = Items.Count;
        var load = SidecarStore.Load(file);
        var sc = load.Sidecar;
        var xmp = !load.Exists ? XmpSidecar.Read(file) : null;

        Items.Add(new PhotoItem
        {
            FilePath = file,
            Rating = xmp?.Rating ?? sc.Rating,
            Picked = xmp?.Picked ?? sc.Picked,
            ColorLabel = xmp?.ColorLabel ?? sc.ColorLabel,
            Rejected = xmp?.Rejected ?? sc.Rejected,
            Keywords = xmp?.Keywords ?? new List<string>(sc.Keywords)
        });

        foreach (var vc in sc.VirtualCopies)
        {
            Items.Add(new PhotoItem
            {
                FilePath = file,
                VirtualCopyId = vc.Id,
                VirtualCopyName = vc.Name,
                Rating = vc.Rating,
                Picked = vc.Picked,
                ColorLabel = vc.ColorLabel,
                Rejected = vc.Rejected,
                Keywords = new List<string>(vc.Keywords)
            });
        }
        return index;
    }

    public void SelectIndex(int index)
    {
        Snapshots.Clear();
        VirtualCopies.Clear();
        SidecarReadFailed = LastSaveFailed = false;
        SelectedMaskId = SelectedMaskComponentId = ActivePointColorSwatchId = SelectedRetouchSpotId = LocalPointColorMaskId = null;
        MaskDrawingKind = null;
        MaskTool = MaskTool.Position;
        ShowMaskOverlay = false;
        AutoToneBaseline = AutoToneDelta = null;
        AutoToneConfidence = 0.0;
        if (index < 0 || index >= Items.Count)
        {
            CurrentIndex = -1;
            Params = new EditParams();
            History.Reset(Params);
            return;
        }

        CurrentIndex = index;
        var item = Items[index];

        var load = SidecarStore.Load(item.FilePath);
        SidecarReadFailed = load.ReadFailed;
        VirtualCopies.AddRange(load.Sidecar.VirtualCopies);

        if (item.VirtualCopyId is Guid vcId)
        {
            var vc = load.Sidecar.VirtualCopies.FirstOrDefault(v => v.Id == vcId);
            Params = vc?.Params.Clone() ?? new EditParams();
            if (vc != null) Snapshots.AddRange(vc.Snapshots);
        }
        else if (load.Exists && !load.ReadFailed)
        {
            Params = load.Sidecar.Params.Clone();
            Snapshots.AddRange(load.Sidecar.Snapshots);
        }
        else
        {
            var xmp = XmpSidecar.Read(item.FilePath);
            Params = xmp?.Params.Clone() ?? new EditParams();
        }

        SelectedMaskId = Params.Masks.FirstOrDefault()?.Id;
        ActivePointColorSwatchId = Params.PointColors.FirstOrDefault()?.Id;
        History.Reset(Params);
    }

    public void CommitParams(EditParams next)
    {
        Params = next.Clone();
        History.Push(Params);
        SaveCurrentSidecar();
    }

    /// <summary>Unified post-AI candidate application (v4.8.0 parity): clears conflicting tools/overlays and commits cleanly.</summary>
    public bool ApplyAiCandidate(EditParams candidate)
    {
        bool geometryChanged =
            Math.Abs(candidate.CropX - Params.CropX) > 1e-4 ||
            Math.Abs(candidate.CropY - Params.CropY) > 1e-4 ||
            Math.Abs(candidate.CropW - Params.CropW) > 1e-4 ||
            Math.Abs(candidate.CropH - Params.CropH) > 1e-4 ||
            candidate.Rotation != Params.Rotation ||
            candidate.Flipped != Params.Flipped ||
            Math.Abs(candidate.Straighten - Params.Straighten) > 1e-4 ||
            Math.Abs(candidate.PerspectiveV - Params.PerspectiveV) > 1e-4 ||
            Math.Abs(candidate.PerspectiveH - Params.PerspectiveH) > 1e-4 ||
            candidate.UprightGuides.Count != Params.UprightGuides.Count;

        ShowBefore = false;
        SplitComparison = false;
        CropMode = false;
        StraightenLineMode = false;
        UprightGuideMode = false;
        LensCompare = false;
        WhiteBalancePicker = false;
        PointColorPicker = false;
        AutoToneBaseline = null;
        AutoToneDelta = null;

        CommitParams(candidate);
        return geometryChanged;
    }

    /// <summary>Applies a LUT/CLUT selection (v4.8.0 parity): resets near-zero strength to 1.0 and clears comparison/upright overlays.</summary>
    public void ApplyClut(string clutName)
    {
        var next = Params.Clone();
        next.ClutName = clutName ?? string.Empty;
        if (!string.IsNullOrEmpty(next.ClutName) && next.ClutStrength <= 0.001)
            next.ClutStrength = 1.0;
        ShowBefore = false;
        UprightGuideMode = false;
        CommitParams(next);
    }

    public void ApplyFilmPrintPreset(FilmPrintPreset preset)
    {
        var next = Params.Clone();
        next.FilmPrintPreset = preset;
        if (preset != FilmPrintPreset.None && next.FilmPrintStrength <= 0.001)
            next.FilmPrintStrength = 1.0;
        ShowBefore = false;
        UprightGuideMode = false;
        CommitParams(next);
    }

    public bool RenameVirtualCopy(Guid virtualCopyId, string newName)
    {
        var trimmed = newName.Trim();
        if (string.IsNullOrEmpty(trimmed)) return false;
        var item = Items.FirstOrDefault(p => p.VirtualCopyId == virtualCopyId);
        if (item is null) return false;
        var load = SidecarStore.Load(item.FilePath);
        if (load.ReadFailed) { LastSaveFailed = true; return false; }
        var vc = load.Sidecar.VirtualCopies.FirstOrDefault(v => v.Id == virtualCopyId);
        if (vc is null) return false;
        vc.Name = trimmed.Length > 60 ? trimmed[..60] : trimmed;
        if (!SidecarStore.Save(item.FilePath, load.Sidecar, out _)) { LastSaveFailed = true; return false; }
        item.VirtualCopyName = vc.Name;
        var curVc = VirtualCopies.FirstOrDefault(v => v.Id == virtualCopyId);
        if (curVc != null) curVc.Name = vc.Name;
        return true;
    }

    public void PushHistoryOnly()
    {
        History.Push(Params);
        SaveCurrentSidecar();
    }

    public bool Undo()
    {
        var prev = History.Undo();
        if (prev is null) return false;
        Params = prev;
        SaveCurrentSidecar();
        return true;
    }

    public bool Redo()
    {
        var next = History.Redo();
        if (next is null) return false;
        Params = next;
        SaveCurrentSidecar();
        return true;
    }

    public void AddSnapshot(string name)
    {
        if (CurrentItem is null || string.IsNullOrWhiteSpace(name)) return;
        Snapshots.Add(new EditSnapshot { Name = name.Trim(), Params = Params.Clone() });
        SaveCurrentSidecar();
    }

    public bool ReplaceSnapshots(IEnumerable<EditSnapshot> next)
    {
        if (CurrentItem is null) return false;
        var backup = PhosJson.DeepClone(Snapshots);
        Snapshots.Clear();
        Snapshots.AddRange(PhosJson.DeepClone(next.ToList()));
        if (!SaveCurrentSidecar())
        {
            Snapshots.Clear();
            Snapshots.AddRange(backup);
            return false;
        }
        return true;
    }

    public PhotoItem? CreateVirtualCopy()
    {
        if (CurrentItem is null) return null;
        var baseItem = CurrentItem;
        var load = SidecarStore.Load(baseItem.FilePath);
        if (load.ReadFailed)
        {
            LastSaveFailed = true;
            return null;
        }
        if (!load.Exists && XmpSidecar.Read(baseItem.FilePath) is { } xmp)
        {
            load.Sidecar.Params = xmp.Params.Clone();
            load.Sidecar.Rating = xmp.Rating;
            load.Sidecar.Picked = xmp.Picked;
            load.Sidecar.Rejected = xmp.Rejected;
            load.Sidecar.ColorLabel = xmp.ColorLabel;
            load.Sidecar.Keywords = new List<string>(xmp.Keywords);
        }
        int nextNum = load.Sidecar.VirtualCopies.Count + 1;
        var vc = new VirtualCopy
        {
            Id = Guid.NewGuid(),
            Name = $"副本 {nextNum}",
            Rating = baseItem.Rating,
            Picked = baseItem.Picked,
            ColorLabel = baseItem.ColorLabel,
            Rejected = baseItem.Rejected,
            Keywords = new List<string>(baseItem.Keywords),
            Params = Params.Clone(),
            Snapshots = PhosJson.DeepClone(Snapshots)
        };
        load.Sidecar.VirtualCopies.Add(vc);
        if (!SidecarStore.Save(baseItem.FilePath, load.Sidecar, out _))
        {
            LastSaveFailed = true;
            return null;
        }

        var newItem = new PhotoItem
        {
            FilePath = baseItem.FilePath,
            VirtualCopyId = vc.Id,
            VirtualCopyName = vc.Name,
            Rating = vc.Rating,
            Picked = vc.Picked,
            ColorLabel = vc.ColorLabel,
            Rejected = vc.Rejected,
            Keywords = new List<string>(vc.Keywords),
            CameraModel = baseItem.CameraModel,
            LensModel = baseItem.LensModel
        };
        int insertIdx = CurrentIndex + 1;
        Items.Insert(insertIdx, newItem);
        SelectIndex(insertIdx);
        return newItem;
    }

    public bool DeleteCurrentVirtualCopy()
    {
        if (CurrentItem is not { IsVirtualCopy: true, VirtualCopyId: Guid vcId }) return false;
        var filePath = CurrentItem.FilePath;
        var load = SidecarStore.Load(filePath);
        if (load.ReadFailed)
        {
            LastSaveFailed = true;
            return false;
        }
        load.Sidecar.VirtualCopies.RemoveAll(v => v.Id == vcId);
        if (!SidecarStore.Save(filePath, load.Sidecar, out _))
        {
            LastSaveFailed = true;
            return false;
        }
        int removeIdx = CurrentIndex;
        Items.RemoveAt(removeIdx);
        SelectIndex(Math.Min(removeIdx, Items.Count - 1));
        return true;
    }

    public bool SaveCurrentSidecar()
    {
        if (CurrentItem is null) return false;
        var item = CurrentItem;
        var load = SidecarStore.Load(item.FilePath);
        if (SidecarReadFailed || load.ReadFailed)
        {
            LastSaveFailed = true;
            return false;
        }
        var sc = load.Sidecar;

        if (item.VirtualCopyId is Guid vcId)
        {
            var idx = sc.VirtualCopies.FindIndex(v => v.Id == vcId);
            var vc = new VirtualCopy
            {
                Id = vcId,
                Created = idx >= 0 ? sc.VirtualCopies[idx].Created : PhosJson.NowAppleDate(),
                Name = item.VirtualCopyName ?? "副本",
                Rating = item.Rating,
                Picked = item.Picked,
                ColorLabel = item.ColorLabel,
                Rejected = item.Rejected,
                Keywords = new List<string>(item.Keywords),
                Params = Params.Clone(),
                Snapshots = PhosJson.DeepClone(Snapshots)
            };
            if (idx >= 0) sc.VirtualCopies[idx] = vc;
            else sc.VirtualCopies.Add(vc);
        }
        else
        {
            sc.Rating = item.Rating;
            sc.Picked = item.Picked;
            sc.ColorLabel = item.ColorLabel;
            sc.Rejected = item.Rejected;
            sc.Keywords = new List<string>(item.Keywords);
            sc.Params = Params.Clone();
            sc.Snapshots = PhosJson.DeepClone(Snapshots);
        }

        bool ok = SidecarStore.Save(item.FilePath, sc, out _);
        if (ok && Preferences.AutoSyncXmp && !item.IsVirtualCopy)
        {
            ok = XmpSidecar.Write(item.FilePath, new XmpMetadata
            {
                Rating = item.Rating,
                Picked = item.Picked,
                Rejected = item.Rejected,
                ColorLabel = item.ColorLabel,
                Keywords = new List<string>(item.Keywords),
                Params = Params.Clone()
            }, out _);
        }
        LastSaveFailed = !ok;
        return ok;
    }

    /// <summary>Persists Rating/Picked/Rejected/ColorLabel/Keywords for ANY photo item (including non-current and virtual copies).</summary>
    public bool SaveItemMetadataSidecar(PhotoItem item)
    {
        if (item == CurrentItem) return SaveCurrentSidecar();
        var load = SidecarStore.Load(item.FilePath);
        if (load.ReadFailed)
        {
            LastSaveFailed = true;
            return false;
        }
        var sc = load.Sidecar;
        if (item.VirtualCopyId is Guid vcId)
        {
            var vc = sc.VirtualCopies.FirstOrDefault(v => v.Id == vcId);
            if (vc is null) return false;
            vc.Rating = item.Rating;
            vc.Picked = item.Picked;
            vc.ColorLabel = item.ColorLabel;
            vc.Rejected = item.Rejected;
            vc.Keywords = new List<string>(item.Keywords);
        }
        else
        {
            if (!load.Exists && XmpSidecar.Read(item.FilePath) is { } xmp)
                sc.Params = xmp.Params.Clone();
            sc.Rating = item.Rating;
            sc.Picked = item.Picked;
            sc.ColorLabel = item.ColorLabel;
            sc.Rejected = item.Rejected;
            sc.Keywords = new List<string>(item.Keywords);
        }

        bool ok = SidecarStore.Save(item.FilePath, sc, out _);
        if (ok && Preferences.AutoSyncXmp && !item.IsVirtualCopy)
        {
            ok = XmpSidecar.Write(item.FilePath, new XmpMetadata
            {
                Rating = item.Rating,
                Picked = item.Picked,
                Rejected = item.Rejected,
                ColorLabel = item.ColorLabel,
                Keywords = new List<string>(item.Keywords),
                Params = sc.Params.Clone()
            }, out _);
        }
        if (!ok) LastSaveFailed = true;
        return ok;
    }

    public PointColorSwatch AddPointColorSwatch(double r, double g, double b)
    {
        var sw = new PointColorSwatch
        {
            Id = Guid.NewGuid(),
            Name = $"色板 {Params.PointColors.Count + 1}",
            SampleRGB = new[] { Math.Clamp(r, 0, 1), Math.Clamp(g, 0, 1), Math.Clamp(b, 0, 1) }
        };
        Params.PointColors.Add(sw);
        ActivePointColorSwatchId = sw.Id;
        PushHistoryOnly();
        return sw;
    }

    public bool RemovePointColorSwatch(Guid id)
    {
        int removed = Params.PointColors.RemoveAll(s => s.Id == id);
        if (removed == 0) return false;
        if (ActivePointColorSwatchId == id)
            ActivePointColorSwatchId = Params.PointColors.FirstOrDefault()?.Id;
        PushHistoryOnly();
        return true;
    }

    public void ClearPointColorSwatches()
    {
        if (Params.PointColors.Count == 0) return;
        Params.PointColors.Clear();
        ActivePointColorSwatchId = null;
        PushHistoryOnly();
    }
}
