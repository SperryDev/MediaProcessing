namespace MediaProcessing.Conversion;

/// <summary>
/// RawTherapee profiles, one per camera, so that each can be tuned by hand. A profile is written once, neutral,
/// and never overwritten.
/// </summary>
internal static class CameraProfiles
{
    /// <summary>A camera is worth a profile of its own from this many files in one run.</summary>
    public const int Enough = 3;

    /// <returns>The profile of the camera, or the generic one when no camera is named.</returns>
    public static string For(string folder, string make, string model)
    {
        var name = make.Length + model.Length == 0 ? "_generic" : $"{Safe(make)}-{Safe(model)}";
        var path = Path.Combine(folder, name + ".pp3");
        if (!File.Exists(path))
        {
            Directory.CreateDirectory(folder);
            using var template = typeof(CameraProfiles).Assembly.GetManifestResourceStream("neutral.pp3")!;
            using var file = File.Create(path);
            template.CopyTo(file);
        }

        return path;
    }

    private static string Safe(string text)
    {
        var kept = string.Concat(text.Split(Path.GetInvalidFileNameChars()));
        var joined = string.Join('_', kept.Split([' ', '_', '\t'], StringSplitOptions.RemoveEmptyEntries));
        return joined.Length == 0 ? "Unknown" : joined;
    }
}
