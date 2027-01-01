namespace MediaProcessing.Core.Models;

/// <summary>What a source folder holds. Only <see cref="Media"/> and archive entries are ever processed.</summary>
public sealed record InputScan(IReadOnlyList<string> Media, IReadOnlyList<string> Archives, IReadOnlyList<string> Others)
{
    private static readonly HashSet<string> MediaExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".jxl", ".png", ".gif", ".bmp", ".tif", ".tiff", ".webp", ".heic", ".heif", ".avif", ".dng", ".cr2",
        ".cr3", ".nef", ".arw", ".raf", ".orf", ".rw2", ".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv",
    };

    public static bool IsMedia(string path) => MediaExtensions.Contains(Path.GetExtension(path));

    /// <summary>A file with no extension whose content is a still image. ExtensionRepair names it later.</summary>
    private static bool IsExtensionlessStill(string path) =>
        Path.GetExtension(path).Length == 0 && MediaProcessing.Core.Services.Repair.ContentSniffer.Extension(path) is not null;

    public static InputScan Scan(string folder)
    {
        var files = Directory.EnumerateFiles(folder, "*", SearchOption.AllDirectories)
            .Where(f => !Path.GetRelativePath(folder, f).StartsWith(".mediaprocessing", StringComparison.OrdinalIgnoreCase))
            .OrderBy(f => f, StringComparer.OrdinalIgnoreCase)
            .ToLookup(f => IsMedia(f) || IsExtensionlessStill(f) ? 0
                : Path.GetExtension(f).Equals(".zip", StringComparison.OrdinalIgnoreCase) ? 1 : 2);
        return new InputScan([.. files[0]], [.. files[1]], [.. files[2]]);
    }

    /// <summary>The gallery each archive goes to; null means the main library.</summary>
    public static IReadOnlyList<string?> GalleryNames(IReadOnlyList<string> archives, string? galleryName)
    {
        ArgumentNullException.ThrowIfNull(archives);
        return [.. archives.Select(a =>
            galleryName ?? (archives.Count > 1 ? Path.GetFileNameWithoutExtension(a) : null))];
    }
}
