using System.Text;
using System.Text.Json;

namespace Phos.Core.Models;

public sealed record SidecarLoadResult(Sidecar Sidecar, bool Exists, bool ReadFailed, string? ErrorMessage = null);

public static class SidecarStore
{
    public static string PrimaryPath(string photoPath) => photoPath + ".rawforge.json";

    public static string LegacyPath(string photoPath) =>
        Path.ChangeExtension(photoPath, null) + ".rawforge.json";

    public static bool ExistsFor(string photoPath) =>
        File.Exists(PrimaryPath(photoPath)) || File.Exists(LegacyPath(photoPath));

    public static SidecarLoadResult Load(string photoPath)
    {
        foreach (var path in new[] { PrimaryPath(photoPath), LegacyPath(photoPath) })
        {
            if (!File.Exists(path)) continue;
            try
            {
                var json = File.ReadAllText(path, Encoding.UTF8);
                var sc = JsonSerializer.Deserialize<Sidecar>(json, PhosJson.SerializerOptions);
                if (sc is null)
                    return new SidecarLoadResult(new Sidecar(), true, true, "Sidecar JSON deserialized to null.");
                return new SidecarLoadResult(sc, true, false);
            }
            catch (Exception ex)
            {
                // Preserve unreadable/corrupt sidecars instead of silently discarding them.
                return new SidecarLoadResult(new Sidecar(), true, true, ex.Message);
            }
        }
        return new SidecarLoadResult(new Sidecar(), false, false);
    }

    public static bool Save(string photoPath, Sidecar sidecar, out string? error)
    {
        error = null;
        var path = PrimaryPath(photoPath);
        string? tmp = null;
        try
        {
            var dir = Path.GetDirectoryName(path);
            if (!string.IsNullOrEmpty(dir)) Directory.CreateDirectory(dir);
            sidecar.Version = Math.Max(sidecar.Version, 2);
            var json = JsonSerializer.Serialize(sidecar, PhosJson.PrettyOptions);
            tmp = path + ".tmp." + Guid.NewGuid().ToString("N");
            File.WriteAllText(tmp, json, new UTF8Encoding(encoderShouldEmitUTF8Identifier: false));
            File.Move(tmp, path, overwrite: true);
            tmp = null;
            return true;
        }
        catch (Exception ex)
        {
            if (tmp != null) { try { if (File.Exists(tmp)) File.Delete(tmp); } catch { } }
            error = ex.Message;
            return false;
        }
    }
}
