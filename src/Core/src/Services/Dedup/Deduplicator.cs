using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Rename;
using MediaProcessing.Core.Services.Storage;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Services.Dedup;

/// <summary>
/// Moves exact and near duplicates into a Duplicates folder, among the incoming files and against the library.
/// A file in the library is kept over an incoming one, unless the incoming one belongs to a sub-gallery and the
/// library one does not.
/// </summary>
public sealed class Deduplicator(
    LibraryStore store, string destination, IFileFingerprinter fingerprinter, IMetadataReader reader,
    ExifToolSession exiftool)
{
    public const string FolderName = "Duplicates";

    // Fingerprints run side by side; each magick is limited to one thread, so a few at once fill the CPU.
    // Never more than the processor count, so small machines are not oversubscribed.
    public static int DefaultParallelLimit { get; } = Math.Min(4, Environment.ProcessorCount);

    /// <summary>How many fingerprints run at once. Tests lower it to show the cap on any machine.</summary>
    public int ParallelLimit { get; init; } = DefaultParallelLimit;
    private const string GalleryRoot = "galleries/";
    private const int NearDistance = 10;
    private const double HistogramMinimum = 0.85;
    private const double AspectTolerance = 0.02;
    private const double CropChange = 0.05;
    private const double CropCoverage = 0.95;

    private static readonly string[] Editors = ["Photoshop", "Lightroom", "Snapseed", "Picsart", "GIMP"];

    private sealed record Candidate(string Path, Fingerprint Print, MediaTags InitialTags, bool InLibrary)
    {
        // Replaced when an incoming keeper gains the date or position of a duplicate it absorbed.
        public MediaTags Tags { get; set; } = InitialTags;
    }

    // Library tags are read once per run; a keeper whose tags change is forgotten so it is read again.
    private sealed class LibraryTags(IMetadataReader reader)
    {
        private readonly Dictionary<string, MediaTags> _tags = new(StringComparer.Ordinal);

        public MediaTags Of(Candidate candidate)
        {
            if (!candidate.InLibrary)
            {
                return candidate.Tags;
            }

            if (!_tags.TryGetValue(candidate.Path, out var tags))
            {
                tags = reader.Read(candidate.Path);
                _tags[candidate.Path] = tags;
            }

            return tags;
        }

        public void Forget(string path) => _tags.Remove(path);
    }

    private string JournalPath => System.IO.Path.Combine(destination, ".mediaprocessing", "duplicates.jsonl");

    public UndoResult Restore() => new RenameJournal(JournalPath).Undo();

    /// <param name="preferred">True for a file to keep over an otherwise equal one, such as half of a pair.</param>
    public DedupResult Run(
        IReadOnlyList<string> incoming, string sourceRoot, bool isSubGallery, Func<string, bool>? preferred = null,
        CancellationToken cancellation = default)
    {
        ArgumentNullException.ThrowIfNull(incoming);
        var exact = new Dictionary<string, Candidate>(StringComparer.Ordinal);
        var near = new BkTree<Candidate>();
        void Index(Candidate c)
        {
            exact.TryAdd(c.Print.ContentHash, c);
            if (c.Print.PerceptualHash is { } hash)
            {
                near.Add(hash, c);
            }
        }

        foreach (var (relative, print) in store.Entries())
        {
            var path = System.IO.Path.Combine(destination, relative);
            if (File.Exists(path))
            {
                Index(new Candidate(path, print, new MediaTags(new Dictionary<string, string>()), InLibrary: true));
            }
        }

        var prints = incoming.AsParallel().AsOrdered().WithCancellation(cancellation)
            .WithDegreeOfParallelism(ParallelLimit)
            .Select(p => fingerprinter.Fingerprint(p, cancellation)).ToList();
        var candidates = incoming.Select((p, i) => new Candidate(p, prints[i], reader.Read(p), InLibrary: false))
            .ToList();
        var kept = new List<string>();
        var moved = new List<DuplicateMove>();
        var names = new NameReservations();
        var failed = new List<DuplicateFailure>();
        var gone = new HashSet<Candidate>(ReferenceEqualityComparer.Instance);
        var related = new List<RelatedFile>();
        var library = new LibraryTags(reader);
        // Best first, so whatever is indexed already outranks what follows.
        foreach (var candidate in candidates
            .OrderByDescending(c => Pixels(c.Tags))
            .ThenBy(c => FormatRank(c.Path))
            .ThenByDescending(c => new FileInfo(c.Path).Length)
            .ThenByDescending(c => CaptureDate.Parse(c.Tags.Find("DateTimeOriginal")) is not null)
            .ThenByDescending(c => preferred?.Invoke(c.Path) == true)
            .ThenBy(c => System.IO.Path.GetFileName(c.Path).Length)
            .ThenBy(c => c.Path, StringComparer.OrdinalIgnoreCase))
        {
            var match = Match(candidate, exact, near, gone, library);
            if (match is null)
            {
                if (Relate(candidate, near, gone, library) is { } relation)
                {
                    related.Add(relation);
                }

                Index(candidate);
                kept.Add(candidate.Path);
                continue;
            }

            var replaceLibrary = match.InLibrary && isSubGallery && !InGallery(match.Path);
            var (winner, loser) = replaceLibrary ? (candidate, match) : (match, candidate);
            if (!Transfer(loser.Path, winner.Path, library))
            {
                failed.Add(new DuplicateFailure(loser.Path,
                    new ToolFailedException($"The date or position did not reach '{winner.Path}'.")));
                kept.Add(candidate.Path);
                continue;
            }

            if (!winner.InLibrary)
            {
                winner.Tags = reader.Read(winner.Path);
            }

            var root = loser.InLibrary ? destination : sourceRoot;
            var relative = System.IO.Path.GetRelativePath(root, loser.Path);
            if (relative.StartsWith("..", StringComparison.Ordinal) || System.IO.Path.IsPathRooted(relative))
            {
                relative = System.IO.Path.GetFileName(loser.Path);
            }

            var folder = System.IO.Path.Combine(root, FolderName, System.IO.Path.GetDirectoryName(relative) ?? "");
            var target = names.Reserve(folder, System.IO.Path.GetFileName(relative));
            try
            {
                new RenameJournal(JournalPath).Apply([new PlannedMove(loser.Path, target)]);
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                failed.Add(new DuplicateFailure(loser.Path, ex));
                kept.Add(candidate.Path);
                continue;
            }

            var role = loser.Print.ContentHash == winner.Print.ContentHash ? null : "near-duplicate";
            moved.Add(new DuplicateMove(loser.Path, target, winner.Path) { Role = role });
            if (loser.InLibrary)
            {
                store.Remove(Relative(loser.Path));
                gone.Add(loser);
                exact.Remove(loser.Print.ContentHash);
                Index(candidate);
                kept.Add(candidate.Path);
            }
        }

        return new DedupResult(kept, moved, failed) { Related = related };
    }

    // How a file that is kept belongs to one already seen: an edit of it, or a turned or cropped copy.
    private RelatedFile? Relate(Candidate candidate, BkTree<Candidate> near, HashSet<Candidate> gone, LibraryTags library)
    {
        if (candidate.Print is not { PerceptualHash: { } hash, Histogram: { } histogram })
        {
            return null;
        }

        IEnumerable<Candidate> Alike(ulong wanted) => near.Find(wanted, NearDistance)
            .Where(o => !gone.Contains(o) && o.Print.Histogram is { } h
                && MediaFingerprinter.Correlation(histogram, h) >= HistogramMinimum)
            .OrderBy(o => Hamming.Distance(wanted, o.Print.PerceptualHash!.Value))
            .ThenBy(o => o.Path, StringComparer.OrdinalIgnoreCase);

        var camera = CameraIdentity(candidate.Tags);
        foreach (var other in Alike(hash))
        {
            var tags = library.Of(other);
            if (Burst(candidate.Tags) || Burst(tags)
                || (camera is not null && CameraIdentity(tags) is { } theirs && camera != theirs))
            {
                continue;
            }

            var (mine, their) = (Edited(candidate.Tags), Edited(tags));
            if (mine || their)
            {
                return mine && their ? new RelatedFile(candidate.Path, other.Path, "ambiguous")
                    : mine ? new RelatedFile(candidate.Path, other.Path, "edit")
                    : new RelatedFile(other.Path, candidate.Path, "edit");
            }

            if (Cropped(candidate.Tags, tags))
            {
                return new RelatedFile(candidate.Path, other.Path, "crop");
            }
        }

        // Turned copies are only looked for between pictures of one camera, taken within a month of each other.
        if (camera is null || CaptureDate.Parse(candidate.Tags.Find("DateTimeOriginal")) is not { } taken)
        {
            return null;
        }

        var turned = candidate.Print.Turned.SelectMany(Alike).FirstOrDefault(o =>
        {
            var tags = library.Of(o);
            return CameraIdentity(tags) == camera
                && CaptureDate.Parse(tags.Find("DateTimeOriginal")) is { } second
                && (second.Local - taken.Local).Duration() <= TimeSpan.FromDays(30)
                && Transposed(candidate.Tags, tags);
        });
        return turned is null
            ? null
            : new RelatedFile(candidate.Path, turned.Path, "rotation", Guid.NewGuid().ToString("N"));
    }

    private static Candidate? Match(
        Candidate candidate, Dictionary<string, Candidate> exact, BkTree<Candidate> near, HashSet<Candidate> gone,
        LibraryTags library)
    {
        if (exact.TryGetValue(candidate.Print.ContentHash, out var same))
        {
            return same;
        }

        if (candidate.Print is not { PerceptualHash: { } hash, Histogram: { } histogram })
        {
            return null;
        }

        return near.Find(hash, NearDistance)
            .Where(other => !gone.Contains(other)
                && other.Print.Histogram is { } h && MediaFingerprinter.Correlation(histogram, h) >= HistogramMinimum)
            .OrderBy(other => Hamming.Distance(hash, other.Print.PerceptualHash!.Value))
            .ThenBy(other => other.Path, StringComparer.OrdinalIgnoreCase)
            .FirstOrDefault(other => SamePhoto(candidate, other, library));
    }

    // Looking alike is not enough: burst shots, edits and crops are all kept.
    private static bool SamePhoto(Candidate candidate, Candidate other, LibraryTags library)
    {
        var tags = library.Of(other);
        if (Burst(candidate.Tags) || Burst(tags)
            || Edited(candidate.Tags) || Edited(tags))
        {
            return false;
        }

        if (CameraIdentity(candidate.Tags) is { } camera && CameraIdentity(tags) is { } otherCamera
            && camera != otherCamera)
        {
            return false;
        }

        var first = CaptureDate.Parse(candidate.Tags.Find("DateTimeOriginal"));
        var second = CaptureDate.Parse(tags.Find("DateTimeOriginal"));
        if (first is not null && second is not null && first.Local != second.Local)
        {
            return false;
        }

        return Aspect(candidate.Tags) is not { } a || Aspect(tags) is not { } b
            || Math.Abs(a - b) <= AspectTolerance;
    }

    private static (string, string)? CameraIdentity(MediaTags tags) =>
        tags.Find("Make")?.Trim() is { Length: > 0 } make && tags.Find("Model")?.Trim() is { Length: > 0 } model
            ? (make.ToUpperInvariant(), model.ToUpperInvariant())
            : null;

    private static bool Burst(MediaTags tags) => tags.Find("BurstUUID") is not null || tags.Find("BurstID") is not null;

    private static bool Edited(MediaTags tags) =>
        tags.Find("History") is not null || tags.Find("HistoryAction") is not null
        || tags.Find("Software") is { } software && Editors
            .Any(e => software.Contains(e, StringComparison.OrdinalIgnoreCase));

    private static long Number(MediaTags tags, string name) =>
        long.TryParse(tags.Find(name), out var value) ? value : 0;

    private static long Pixels(MediaTags tags) => Number(tags, "ImageWidth") * Number(tags, "ImageHeight");

    private static double? Aspect(MediaTags tags) =>
        Pixels(tags) > 0 ? (double)Number(tags, "ImageWidth") / Number(tags, "ImageHeight") : null;

    // A turned copy has the other picture's width and height swapped, within the tolerance. Unknown sizes are not held against it.
    private static bool Transposed(MediaTags a, MediaTags b)
    {
        var (wa, ha) = (Number(a, "ImageWidth"), Number(a, "ImageHeight"));
        var (wb, hb) = (Number(b, "ImageWidth"), Number(b, "ImageHeight"));
        if (wa <= 0 || ha <= 0 || wb <= 0 || hb <= 0)
        {
            return true;
        }

        return Math.Abs(wa - hb) / Math.Max(1.0, hb) <= AspectTolerance
            && Math.Abs(ha - wb) / Math.Max(1.0, wb) <= AspectTolerance;
    }

    // A crop changes a side by more than 5% and keeps less than 95% of the picture. A resize that keeps the area is not one.
    private static bool Cropped(MediaTags a, MediaTags b)
    {
        var (wa, ha) = (Number(a, "ImageWidth"), Number(a, "ImageHeight"));
        var (wb, hb) = (Number(b, "ImageWidth"), Number(b, "ImageHeight"));
        if (wa <= 0 || ha <= 0 || wb <= 0 || hb <= 0)
        {
            return false;
        }

        var widthChange = (double)Math.Abs(wa - wb) / Math.Max(wa, wb);
        var heightChange = (double)Math.Abs(ha - hb) / Math.Max(ha, hb);
        var smaller = (double)Math.Min(wa * ha, wb * hb);
        var larger = (double)Math.Max(wa * ha, wb * hb);
        return (widthChange > CropChange || heightChange > CropChange) && smaller / larger < CropCoverage;
    }

    private static int FormatRank(string path) => System.IO.Path.GetExtension(path).ToUpperInvariant() switch
    {
        ".DNG" or ".CR2" or ".CR3" or ".NEF" or ".ARW" or ".RAF" or ".ORF" or ".RW2" => 0,
        ".TIF" or ".TIFF" => 1,
        ".PNG" => 2,
        ".HEIC" or ".HEIF" => 3,
        ".JPG" or ".JPEG" => 4,
        _ => 5,
    };

    private string Relative(string path) => System.IO.Path.GetRelativePath(destination, path).Replace('\\', '/');

    private bool InGallery(string path) => Relative(path).StartsWith(GalleryRoot, StringComparison.OrdinalIgnoreCase);

    // Copies what the keeper lacks, then checks that the date and position arrived.
    private bool Transfer(string from, string to, LibraryTags library)
    {
        var source = reader.Read(from);
        if (source.Find("DateTimeOriginal") is null && source.Find("GPSLatitude") is null
            && source.Find("Keywords") is null && source.Find("Description") is null)
        {
            return true;
        }

        library.Forget(to);
        exiftool.Execute(["-overwrite_original", "-wm", "cg", "-tagsFromFile", from, "-all:all", to]);
        var target = reader.Read(to);
        return (source.Find("DateTimeOriginal") is null || target.Find("DateTimeOriginal") is not null)
            && (source.Find("GPSLatitude") is null || target.Find("GPSLatitude") is not null);
    }
}
