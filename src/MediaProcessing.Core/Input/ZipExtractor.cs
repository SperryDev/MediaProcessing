using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Input;

public sealed record ZipResult(IReadOnlyList<string> Files, IReadOnlyList<string> Problems)
{
    /// <summary>True only when every entry was extracted and every extracted file is accounted for.</summary>
    public bool CanRemoveArchive(IEnumerable<string> accountedFor)
    {
        var accounted = new HashSet<string>(accountedFor, StringComparer.OrdinalIgnoreCase);
        return Problems.Count == 0 && Files.All(accounted.Contains);
    }
}

/// <summary>Extracts an export into one folder, using entry names only. Unsafe entries are reported, not written.</summary>
public static partial class ZipExtractor
{
    private const int MaxName = 200;

    [GeneratedRegex(@"^(CON|PRN|AUX|NUL|COM\d|LPT\d)(\..*)?$", RegexOptions.IgnoreCase)]
    private static partial Regex DeviceName();

    public static ZipResult Extract(string zipPath, string destination, long maxBytes, bool keepFolders = false)
    {
        var files = new List<string>();
        var problems = new List<string>();
        var names = new NameReservations();
        var remaining = maxBytes;
        Directory.CreateDirectory(destination);
        try
        {
            using var zip = System.IO.Compression.ZipFile.OpenRead(zipPath);
            foreach (var entry in zip.Entries)
            {
                if (entry.FullName.EndsWith('/') || entry.FullName.EndsWith('\\'))
                {
                    continue;
                }

                if (!IsSafe(entry.FullName, out var name))
                {
                    problems.Add($"Unsafe entry '{entry.FullName}'.");
                    continue;
                }

                var folder = destination;
                if (keepFolders)
                {
                    var parts = entry.FullName.Split('/', '\\')[..^1]
                        .Where(p => p.Length > 0 && p != "." && p.IndexOfAny(Path.GetInvalidFileNameChars()) < 0
                            && !p.EndsWith('.') && !p.EndsWith(' ') && !DeviceName().IsMatch(p));
                    folder = Directory.CreateDirectory(Path.Combine([destination, .. parts])).FullName;
                }

                var target = names.Reserve(folder, name);
                try
                {
                    using var input = entry.Open();
                    var written = Copy(input, target, remaining);
                    if (written != entry.Length)
                    {
                        throw new InvalidDataException("The entry is incomplete.");
                    }

                    remaining -= written;
                    files.Add(target);
                }
                catch (Exception ex) when (ex is InvalidDataException or IOException or NotSupportedException)
                {
                    File.Delete(target);
                    problems.Add($"Entry '{entry.FullName}': {ex.Message}");
                }
            }
        }
        catch (Exception ex) when (ex is InvalidDataException or IOException or UnauthorizedAccessException)
        {
            problems.Add($"Archive '{zipPath}': {ex.Message}");
        }

        return new ZipResult(files, problems);
    }

    private static bool IsSafe(string entry, out string name)
    {
        var parts = entry.Split('/', '\\');
        name = parts[^1];
        if (entry.StartsWith('/') || entry.StartsWith('\\') || entry.Contains(':', StringComparison.Ordinal)
            || parts.Contains("..") || name.Length == 0 || name is "." || name.EndsWith('.') || name.EndsWith(' ')
            || name.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0 || DeviceName().IsMatch(name))
        {
            return false;
        }

        if (name.Length > MaxName)
        {
            var extension = Path.GetExtension(name);
            name = name[..(MaxName - extension.Length - 4)] + extension;
        }

        return true;
    }

    // The sizes an archive declares cannot be trusted, so the limit is applied to the bytes actually written.
    private static long Copy(Stream input, string target, long limit)
    {
        using var output = new FileStream(target, FileMode.CreateNew);
        var buffer = new byte[81920];
        long total = 0;
        for (int read; (read = input.Read(buffer)) > 0;)
        {
            total += read;
            if (total > limit)
            {
                throw new IOException("The size limit for extracted files was reached.");
            }

            output.Write(buffer, 0, read);
        }

        return total;
    }
}
