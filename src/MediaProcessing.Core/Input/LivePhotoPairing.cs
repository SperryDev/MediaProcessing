using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Input;

public sealed record MediaItem(
    string Path, long Size, string? ContentId = null, DateTime? CaptureTime = null, bool HasStillImageTime = false);

/// <summary>One file, or a Live Photo's still and video, which are always processed together.</summary>
public sealed record MediaGroup(MediaItem Primary, MediaItem? Video = null, string MatchedBy = "")
{
    public long Size => Primary.Size + (Video?.Size ?? 0);
}

/// <summary>Finds Live Photo pairs: by content id, then by file name, then by capture time.</summary>
public static partial class LivePhotoPairing
{
    private static readonly string[] StillExtensions = [".heic", ".jpg", ".jpeg", ".png"];
    private static readonly TimeSpan Tolerance = TimeSpan.FromSeconds(5);

    [GeneratedRegex(@"( \(\d+\)|_\d{3})$")]
    private static partial Regex NumberSuffix();

    public static IReadOnlyList<MediaGroup> Group(IReadOnlyList<MediaItem> items)
    {
        ArgumentNullException.ThrowIfNull(items);
        var ordered = items.OrderBy(i => i.Path, StringComparer.OrdinalIgnoreCase).ToList();
        var stills = ordered.Where(i => StillExtensions.Contains(Extension(i), StringComparer.OrdinalIgnoreCase)).ToList();
        var videos = ordered.Where(i => Extension(i).Equals(".mov", StringComparison.OrdinalIgnoreCase)).ToList();
        var taken = new HashSet<MediaItem>(ReferenceEqualityComparer.Instance);
        var pairs = new List<MediaGroup>();

        void Add(MediaItem still, MediaItem video, string by)
        {
            pairs.Add(new MediaGroup(still, video, by));
            taken.Add(still);
            taken.Add(video);
        }

        foreach (var sameId in videos.Where(v => !string.IsNullOrWhiteSpace(v.ContentId)).GroupBy(v => v.ContentId))
        {
            var matching = stills.Where(s => s.ContentId == sameId.Key).ToList();
            if (matching.Count == 1 && sameId.Count() == 1)
            {
                Add(matching[0], sameId.First(), "uuid");
                continue;
            }

            // The same id in several folders still pairs inside a folder that holds exactly one of each.
            foreach (var folder in sameId.GroupBy(Folder, StringComparer.OrdinalIgnoreCase))
            {
                var local = matching.Where(s => Folder(s).Equals(folder.Key, StringComparison.OrdinalIgnoreCase)).ToList();
                if (local.Count == 1 && folder.Count() == 1)
                {
                    Add(local[0], folder.First(), "uuid");
                }
            }
        }

        var videosByName = videos.Where(v => !taken.Contains(v)).ToLookup(NameKey, StringComparer.OrdinalIgnoreCase);
        foreach (var still in stills.Where(s => !taken.Contains(s)))
        {
            var video = videosByName[NameKey(still)].FirstOrDefault(v => !taken.Contains(v) && !Conflicting(still, v));
            if (video is not null)
            {
                Add(still, video, "name");
            }
        }

        foreach (var video in videos.Where(v => v.HasStillImageTime && v.CaptureTime is not null && !taken.Contains(v)))
        {
            var near = stills.Where(s => !taken.Contains(s) && !Conflicting(s, video) && s.CaptureTime is { } time
                && (time - video.CaptureTime!.Value).Duration() <= Tolerance
                && Folder(s).Equals(Folder(video), StringComparison.OrdinalIgnoreCase)).ToList();
            if (near.Count == 1)
            {
                Add(near[0], video, "time");
            }
        }

        return [.. pairs.Concat(ordered.Where(i => !taken.Contains(i)).Select(i => new MediaGroup(i)))];
    }

    // Two different content ids prove the files belong to different photos.
    private static bool Conflicting(MediaItem still, MediaItem video) =>
        still.ContentId is { Length: > 0 } && video.ContentId is { Length: > 0 } && still.ContentId != video.ContentId;

    private static string Extension(MediaItem item) => System.IO.Path.GetExtension(item.Path);
    private static string Folder(MediaItem item) => System.IO.Path.GetDirectoryName(item.Path) ?? "";

    private static string NameKey(MediaItem item) =>
        Folder(item) + '|' + NumberSuffix().Replace(System.IO.Path.GetFileNameWithoutExtension(item.Path), "");
}
