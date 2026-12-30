namespace MediaProcessing.Core.Services.Input;

/// <summary>A marked working folder that this run made and may delete.</summary>
public sealed class TempSpace : IDisposable
{
    private const string Marker = ".mediaprocessing-run";

    private TempSpace(string path) => Path = path;

    public string Path { get; }

    public static TempSpace Create(string root, string source, string destination)
    {
        var full = WithSeparator(root);
        foreach (var other in new[] { source, destination })
        {
            if (full.StartsWith(WithSeparator(other), StringComparison.OrdinalIgnoreCase))
            {
                throw new ArgumentException($"The temp folder '{root}' must not be inside '{other}'.", nameof(root));
            }
        }

        var path = System.IO.Path.Combine(full, "mp-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(path);
        File.WriteAllText(System.IO.Path.Combine(path, Marker), "");
        return new TempSpace(path);
    }

    public void Dispose()
    {
        if (File.Exists(System.IO.Path.Combine(Path, Marker)))
        {
            Directory.Delete(Path, recursive: true);
        }
    }

    private static string WithSeparator(string path) =>
        System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(path)) + System.IO.Path.DirectorySeparatorChar;
}
