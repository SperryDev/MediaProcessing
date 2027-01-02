using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Rename;

namespace MediaProcessing.Core.Services.Dedup;

/// <summary>Decodes each file and moves the broken ones into a Corrupt folder.</summary>
public sealed class IntegrityChecker(IProcessRunner runner)
{
    public const string FolderName = "Corrupt";
    private static readonly TimeSpan ToolTimeout = TimeSpan.FromMinutes(10);
    private static readonly string[] Videos = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv"];

    public async Task<bool> IsIntactAsync(string path, CancellationToken cancellation)
    {
        if (new FileInfo(path) is not { Exists: true, Length: > 0 })
        {
            return false;
        }

        var video = IsVideo(path);
        var result = await runner.RunAsync(
            video ? "ffmpeg" : "magick",
            video ? ["-v", "error", "-i", path, "-f", "null", "-"] : ["identify", "-regard-warnings", "-verbose", path],
            ToolTimeout, cancellation).ConfigureAwait(false);
        if (result.ExitCode == 0 || (!video && OnlyHarmlessWarnings(result.Errors)))
        {
            return true;
        }

        return Path.GetExtension(path).Equals(".dng", StringComparison.OrdinalIgnoreCase)
            && await IsWholeRawAsync(path, cancellation).ConfigureAwait(false);
    }

    // What the first bytes say wins over the name: Matroska is video; JPEG, PNG and TIFF are pictures.
    private static bool IsVideo(string path)
    {
        Span<byte> head = stackalloc byte[8];
        using (var stream = File.OpenRead(path))
        {
            head = head[..stream.ReadAtLeast(head, head.Length, throwOnEndOfStream: false)];
        }

        if (head.StartsWith((ReadOnlySpan<byte>)[0x1A, 0x45, 0xDF, 0xA3]))
        {
            return true;
        }

        var picture = head.StartsWith((ReadOnlySpan<byte>)[0xFF, 0xD8, 0xFF])
            || head.StartsWith((ReadOnlySpan<byte>)[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            || head.StartsWith("II*\0"u8) || head.StartsWith("MM\0*"u8);
        return !picture && Videos.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase);
    }

    private static bool OnlyHarmlessWarnings(string errors)
    {
        var lines = errors.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return lines.Length > 0 && lines.All(l => l.Contains("Ignoring invalid time value", StringComparison.Ordinal));
    }

    // ImageMagick cannot decode every raw file (DNG with JPEG XL tiles, for one). Such a file is accepted when
    // every block of picture data its directory lists lies inside the file. Damage within a block is not seen.
    private async Task<bool> IsWholeRawAsync(string path, CancellationToken cancellation)
    {
        var result = await runner.RunAsync(
            "exiftool", ["-j", "-m", "-a", "-n", "-b", "-G1", "-TileOffsets", "-TileByteCounts", "-StripOffsets",
                "-StripByteCounts", path], ToolTimeout, cancellation).ConfigureAwait(false);
        if (result.ExitCode != 0)
        {
            return false;
        }

        using var json = JsonDocument.Parse(result.Output);
        var tags = json.RootElement[0].EnumerateObject().ToDictionary(p => p.Name, p => p.Value.ToString());
        var length = new FileInfo(path).Length;
        var blocks = 0;
        foreach (var (name, offsets) in tags.Where(t => t.Key.EndsWith("Offsets", StringComparison.Ordinal)))
        {
            if (!tags.TryGetValue(name.Replace("Offsets", "ByteCounts", StringComparison.Ordinal), out var counts))
            {
                return false;
            }

            var starts = offsets.Split(' ');
            var sizes = counts.Split(' ');
            if (starts.Length != sizes.Length)
            {
                return false;
            }

            for (var i = 0; i < starts.Length; i++)
            {
                if (!long.TryParse(starts[i], CultureInfo.InvariantCulture, out var start)
                    || !long.TryParse(sizes[i], CultureInfo.InvariantCulture, out var size)
                    || size <= 0 || start + size > length)
                {
                    return false;
                }

                blocks++;
            }
        }

        return blocks > 0;
    }

    /// <summary>Checks the files side by side, up to the dedup parallel limit, and returns the broken ones.</summary>
    public async Task<HashSet<string>> BrokenAsync(IEnumerable<string> paths, int parallelLimit, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(paths);
        var broken = new System.Collections.Concurrent.ConcurrentBag<string>();
        await Parallel.ForEachAsync(
            paths, new ParallelOptions { MaxDegreeOfParallelism = parallelLimit, CancellationToken = cancellation },
            async (path, token) =>
            {
                if (!await IsIntactAsync(path, token).ConfigureAwait(false))
                {
                    broken.Add(path);
                }
            }).ConfigureAwait(false);
        return broken.ToHashSet();
    }

    /// <param name="groups">Files that stand or fall together, such as a Live Photo.</param>
    public async Task<IReadOnlyList<PlannedMove>> QuarantineAsync(
        IEnumerable<IReadOnlyList<string>> groups, string root, string journalPath, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(groups);
        var journal = new RenameJournal(journalPath);
        var names = new NameReservations();
        var moved = new List<PlannedMove>();
        foreach (var group in groups)
        {
            var intact = true;
            foreach (var file in group)
            {
                intact &= await IsIntactAsync(file, cancellation).ConfigureAwait(false);
            }

            if (intact)
            {
                continue;
            }

            foreach (var file in group.Where(File.Exists))
            {
                var relative = Path.GetRelativePath(root, file);
                var folder = Path.Combine(root, FolderName, Path.GetDirectoryName(relative) ?? "");
                var move = new PlannedMove(file, names.Reserve(folder, Path.GetFileName(relative)));
                journal.Apply([move]);
                moved.Add(move);
            }
        }

        return moved;
    }
}
