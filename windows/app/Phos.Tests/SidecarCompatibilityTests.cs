using System.Text.Json;
using Phos.Core.Models;
using Phos.Core.Services;
using Xunit;

namespace Phos.Tests;

public sealed class SidecarCompatibilityTests
{
    [Fact]
    public void MacSidecarPreservesSnapshotLensMaskAndRetouchFields()
    {
        const string macSidecar = """
            {
              "version": 2, "app": "Phos", "rating": 4,
              "snapshots": [{
                "id": "FB0258B3-E50B-45DB-B1C6-DFC928147DB2",
                "name": "Before crop", "created": 750000000.125, "params": {"exposure": 0.8}
              }],
              "virtualCopies": [{
                "id": "AEAD9C8A-57DC-4563-994C-21AE4FD076BD",
                "name": "Print", "created": 750000001.25, "params": {"exposure": 1}
              }],
              "params": {
                "lensCorrection": {
                  "name": "Sample", "cameraCrop": 1.5, "profileID": "sample",
                  "distortion": {
                    "model": "ptlens", "focal": 50, "aperture": 0, "distance": 0,
                    "crop": 1.5, "aspect": 1.5, "coefficients": [0, 0.04, 0, 0.96]
                  }
                },
                "retouchSpots": [{"mode":"remove", "points":[[0.4, 0.5]]}],
                "masks": [{
                  "kind":"brush",
                  "refinements":[{"pts":[[0.5, 0.5]],"erasing":true,"pressures":[0.7]}],
                  "components":[{"op":"subtract","kind":"radial","enabled":false}],
                  "adjust":{"exposure":0.4,"hueShift":17,"pointColor":{"sampleRGB":[0.4,0.2,0.1]}}
                }]
              }
            }
            """;
        var sidecar = JsonSerializer.Deserialize<Sidecar>(macSidecar, PhosJson.SerializerOptions)!;
        Assert.Equal(750000000.125, sidecar.Snapshots[0].Created);
        Assert.Equal(750000001.25, sidecar.VirtualCopies[0].Created);
        Assert.Equal(RetouchMode.Remove, sidecar.Params.RetouchSpots[0].Mode);
        var mask = Assert.Single(sidecar.Params.Masks);
        Assert.True(Assert.Single(mask.Refinements).Erasing);
        Assert.False(Assert.Single(mask.Components).Enabled);
        Assert.Equal(17, mask.Adjust.HueShift);

        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(sidecar, PhosJson.SerializerOptions));
        var serialized = doc.RootElement;
        Assert.Equal(750000000.125, serialized.GetProperty("snapshots")[0].GetProperty("created").GetDouble());
        Assert.False(serialized.GetProperty("snapshots")[0].TryGetProperty("createdAt", out _));
        var lens = serialized.GetProperty("params").GetProperty("lensCorrection");
        Assert.Equal("sample", lens.GetProperty("profileID").GetString());
        Assert.Equal(0.96, lens.GetProperty("distortion").GetProperty("coefficients")[3].GetDouble());
    }

    [Fact]
    public void ReadsEarlierWindowsSnapshotDateAndLensCalibration()
    {
        var snapshot = JsonSerializer.Deserialize<EditSnapshot>("""{"createdAt":978307201.5}""", PhosJson.SerializerOptions)!;
        Assert.Equal(1.5, snapshot.Created);
        var edit = EditParams.FromJson("""
            {"lensCorrection":{"distortion":{"model":"poly3","focal":50,"crop":1.5,"k1":0.1}}}
            """);
        Assert.Equal("ptlens", edit.LensCorrection!.Distortion!.Model);
        Assert.Equal(new[] { 0.0, 0.1, 0.0, 0.9 }, edit.LensCorrection.Distortion.Coefficients);
    }

    [Fact]
    public void VirtualCopyOfVirtualCopySurvivesReselectAndRemoval()
    {
        string dir = Path.Combine(Path.GetTempPath(), "PhosTests", Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(dir);
        try
        {
            string photo = Path.Combine(dir, "sample.png");
            File.WriteAllBytes(photo, []);
            var workspace = new WorkspaceStateModel();
            workspace.Preferences.AutoSyncXmp = false;
            Assert.Equal(1, workspace.LoadFiles([photo, photo, Path.Combine(dir, "readme.txt")]));
            workspace.CommitParams(new EditParams { Exposure = 1 });
            var first = workspace.CreateVirtualCopy()!;
            workspace.CommitParams(new EditParams { Exposure = 2 });
            var second = workspace.CreateVirtualCopy()!;
            Assert.Equal(2, workspace.Params.Exposure);
            Assert.Equal(second.Id, workspace.CurrentItem!.Id);

            Assert.Equal(3, workspace.LoadFiles([photo]));
            Assert.Equal(1, workspace.Params.Exposure);
            workspace.SelectIndex(workspace.Items.FindIndex(item => item.VirtualCopyId == second.VirtualCopyId));
            Assert.Equal(2, workspace.Params.Exposure);
            Assert.True(workspace.DeleteCurrentVirtualCopy());
            var copy = Assert.Single(SidecarStore.Load(photo).Sidecar.VirtualCopies);
            Assert.Equal(first.VirtualCopyId, copy.Id);
            Assert.Equal(2, copy.Params.Exposure);
        }
        finally
        {
            Directory.Delete(dir, recursive: true);
        }
    }

    [Fact]
    public void AdobeXmpRetainsBasicEditsAcrossWriteAndRead()
    {
        var original = new XmpMetadata
        {
            Rating = 4, ColorLabel = ColorLabel.Yellow, Keywords = ["landscape", "日落"],
            Params = new EditParams { Exposure = 1.25, Contrast = 13, Shadows = -12 }
        };
        var xml = XmpSidecar.Serialize(original);
        var imported = XmpSidecar.Parse(System.Text.Encoding.UTF8.GetBytes(xml));
        Assert.NotNull(imported);
        Assert.Equal(original.Rating, imported.Rating);
        Assert.Equal(original.ColorLabel, imported.ColorLabel);
        Assert.Equal(original.Keywords, imported.Keywords);
        Assert.Equal(original.Params.Exposure, imported.Params.Exposure);
        Assert.Equal(original.Params.Contrast, imported.Params.Contrast);
        Assert.Equal(original.Params.Shadows, imported.Params.Shadows);
    }
}
