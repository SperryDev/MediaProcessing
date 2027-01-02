using System.Globalization;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Rename;

/// <summary>Works out new names without touching any file.</summary>
public static partial class RenamePlanner
{
    private static readonly string[] VideoExtensions = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv"];

    [GeneratedRegex("[^A-Z0-9]+")]
    private static partial Regex NotNameCharacters();

    private sealed record Candidate(RenameItem Item, DateTime Date, string Prefix, int Digits, string Group);

    /// <param name="isTaken">True for a path already promised elsewhere, such as in the library store.</param>
    public static IReadOnlyList<PlannedMove> Plan(IEnumerable<RenameItem> items, Func<string, bool>? isTaken = null)
    {
        ArgumentNullException.ThrowIfNull(items);
        var names = new NameReservations(isTaken);
        var numbers = new Dictionary<string, int>(StringComparer.Ordinal);
        var moves = new List<PlannedMove>();
        foreach (var candidate in items.Select(Describe)
            .OrderBy(c => c.Date).ThenBy(c => c.Item.Path, StringComparer.OrdinalIgnoreCase))
        {
            var (item, date, prefix, digits, group) = candidate;
            var folder = System.IO.Path.GetDirectoryName(System.IO.Path.GetFullPath(item.Path))!;
            var day = date.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            var key = $"{folder}|{group}|{day}";
            var number = numbers.GetValueOrDefault(key);
            if (AlreadyNamed(item, prefix, day, digits))
            {
                numbers[key] = number + 1;
                continue;
            }

            string stem;
            do
            {
                number++;
                stem = string.Create(CultureInfo.InvariantCulture,
                    $"{prefix}_{day}_{number.ToString("D" + digits, CultureInfo.InvariantCulture)}{item.Suffix}");
            }
            // A pair needs one stem that is free for both files; singles take a " (n)" instead.
            while (item.PairedVideo is not null && PairTaken(folder, stem, item, isTaken));

            numbers[key] = number;
            stem = FreeStem(folder, stem, StillExtension(item), names);
            Add(moves, item.Path, Target(folder, stem, StillExtension(item)));
            if (item.PairedVideo is { } video)
            {
                var target = names.Reserve(folder, System.IO.Path.GetFileName(Target(folder, stem, System.IO.Path.GetExtension(video))));
                Add(moves, video, target);
            }
        }

        return moves;
    }

    private static Candidate Describe(RenameItem item)
    {
        var extension = System.IO.Path.GetExtension(item.Path);
        var name = System.IO.Path.GetFileName(item.Path);
        var date = DatePlan.For(item.Tags, name, DatePlan.FileTime(item.Path)).Date.Local;
        var isVideo = VideoExtensions.Contains(extension, StringComparer.OrdinalIgnoreCase);
        if (item.PairedVideo is not null)
        {
            return new Candidate(item, date, "LIVE", 2, "LIVE");
        }

        if (!isVideo && item.Tags.Find("UserComment") == "Screenshot")
        {
            return new Candidate(item, date, "SCREEN_SHOT", 3, "SCREEN_SHOT");
        }

        var mode = Camera.Mode(item.Tags, isVideo, extension);
        var source = MediaSource.Detect(item.Tags, name);
        var prefix = FilePrefix.For(
            isVideo, extension, source, item.Tags.Find("Make") ?? "", item.Tags.Find("Software"),
            mode == "standard" ? null : mode, item.IsArt,
            source is "Snapchat" or "TikTok" or "Instagram" ? source : null);
        if (item.InstagramBatch is { Length: > 0 } batch && !item.IsArt)
        {
            var clean = NotNameCharacters().Replace(batch.Trim().ToUpperInvariant(), "_").Trim('_');
            prefix = (clean.Length == 0 ? "INSTA" : "INSTA_" + clean) + (isVideo ? "_VID" : "_IMG");
        }

        // Videos share one sequence per date; stills count per prefix.
        return new Candidate(item, date, prefix, isVideo ? 2 : 3, isVideo ? "video" : prefix);
    }

    private static bool AlreadyNamed(RenameItem item, string prefix, string day, int digits) =>
        Regex.IsMatch(
            System.IO.Path.GetFileNameWithoutExtension(item.Path),
            $@"^{Regex.Escape(prefix)}_{day}_\d{{{digits},}}{Regex.Escape(item.Suffix)}( \(\d+\)|_\d{{3}})?$",
            RegexOptions.CultureInvariant);

    private static string Target(string folder, string stem, string extension) =>
        System.IO.Path.Combine(folder, stem + extension.ToUpperInvariant());

    // A stem is unusable for a pair when either of its two names exists on disk or is promised elsewhere.
    private static bool PairTaken(string folder, string stem, RenameItem item, Func<string, bool>? isTaken)
    {
        foreach (var target in new[]
                 {
                     Target(folder, stem, StillExtension(item)),
                     Target(folder, stem, System.IO.Path.GetExtension(item.PairedVideo!)),
                 })
        {
            if (File.Exists(target) || isTaken?.Invoke(target) == true)
            {
                return true;
            }
        }

        return false;
    }

    /// <summary>The extension a still is delivered with: JPEG and PNG become JPEG XL, except Display P3 pictures.</summary>
    private static string StillExtension(RenameItem item)
    {
        var extension = System.IO.Path.GetExtension(item.Path);
        var wide = item.Tags.Find("ProfileDescription")?.Contains("Display P3", StringComparison.OrdinalIgnoreCase) == true;
        return extension.ToLowerInvariant() is ".jpg" or ".jpeg" or ".png" && !wide ? ".jxl" : extension;
    }

    private static string FreeStem(string folder, string stem, string extension, NameReservations names)
    {
        var candidate = stem;
        for (var i = 1; File.Exists(Target(folder, candidate, extension)); i++)
        {
            candidate = string.Create(CultureInfo.InvariantCulture, $"{stem} ({i})");
        }

        return System.IO.Path.GetFileNameWithoutExtension(
            names.Reserve(folder, System.IO.Path.GetFileName(Target(folder, candidate, extension))));
    }

    // The media file and the sidecars that belong to it: name.xmp and name.ext.json.
    private static void Add(List<PlannedMove> moves, string from, string to)
    {
        moves.Add(new PlannedMove(from, to));
        foreach (var end in new[] { ".xmp", ".json", ".aae" })
        {
            var sidecar = System.IO.Path.ChangeExtension(from, end);
            var target = System.IO.Path.ChangeExtension(to, end);
            if (File.Exists(sidecar) && !moves.Exists(m => m.From.Equals(sidecar, StringComparison.OrdinalIgnoreCase)))
            {
                moves.Add(new PlannedMove(sidecar, target));
            }

            if (File.Exists(from + end))
            {
                moves.Add(new PlannedMove(from + end, to + end));
            }
        }
    }
}
