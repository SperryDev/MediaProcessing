using System.Text.RegularExpressions;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Input;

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
        var stillsById = ordered.Where(i => StillExtensions.Contains(Extension(i), StringComparer.OrdinalIgnoreCase)
            && i.ContentId is not null).ToLookup(i => i.ContentId!, StringComparer.Ordinal);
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
            var matching = stillsById[sameId.Key!].ToList();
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

        // Stills with a time, per folder and in time order, so a video looks only at the stills in its window.
        var timed = stills.Where(s => s.CaptureTime is not null)
            .GroupBy(Folder, StringComparer.OrdinalIgnoreCase)
            .ToDictionary(g => g.Key, g => g.OrderBy(s => s.CaptureTime!.Value).ToList(), StringComparer.OrdinalIgnoreCase);
        foreach (var video in videos.Where(v => v.HasStillImageTime && v.CaptureTime is not null && !taken.Contains(v)))
        {
            if (!timed.TryGetValue(Folder(video), out var inFolder))
            {
                continue;
            }

            var from = video.CaptureTime!.Value - Tolerance;
            var to = video.CaptureTime!.Value + Tolerance;
            var near = new List<MediaItem>();
            for (var i = FirstAtOrAfter(inFolder, from); i < inFolder.Count && inFolder[i].CaptureTime!.Value <= to; i++)
            {
                var s = inFolder[i];
                if (!taken.Contains(s) && !Conflicting(s, video))
                {
                    near.Add(s);
                }
            }

            if (near.Count == 1)
            {
                Add(near[0], video, "time");
            }
        }

        return [.. pairs.Concat(ordered.Where(i => !taken.Contains(i)).Select(i => new MediaGroup(i)))];
    }

    private static int FirstAtOrAfter(List<MediaItem> sorted, DateTime time)
    {
        var low = 0;
        var high = sorted.Count;
        while (low < high)
        {
            var mid = (low + high) / 2;
            if (sorted[mid].CaptureTime!.Value < time)
            {
                low = mid + 1;
            }
            else
            {
                high = mid;
            }
        }

        return low;
    }

    // Two different content ids prove the files belong to different photos.
    private static bool Conflicting(MediaItem still, MediaItem video) =>
        still.ContentId is { Length: > 0 } && video.ContentId is { Length: > 0 } && still.ContentId != video.ContentId;

    private static string Extension(MediaItem item) => System.IO.Path.GetExtension(item.Path);
    private static string Folder(MediaItem item) => System.IO.Path.GetDirectoryName(item.Path) ?? "";

    private static string NameKey(MediaItem item) =>
        Folder(item) + '|' + NumberSuffix().Replace(System.IO.Path.GetFileNameWithoutExtension(item.Path), "");
}
