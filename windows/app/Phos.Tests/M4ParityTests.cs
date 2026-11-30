using System.Text;
using Phos.Core.Models;
using Phos.Core.Services;
using Xunit;

namespace Phos.Tests;

public sealed class M4ParityTests
{
    private static string FindRepoRoot()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir != null)
        {
            if (File.Exists(Path.Combine(dir.FullName, "assets", "Localization", "en.json")))
                return dir.FullName;
            dir = dir.Parent;
        }
        throw new DirectoryNotFoundException("Could not locate Phos-Windows repository root");
    }

    [Fact]
    public void LocalizationCatalogHasFullCoverageAndTemplateRules()
    {
        string enPath = Path.Combine(FindRepoRoot(), "assets", "Localization", "en.json");
        Assert.True(File.Exists(enPath));

        var loc = new LocalizationService();
        loc.LoadFromPath(enPath);
        Assert.True(loc.EnglishCatalog.Count >= 1000, $"Expected >= 1000 localization keys, found {loc.EnglishCatalog.Count}");

        loc.SelectLanguage("en");
        Assert.Equal("Undo", loc.Translate("撤销"));
        Assert.Equal("Crop", loc.Translate("裁剪"));
    }

    [Fact]
    public void XmpSidecarRejectsXxePayloadsAndScalesPresets0To200Percent()
    {
        const string xxePayload = """
            <?xml version="1.0" encoding="utf-8"?>
            <!DOCTYPE foo [ <!ENTITY xxe SYSTEM "file:///C:/Windows/win.ini"> ]>
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description rdf:about="" /></rdf:RDF></x:xmpmeta>
            """;
        Assert.Null(XmpSidecar.Parse(Encoding.UTF8.GetBytes(xxePayload)));

        const string lrPresetXmp = """
            <x:xmpmeta xmlns:x="adobe:ns:meta/">
              <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
                <rdf:Description rdf:about=""
                  xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
                  crs:Exposure2012="+0.50"
                  crs:Contrast2012="20"
                  crs:Saturation="-10" />
              </rdf:RDF>
            </x:xmpmeta>
            """;
        var parsed = XmpSidecar.Parse(Encoding.UTF8.GetBytes(lrPresetXmp));
        Assert.NotNull(parsed);
        var half = parsed!.Params.Scaled(0.0);
        Assert.Equal(0.0, half.Exposure, 5);
        Assert.Equal(0.0, half.Contrast, 5);

        var doubled = parsed.Params.Scaled(2.0);
        Assert.Equal(1.0, doubled.Exposure, 5);
        Assert.Equal(40.0, doubled.Contrast, 5);
        Assert.Equal(-20.0, doubled.Saturation, 5);
    }

    [Fact]
    public void SemanticSearchExpandsBilingualConceptsStripsStopWordsAndGroupsBursts()
    {
        var item = new PhotoItem { FilePath = @"C:\Photos\IMG_1024.ARW" };
        var metrics = new PhotoCullMetrics
        {
            OverallScore = 82,
            FeatureHex = "0F0F0F0F0F0F0F0F",
            Tags = ["sunset", "landscape"]
        };

        Assert.True(SemanticSearchService.Matches(item, metrics, "a photo of 夕阳"));
        Assert.True(SemanticSearchService.Matches(item, metrics, "风光"));
        Assert.False(SemanticSearchService.Matches(item, metrics, "人像"));

        var burst2 = new PhotoItem { FilePath = @"C:\Photos\IMG_1025.ARW" };
        var metrics2 = new PhotoCullMetrics
        {
            OverallScore = 91,
            FeatureHex = "0F0F0F0F0F0F0F0E" // Hamming distance 1 <= 10
        };
        var dict = new Dictionary<Guid, PhotoCullMetrics>
        {
            [item.Id] = metrics,
            [burst2.Id] = metrics2
        };
        SemanticSearchService.MarkBurstBest([item, burst2], dict);
        Assert.False(metrics.IsBurstBest);
        Assert.True(metrics2.IsBurstBest);
    }

    [Fact]
    public void NativePhotoPlannerCreatesExpectedDeltasAndPortraitSkyMasks()
    {
        var baseline = new EditParams();
        var plan = NativePhotoPlanner.Suggest("胶片复古暖调人像与蓝天夜景降噪", baseline);

        Assert.True(plan.Edits.Temperature > 0);
        Assert.True(plan.Edits.Grain >= 20);
        Assert.True(plan.Edits.AiDenoise >= 40);
        Assert.Contains(plan.Edits.Masks, m => m.Kind == MaskKind.FaceSkin);
        Assert.Contains(plan.Edits.Masks, m => m.Kind == MaskKind.Sky);
        Assert.NotEmpty(plan.Summary);
    }

    [Fact]
    public void PointColorSwatchGuidSurvivesCloneAndJsonRoundTrip()
    {
        var swatch = new PointColorSwatch
        {
            Name = "Skin",
            SampleRGB = [0.6, 0.4, 0.3],
            HueShift = 12,
            ChromaShift = -15,
            LumaShift = 8
        };
        var p = new EditParams { PointColors = [swatch] };
        var roundTripped = EditParams.FromJson(p.ToJson());

        var restored = Assert.Single(roundTripped.PointColors);
        Assert.Equal(swatch.Id, restored.Id);
        Assert.Equal(swatch.HueShift, restored.HueShift);
        Assert.Equal(swatch.Id, swatch.Clone().Id);
    }

    [Fact]
    public void OptionalOnnxModelCatalogExposesAllFiveSlots()
    {
        Assert.Equal(5, OptionalOnnxModel.AllSlots.Length);
        Assert.Contains(OptionalOnnxModel.AllSlots, m => m.FileName == "superRes.onnx");
        Assert.Contains(OptionalOnnxModel.AllSlots, m => m.FileName == "depth-anything-v2-small.onnx");
        Assert.Contains(OptionalOnnxModel.AllSlots, m => m.FileName == "lama_fp32.onnx");
        Assert.Contains(OptionalOnnxModel.AllSlots, m => m.FileName == "skyseg.onnx");
        Assert.Contains(OptionalOnnxModel.AllSlots, m => m.FileName == "denoise.onnx");
    }
}
