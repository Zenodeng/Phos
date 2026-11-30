using System.Security.Cryptography;
using System.Text;
using Phos.Core.Models;
using Phos.Core.Services;
using Xunit;

namespace Phos.Tests;

public sealed class V49ParityTests
{
    [Fact]
    public void EditParamsV49WireJsonRoundTripMatchesSwiftSchema()
    {
        var p = new EditParams
        {
            FilmPrintPreset = FilmPrintPreset.NaturalNegative,
            FilmPrintStrength = 0.85,
            FilmPrintLatitude = 20,
            FilmPrintDIR = 35,
            FilmPrintPreFlash = 15,
            FilmPrintWarmth = -12,
            ClutName = "02_富士模拟/Fuji XTrans III - Classic Chrome.png",
            ClutStrength = 0.75,
            ClutHighlightProtect = false,
            RawDecoderMode = RawDecoderMode.AppleRaw,
            LibRawHighlightMode = 2,
            CameraProfileName = "__vivid__",
            CameraProfileAmount = 1.25,
            Straighten = -18.5,
            UprightConstrainCrop = true,
            UprightGuides =
            [
                new UprightGuide { X0 = 0.2, Y0 = 0.1, X1 = 0.24, Y1 = 0.9 },
                new UprightGuide { X0 = 0.8, Y0 = 0.1, X1 = 0.76, Y1 = 0.9 }
            ]
        };

        string json = p.ToJson();
        Assert.Contains("\"filmPrintPreset\":\"naturalNegative\"", json);
        Assert.Contains("\"filmPrintDIR\":35", json);
        Assert.Contains("\"rawDecoderMode\":\"appleRAW\"", json);
        Assert.Contains("\"clutHighlightProtect\":false", json);
        Assert.Contains("\"cameraProfileName\":\"__vivid__\"", json);

        var roundTrip = EditParams.FromJson(json);
        Assert.Equal(p, roundTrip);

        // FilmPrintPreset.None must serialize as empty string "" (Swift parity)
        var defJson = new EditParams().ToJson();
        Assert.Contains("\"filmPrintPreset\":\"\"", defJson);
        Assert.Contains("\"rawDecoderMode\":\"auto\"", defJson);
        Assert.Equal(FilmPrintPreset.None, EditParams.FromJson(defJson).FilmPrintPreset);

        // RawDecoderMode.LibRaw must serialize as "libRaw"
        var lr = new EditParams { RawDecoderMode = RawDecoderMode.LibRaw };
        Assert.Contains("\"rawDecoderMode\":\"libRaw\"", lr.ToJson());
        Assert.Equal(RawDecoderMode.LibRaw, EditParams.FromJson(lr.ToJson()).RawDecoderMode);
    }

    [Fact]
    public void XmpBidirectionalV49RoundTripPreservesUprightDcpCropAngleAndMasks()
    {
        string tmpDir = Path.Combine(Path.GetTempPath(), "phos_v49_xmp_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(tmpDir);
        try
        {
            string fakePhoto = Path.Combine(tmpDir, "DSC0001.ARW");
            File.WriteAllBytes(fakePhoto, [0x00, 0x01]);

            var linearMask = new Mask
            {
                Name = "Sky Grad",
                Kind = MaskKind.Linear,
                X0 = 0.5, Y0 = 0.85, X1 = 0.5, Y1 = 0.35,
                Adjust = new LocalAdjust { Exposure = -0.75, Contrast = 18, Temperature = -12, Clarity = 22 }
            };
            var radialMask = new Mask
            {
                Name = "Subject Pop",
                Kind = MaskKind.Radial,
                X0 = 0.45, Y0 = 0.55, RadiusX = 0.25, RadiusY = 0.35, Feather = 0.6,
                Inverted = true,
                Adjust = new LocalAdjust { Exposure = 0.4, Highlights = -25, Shadows = 30, Saturation = 14 }
            };
            var portraitMask = new Mask
            {
                Name = "Face Skin",
                Kind = MaskKind.FaceSkin,
                Adjust = new LocalAdjust { Texture = -20, Denoise = 15 }
            };

            var meta = new XmpMetadata
            {
                Rating = 4,
                Picked = true,
                ColorLabel = ColorLabel.Green,
                Keywords = ["architecture", "film"],
                Params = new EditParams
                {
                    Exposure = 0.65,
                    Straighten = 6.25,
                    CameraProfileName = "Adobe Vivid",
                    PerspectiveV = -18,
                    PerspectiveH = 9,
                    UprightGuides =
                    [
                        new UprightGuide { X0 = 0.22, Y0 = 0.12, X1 = 0.26, Y1 = 0.88 },
                        new UprightGuide { X0 = 0.78, Y0 = 0.14, X1 = 0.74, Y1 = 0.86 }
                    ],
                    Masks = [linearMask, radialMask, portraitMask]
                }
            };

            Assert.True(XmpSidecar.Write(fakePhoto, meta, out string? err), err);
            string xmpContent = File.ReadAllText(XmpSidecar.XmpPath(fakePhoto), Encoding.UTF8);

            // Lightroom CropAngle sign is opposite Phos Straighten
            Assert.Contains("crs:CropAngle=\"-6.25", xmpContent);
            Assert.Contains("crs:CameraProfile=\"Adobe Vivid\"", xmpContent);
            Assert.Contains("crs:UprightFourSegments0=", xmpContent);
            Assert.Contains("crs:MaskGroupBasedCorrections", xmpContent);

            var readBack = XmpSidecar.Read(fakePhoto);
            Assert.NotNull(readBack);
            Assert.Equal(4, readBack!.Rating);
            Assert.True(readBack.Picked);
            Assert.Equal(ColorLabel.Green, readBack.ColorLabel);
            Assert.Equal(6.25, readBack.Params.Straighten, 2);
            Assert.Equal("Adobe Vivid", readBack.Params.CameraProfileName);
            Assert.Equal(-18, readBack.Params.PerspectiveV, 1);
            Assert.Equal(9, readBack.Params.PerspectiveH, 1);
            Assert.Equal(2, readBack.Params.UprightGuides.Count);
            Assert.Equal(0.22, readBack.Params.UprightGuides[0].X0, 3);
            Assert.Equal(0.12, readBack.Params.UprightGuides[0].Y0, 3);
            Assert.Equal(3, readBack.Params.Masks.Count);
            Assert.Equal(MaskKind.Linear, readBack.Params.Masks[0].Kind);
            Assert.Equal(-0.75, readBack.Params.Masks[0].Adjust.Exposure, 2);
            Assert.Equal(MaskKind.Radial, readBack.Params.Masks[1].Kind);
            Assert.True(readBack.Params.Masks[1].Inverted);
            Assert.Equal(MaskKind.FaceSkin, readBack.Params.Masks[2].Kind);
            Assert.Equal(-20, readBack.Params.Masks[2].Adjust.Texture, 1);
        }
        finally
        {
            if (Directory.Exists(tmpDir)) Directory.Delete(tmpDir, true);
        }
    }

    [Fact]
    public void CropGeometryMathAndHitTestingWorkAccurately()
    {
        var full = CropGeometryMath.InscribedCrop(6000, 4000, 0.0);
        Assert.Equal(0.0, full.X, 4);
        Assert.Equal(1.0, full.W, 4);
        Assert.Equal(1.0, full.H, 4);

        var rot10 = CropGeometryMath.InscribedCrop(6000, 4000, 10.0);
        Assert.True(rot10.W < 0.90 && rot10.W > 0.70);
        Assert.True(rot10.H < 0.90 && rot10.H > 0.60);
        Assert.Equal(0.5, rot10.X + rot10.W * 0.5, 4);
        Assert.Equal(0.5, rot10.Y + rot10.H * 0.5, 4);
        Assert.True(CropGeometryMath.IsAutoTrimCrop(rot10.X, rot10.Y, rot10.W, rot10.H, 6000, 4000, 10.0));

        // 1:1 centered rect inside 3:2 image
        var sq = CropGeometryMath.CenteredAspectRect(6000, 4000, 1.0);
        Assert.Equal(2.0 / 3.0, sq.W, 3);
        Assert.Equal(1.0, sq.H, 3);

        // Outer frame hit-test returns "rotate", corner returns "tl", inside returns "move"
        Assert.Equal("rotate", CropHitTesting.HitRole(10, 10, 100, 100, 200, 150));
        Assert.Equal("tl", CropHitTesting.HitRole(102, 102, 100, 100, 200, 150));
        Assert.Equal("move", CropHitTesting.HitRole(200, 175, 100, 100, 200, 150));
    }

    [Fact]
    public void LocalPhotoAiAdapterPriorityAndManifestVerification()
    {
        string tmp = Path.Combine(Path.GetTempPath(), "phos_v49_ai_" + Guid.NewGuid().ToString("N"));
        string envDir = Path.Combine(tmp, "env");
        string userDir = Path.Combine(tmp, "user");
        string prepDir = Path.Combine(tmp, "prep");
        string bundDir = Path.Combine(tmp, "bund");
        Directory.CreateDirectory(envDir);
        Directory.CreateDirectory(userDir);
        Directory.CreateDirectory(prepDir);
        Directory.CreateDirectory(bundDir);

        try
        {
            byte[] fakeGguf = Encoding.ASCII.GetBytes("GGUF\x03\x00\x00\x00fake-lora-weights-payload");
            string sha = Convert.ToHexString(SHA256.HashData(fakeGguf));

            File.WriteAllBytes(Path.Combine(prepDir, "phos-p2-f32.gguf"), fakeGguf);
            File.WriteAllBytes(Path.Combine(userDir, "phos-e1-qat.gguf"), fakeGguf);
            File.WriteAllText(Path.Combine(userDir, "manifest.json"),
                $"{{\"name\":\"E1 QAT\",\"version\":\"4.9.1\",\"productionEligible\":true,\"adapterGgufSHA256\":\"{sha}\"}}");

            // User hot-loaded adapter beats Prepared dir and verifies SHA-256
            var res = LocalPhotoAi.ResolveAdapter(envOverridePath: "", userAdapterDir: userDir, preparedDir: prepDir, bundledDir: bundDir);
            Assert.Equal("user", res.Source);
            Assert.Equal("E1 QAT", res.DisplayName);
            Assert.True(res.Verified);

            // Env override beats user dir
            string envFile = Path.Combine(envDir, "custom.gguf");
            File.WriteAllBytes(envFile, fakeGguf);
            var envRes = LocalPhotoAi.ResolveAdapter(envOverridePath: envFile, userAdapterDir: userDir, preparedDir: prepDir, bundledDir: bundDir);
            Assert.Equal("env", envRes.Source);
            Assert.Equal(envFile, envRes.AdapterPath);

            // Non-production research manifest must throw
            File.WriteAllText(Path.Combine(userDir, "manifest.json"), "{\"productionEligible\":false}");
            Assert.Throws<InvalidOperationException>(() =>
                LocalPhotoAi.ResolveAdapter(envOverridePath: "", userAdapterDir: userDir, preparedDir: prepDir, bundledDir: bundDir));

            // Bad SHA-256 must throw
            File.WriteAllText(Path.Combine(userDir, "manifest.json"),
                "{\"productionEligible\":true,\"adapterGgufSHA256\":\"0000000000000000000000000000000000000000000000000000000000000000\"}");
            Assert.Throws<InvalidOperationException>(() =>
                LocalPhotoAi.ResolveAdapter(envOverridePath: "", userAdapterDir: userDir, preparedDir: prepDir, bundledDir: bundDir));
        }
        finally
        {
            if (Directory.Exists(tmp)) Directory.Delete(tmp, true);
        }
    }

    [Fact]
    public void LocalPhotoAiGuardrailsAndExpandedPlanParsing()
    {
        // Generative / impossible requests must be rejected cleanly
        Assert.Throws<InvalidOperationException>(() => LocalPhotoAi.ValidateCapabilityRequest("帮我把天空换成星空"));
        Assert.Throws<InvalidOperationException>(() => LocalPhotoAi.ValidateCapabilityRequest("帮我把背景换掉换成海滩"));
        Assert.Throws<InvalidOperationException>(() => LocalPhotoAi.ValidateCapabilityRequest("请移除路人并自动补齐背景"));
        Assert.Throws<InvalidOperationException>(() => LocalPhotoAi.ValidateExplicitNumericRequest("把曝光设置为 +9 EV"));

        var baseline = new EditParams { Exposure = 0.2, Contrast = 10, Saturation = 5 };

        // Full expanded plan: sliders + curves + HSL + grading + masks
        string validPlan = """
        {
          "summary": "压暗天空并微调人像肤色暖感",
          "adjustments": { "exposure": 0.5, "temperature": 8 },
          "curves": { "rgb": [[0, 0.02], [0.5, 0.52], [1, 0.98]] },
          "hsl": { "blue": { "hue": -8, "sat": 12, "lum": -10 } },
          "grading": { "shadows": { "hue": 220, "sat": 12, "lum": -4 } },
          "masks": [
            {
              "kind": "linear",
              "name": "压暗天空",
              "brightness": "darken",
              "geometry": { "x0": 0.5, "y0": 0.9, "x1": 0.5, "y1": 0.4 },
              "adjustments": { "exposure": -0.6, "dehaze": 15 }
            }
          ]
        }
        """;

        var suggestion = LocalPhotoAi.ParseSuggestion(validPlan, baseline, "稍微提亮一点并压暗天空");
        Assert.Equal(0.5, suggestion.Edits.Exposure, 3);
        Assert.Equal(8.0, suggestion.Edits.Temperature, 3);
        Assert.Equal(3, suggestion.Edits.Curve.Points.Count);
        Assert.Equal(-8.0, suggestion.Edits.Hsl.Blue.Hue, 3);
        Assert.Equal(220.0, suggestion.Edits.GradeShadow.Hue, 3);
        Assert.Single(suggestion.Edits.Masks);
        Assert.Equal(-0.6, suggestion.Edits.Masks[0].Adjust.Exposure, 3);

        // Protected-parameter guardrail: instruction asks to keep temperature unchanged -> plan touching temperature must fail
        Assert.Throws<InvalidOperationException>(() =>
            LocalPhotoAi.ParseSuggestion(validPlan, baseline, "保持色温不变，稍微提亮一点"));

        // Exclusive slider guardrail: instruction asks ONLY to set exposure to +0.5
        Assert.Throws<InvalidOperationException>(() =>
            LocalPhotoAi.ParseSuggestion(validPlan, baseline, "只把曝光调到 +0.5，其他保持不变"));
    }

    [Fact]
    public void WorkspaceApplyClutAndApplyAiCandidateBehavior()
    {
        var ws = new WorkspaceStateModel();
        ws.Params.ClutStrength = 0.0;
        ws.ShowBefore = true;
        ws.UprightGuideMode = true;

        ws.ApplyClut("常用推荐/Kodak Portra 400 2.png");
        Assert.Equal("常用推荐/Kodak Portra 400 2.png", ws.Params.ClutName);
        Assert.Equal(1.0, ws.Params.ClutStrength, 4);
        Assert.False(ws.ShowBefore);
        Assert.False(ws.UprightGuideMode);

        ws.ShowBefore = true;
        ws.CropMode = true;
        var aiCandidate = ws.Params.Clone();
        aiCandidate.Straighten = 3.5;
        bool geomChanged = ws.ApplyAiCandidate(aiCandidate);
        Assert.True(geomChanged);
        Assert.False(ws.ShowBefore);
        Assert.False(ws.CropMode);
        Assert.Equal(3.5, ws.Params.Straighten, 4);
    }

    [Fact]
    public void FastGroupIsModifiedMatchesExactResetComparisonForAll15OriginalMacGroups()
    {
        Assert.Equal(15, ParameterGroupSchema.Titles.Length);
        Assert.DoesNotContain("污点修复", ParameterGroupSchema.Titles);

        var def = new EditParams();
        foreach (var group in ParameterGroupSchema.Titles)
        {
            Assert.False(ParameterGroupSchema.IsModified(group, def), $"Default params should not be modified for {group}");
        }

        // RetouchSpots & AiDenoise & SuperResolution belong inside "细节" (matching original macOS Inspector.swift)
        Assert.True(ParameterGroupSchema.IsModified("细节", new EditParams { RetouchSpots = [new RetouchSpot()] }));
        Assert.True(ParameterGroupSchema.IsModified("细节", new EditParams { SuperResolution = true }));

        // Modify one field per group and verify O(1) IsModified matches !Reset(group, p).Equals(p)
        var modified = new EditParams
        {
            Temperature = 12,
            Exposure = 0.5,
            Vibrance = 15,
            RefineSat = 20,
            GradeBalance = -10,
            PointColors = [new PointColorSwatch { HueShift = 10 }],
            Mono = true,
            Sharpen = 0.8,
            RetouchSpots = [new RetouchSpot()],
            Vignette = -20,
            BokehAmount = 30,
            CaAmount = 25,
            CameraProfileName = "__flat__",
            FilmPrintPreset = FilmPrintPreset.CinePrint,
            Straighten = 2.5,
            Masks = [new Mask { Kind = MaskKind.Linear }]
        };

        foreach (var group in ParameterGroupSchema.Titles)
        {
            bool fast = ParameterGroupSchema.IsModified(group, modified);
            bool exact = !ParameterGroupSchema.Reset(group, modified).Equals(modified);
            Assert.Equal(exact, fast);
            Assert.True(fast, $"Group {group} should report modified");
            var afterReset = ParameterGroupSchema.Reset(group, modified);
            Assert.False(ParameterGroupSchema.IsModified(group, afterReset), $"Group {group} should be clean after Reset");
        }
    }

    [Fact]
    public void MaskGeometryMathLinearRadialDragAndLegacyEllipseParity()
    {
        var size = new MaskSize(1000, 500);

        // 1. Constrained linear draw snaps to 45° multiples
        var linBase = new Mask { Kind = MaskKind.Linear };
        var linDrawn = MaskGeometryMath.Drawing(linBase, new MaskPoint(200, 250), new MaskPoint(420, 240), size, constrained: true);
        Assert.Equal(1, linDrawn.GradientVersion);
        Assert.Equal(0.2, linDrawn.X0, 3);
        Assert.Equal(0.5, linDrawn.Y0, 3);
        Assert.Equal(linDrawn.Y0, linDrawn.Y1, 3); // snapped horizontal

        // 2. Move handle translates both linear endpoints equally
        var linMoved = MaskGeometryMath.Dragging(linDrawn, MaskControlHandle.Move,
            new MaskPoint(300, 250), new MaskPoint(400, 200), size);
        Assert.Equal(linDrawn.X0 + 0.1, linMoved.X0, 3);
        Assert.Equal(linDrawn.X1 + 0.1, linMoved.X1, 3);
        Assert.Equal(linDrawn.Y0 + 0.1, linMoved.Y0, 3);

        // 3. Constrained radial draw produces circular radii
        var radBase = new Mask { Kind = MaskKind.Radial };
        var radDrawn = MaskGeometryMath.Drawing(radBase, new MaskPoint(500, 250), new MaskPoint(700, 300), size, constrained: true);
        Assert.Equal(radDrawn.RadiusX!.Value, radDrawn.RadiusY!.Value, 4);
        Assert.Equal(0.4, radDrawn.RadiusX.Value, 3);

        // 4. Legacy radial circle (GradientVersion == null) upgrades seamlessly to ellipse preserving outer radius
        var legacy = new Mask { Kind = MaskKind.Radial, Radius = 0.3, Feather = 0.5, GradientVersion = null };
        var radiiBefore = MaskGeometryMath.Radii(legacy, size);
        var upgraded = MaskGeometryMath.Ellipse(legacy);
        var radiiAfter = MaskGeometryMath.Radii(upgraded, size);
        Assert.Equal(1, upgraded.GradientVersion);
        Assert.Equal(radiiBefore.Width, radiiAfter.Width, 3);
        Assert.Equal(radiiBefore.Height, radiiAfter.Height, 3);
        Assert.Equal(MaskGeometryMath.InnerRatio(legacy), MaskGeometryMath.InnerRatio(upgraded), 4);

        // 5. MaskComponent <-> Mask geometry round-trip
        var comp = new MaskComponent { Kind = MaskKind.Radial, X0 = 0.4, Y0 = 0.6 };
        var sub = comp.AsMask();
        sub.RadialAngle = 30;
        sub.RadiusX = 0.35;
        sub.RadiusY = 0.20;
        comp.ApplyGeometryFrom(sub);
        Assert.Equal(30, comp.RadialAngle, 3);
        Assert.Equal(0.35, comp.RadiusX!.Value, 3);
        Assert.Equal(0.20, comp.RadiusY!.Value, 3);
    }

    [Fact]
    public void ClutFolderNodeBuildsMacPriorityHierarchy()
    {
        var items = new[]
        {
            "02_富士模拟/Classic Chrome.png",
            "01_柯达胶片/Portra 400.png",
            "我的LUT/已导入/CustomFilm.cube",
            "常用推荐/Kodak Gold 200.png",
            "RootLut.cube"
        };

        var root = ClutFolderNode.BuildTree(items);
        var topFolders = root.SortedSubfolders(topLevel: true);
        Assert.Equal(4, topFolders.Count);
        Assert.Equal("常用推荐", topFolders[0].Name);
        Assert.Equal("我的LUT", topFolders[1].Name);
        Assert.Equal("01_柯达胶片", topFolders[2].Name);
        Assert.Equal("02_富士模拟", topFolders[3].Name);
        Assert.Single(root.Files);
        Assert.Equal("RootLut.cube", root.Files[0].FullName);

        Assert.True(topFolders[1].ContainsSelection("我的LUT/已导入/CustomFilm.cube"));
        Assert.False(topFolders[0].ContainsSelection("我的LUT/已导入/CustomFilm.cube"));
    }

    [Fact]
    public void MaskUiIsHiddenWheneverOutsideMasksMenu()
    {
        var ws = new WorkspaceStateModel();
        ws.Preferences.InspectorVisible = true;
        ws.DisplayMode = CanvasDisplayMode.Single;
        ws.CropMode = false;
        ws.ShowBefore = false;

        // Outside Masks category -> strictly false
        foreach (var cat in new[] { InspectorCategory.Light, InspectorCategory.Color, InspectorCategory.Detail, InspectorCategory.Geometry })
        {
            ws.Category = cat;
            Assert.False(ws.IsMaskUiVisible(hasPhoto: true));
        }

        // Inside Masks category with visible inspector & photo -> true
        ws.Category = InspectorCategory.Masks;
        Assert.True(ws.IsMaskUiVisible(hasPhoto: true));
        Assert.False(ws.IsMaskUiVisible(hasPhoto: false));

        // Hidden inspector, Crop, Before, or non-Single display -> false even if Category == Masks
        ws.Preferences.InspectorVisible = false;
        Assert.False(ws.IsMaskUiVisible(hasPhoto: true));
        ws.Preferences.InspectorVisible = true;

        ws.CropMode = true;
        Assert.False(ws.IsMaskUiVisible(hasPhoto: true));
        ws.CropMode = false;

        ws.ShowBefore = true;
        Assert.False(ws.IsMaskUiVisible(hasPhoto: true));
        ws.ShowBefore = false;

        ws.DisplayMode = CanvasDisplayMode.Grid;
        Assert.False(ws.IsMaskUiVisible(hasPhoto: true));
        ws.DisplayMode = CanvasDisplayMode.Single;

        // Leaving Masks clears transient drawing, brush tool, and local point color picker
        ws.MaskDrawingKind = MaskKind.Linear;
        ws.MaskTool = MaskTool.Paint;
        ws.LocalPointColorMaskId = Guid.NewGuid();
        ws.PointColorPicker = true;
        ws.ClearTransientMaskModes();
        Assert.Null(ws.MaskDrawingKind);
        Assert.Equal(MaskTool.Position, ws.MaskTool);
        Assert.Null(ws.LocalPointColorMaskId);
        Assert.False(ws.PointColorPicker);
    }

    [Fact]
    public void XmpKeywordsRoundTripWithoutDoubleEscaping()
    {
        var meta = new XmpMetadata
        {
            Rating = 4,
            Picked = true,
            Keywords = ["R&B", "Cats & Dogs", "<HDR>"]
        };
        string xml = XmpSidecar.Serialize(meta);
        Assert.DoesNotContain("&amp;amp;", xml);
        var parsed = XmpSidecar.Parse(System.Text.Encoding.UTF8.GetBytes(xml));
        Assert.NotNull(parsed);
        Assert.Equal(meta.Keywords, parsed!.Keywords);
    }

    [Fact]
    public void SaveItemMetadataSidecarPersistsNonCurrentAndVirtualCopy()
    {
        string dir = Path.Combine(Path.GetTempPath(), "phos_meta_test_" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            string p1 = Path.Combine(dir, "a.jpg");
            string p2 = Path.Combine(dir, "b.jpg");
            File.WriteAllBytes(p1, [1, 2, 3]);
            File.WriteAllBytes(p2, [4, 5, 6]);

            var ws = new WorkspaceStateModel();
            ws.LoadFiles([p1, p2], dir);
            Assert.Equal(0, ws.CurrentIndex);

            // Edit current item a.jpg, then mutate metadata on NON-CURRENT b.jpg
            ws.Params.Exposure = 1.25;
            ws.SaveCurrentSidecar();

            var bItem = ws.Items[1];
            bItem.Picked = true;
            bItem.Rating = 5;
            bItem.ColorLabel = ColorLabel.Green;
            Assert.True(ws.SaveItemMetadataSidecar(bItem));

            // Create a virtual copy on a.jpg, switch back to original a.jpg, and mutate the virtual copy's metadata
            var vc = ws.CreateVirtualCopy();
            Assert.NotNull(vc);
            ws.SelectIndex(0);
            vc!.Rejected = true;
            vc.ColorLabel = ColorLabel.Red;
            Assert.True(ws.SaveItemMetadataSidecar(vc));

            // Reload fresh workspace and verify EVERY photo & virtual copy persisted accurately
            var ws2 = new WorkspaceStateModel();
            ws2.LoadFiles([p1, p2], dir);
            var reloadedB = ws2.Items.Single(i => i.FilePath == p2 && !i.IsVirtualCopy);
            Assert.True(reloadedB.Picked);
            Assert.Equal(5, reloadedB.Rating);
            Assert.Equal(ColorLabel.Green, reloadedB.ColorLabel);

            var reloadedVc = ws2.Items.Single(i => i.VirtualCopyId == vc.VirtualCopyId);
            Assert.True(reloadedVc.Rejected);
            Assert.Equal(ColorLabel.Red, reloadedVc.ColorLabel);

            // Original a.jpg params must still be intact
            Assert.Equal(1.25, ws2.Params.Exposure, 3);
        }
        finally
        {
            try { Directory.Delete(dir, true); } catch { }
        }
    }

    [Fact]
    public void EditGroupApplyPreservesAiDenoiseSuperResAndAllBokehFields()
    {
        var src = new EditParams
        {
            AiDenoise = 65,
            AiDenoiseDetail = 42,
            SuperResolution = true,
            BokehAmount = 55,
            BokehFocusDepth = 0.38,
            BokehFocusRange = 0.14,
            BokehBlades = 7,
            BokehHighlightBoost = 70,
            BokehCatEye = 45,
            BokehAutoDepth = false
        };
        var dst = new EditParams();

        var applied = EditGroupExtensions.Apply(src, dst, EditGroup.Detail | EditGroup.Masks);
        Assert.Equal(65, applied.AiDenoise);
        Assert.Equal(42, applied.AiDenoiseDetail);
        Assert.True(applied.SuperResolution);
        Assert.Equal(55, applied.BokehAmount);
        Assert.Equal(0.38, applied.BokehFocusDepth, 4);
        Assert.Equal(0.14, applied.BokehFocusRange, 4);
        Assert.Equal(7, applied.BokehBlades);
        Assert.Equal(70, applied.BokehHighlightBoost);
        Assert.Equal(45, applied.BokehCatEye);
        Assert.False(applied.BokehAutoDepth);
    }

    [Fact]
    public void LoadFilesResetsAllFiltersAndPreExpandedSearchMatchesIdentically()
    {
        var ws = new WorkspaceStateModel
        {
            FilterColorLabel = ColorLabel.Blue,
            FilterCamera = "Sony A7IV",
            FilterLens = "35mm GM",
            HideRejected = true,
            SimilarPhotoOrder = [Guid.NewGuid()],
            ComparePrimaryId = Guid.NewGuid()
        };

        ws.LoadFiles(Array.Empty<string>(), null);
        Assert.Null(ws.FilterColorLabel);
        Assert.Null(ws.FilterCamera);
        Assert.Null(ws.FilterLens);
        Assert.False(ws.HideRejected);
        Assert.Null(ws.SimilarPhotoOrder);
        Assert.Null(ws.ComparePrimaryId);

        var item = new PhotoItem { FilePath = "sunset_beach.arw", Keywords = ["旅行"] };
        var groups = SemanticSearchService.ExpandQueryGroups("日落 海边");
        Assert.True(SemanticSearchService.Matches(item, null, groups));
        Assert.Equal(SemanticSearchService.Matches(item, null, "日落 海边"), SemanticSearchService.Matches(item, null, groups));
    }
}
