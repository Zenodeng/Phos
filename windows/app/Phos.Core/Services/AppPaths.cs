namespace Phos.Core.Services;

public static class AppPaths
{
    private static string? ResolvePortableRoot()
    {
        var baseDir = AppContext.BaseDirectory.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);
        if (File.Exists(Path.Combine(baseDir, "portable.flag")))
            return baseDir;
        var parent = Directory.GetParent(baseDir)?.FullName;
        if (!string.IsNullOrEmpty(parent) && File.Exists(Path.Combine(parent, "portable.flag")))
            return parent;
        return null;
    }

    public static bool IsPortable => ResolvePortableRoot() is not null;

    public static string DataDirectory
    {
        get
        {
            if (ResolvePortableRoot() is { } portableRoot)
                return Path.Combine(portableRoot, "data");
            var localAppData = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
            return Path.Combine(localAppData, "Phos");
        }
    }

    public static string AssetsDirectory => ResolveExistingDirectory("assets");
    public static string LocalizationPath => Path.Combine(AssetsDirectory, "Localization", "en.json");
    public static string BundledLensProfilesDirectory => Path.Combine(AssetsDirectory, "LensProfiles");
    public static string UserLensProfilesDirectory => Path.Combine(DataDirectory, "LensProfiles");
    public static string UserCameraProfilesDirectory => Path.Combine(DataDirectory, "CameraProfiles");
    public static string UserIccProfilesDirectory => Path.Combine(DataDirectory, "ICCProfiles");
    public static string ModelsDirectory => Path.Combine(DataDirectory, "Models");
    public static string AiDirectory => Path.Combine(DataDirectory, "AI");
    public static string AiPreparedDirectory => Path.Combine(AiDirectory, "Prepared");
    public static string AiUserAdapterDirectory => Path.Combine(AiDirectory, "Adapter");
    public static string BundledPhotoAiAdapterDirectory => Path.Combine(AssetsDirectory, "PhotoAIAdapter");
    public static string PresetsFilePath => Path.Combine(DataDirectory, "presets.json");
    public static string SettingsFilePath => Path.Combine(DataDirectory, "settings.json");

    public static string DefaultClutDirectory
    {
        get
        {
            var docs = Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments);
            var rt = Path.Combine(docs, "RawTherapee", "HaldCLUT");
            return Directory.Exists(rt) ? rt : Path.Combine(DataDirectory, "HaldCLUT");
        }
    }

    public static string DefaultExportDirectory
    {
        get
        {
            var pics = Environment.GetFolderPath(Environment.SpecialFolder.MyPictures);
            if (!string.IsNullOrEmpty(pics))
                return Path.Combine(pics, "Phos Exports");
            return Path.Combine(DataDirectory, "Exports");
        }
    }

    private static string ResolveExistingDirectory(string name)
    {
        var dir = AppContext.BaseDirectory;
        for (int i = 0; i < 6; i++)
        {
            var candidate = Path.Combine(dir, name);
            if (Directory.Exists(candidate)) return candidate;
            var parent = Directory.GetParent(dir)?.FullName;
            if (parent is null) break;
            dir = parent;
        }
        return Path.Combine(AppContext.BaseDirectory, name);
    }
}
