using System.Globalization;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;

namespace MediaProcessing.Core.Services.Repair;

/// <summary>
/// Gives a file the extension its content calls for, when it has none or names a different still format.
/// </summary>
public static class ExtensionRepair
{
    private static readonly HashSet<string> Stills = new(StringComparer.OrdinalIgnoreCase) { ".jpg", ".png", ".webp" };

    private static readonly HashSet<string> Companions =
        new(StringComparer.OrdinalIgnoreCase) { ".xmp", ".json", ".aae", ".mov" };

    /// <summary>Renames each file together with its sidecars and pair partner. Returns every move made.</summary>
    public static IReadOnlyList<PlannedMove> Apply(IEnumerable<string> files)
    {
        ArgumentNullException.ThrowIfNull(files);
        var moves = new List<PlannedMove>();
        foreach (var file in files)
        {
            if (!File.Exists(file) || ContentSniffer.Extension(file) is not { } extension || !IsWrong(file, extension))
            {
                continue;
            }

            var folder = Path.GetDirectoryName(Path.GetFullPath(file))!;
            var name = Path.GetExtension(file).Length == 0 ? Path.GetFileName(file) : Path.GetFileNameWithoutExtension(file);
            // Sidecars and the video of a Live Photo follow the file. Other media with the same name does not.
            var companions = Directory.EnumerateFiles(folder)
                .Where(f => !Path.GetFileName(f).Equals(Path.GetFileName(file), StringComparison.OrdinalIgnoreCase)
                    && Path.GetFileNameWithoutExtension(f).Equals(name, StringComparison.OrdinalIgnoreCase)
                    && Companions.Contains(Path.GetExtension(f)))
                .Order(StringComparer.OrdinalIgnoreCase)
                .ToList();
            var mine = companions.Where(f => !Path.GetExtension(f).Equals(extension, StringComparison.OrdinalIgnoreCase))
                .Select(f => Path.GetExtension(f))
                .ToList();

            var stem = name;
            for (var i = 1; mine.Append(extension).Any(e => File.Exists(Path.Combine(folder, stem + e))); i++)
            {
                stem = string.Create(CultureInfo.InvariantCulture, $"{name}_{i:D3}");
            }

            Move(file, Path.Combine(folder, stem + extension), moves);
            if (stem != name)
            {
                foreach (var end in mine)
                {
                    Move(Path.Combine(folder, name + end), Path.Combine(folder, stem + end), moves);
                }
            }
        }

        return moves;
    }

    // Containers share brands, so only the plain still formats are trusted to overrule a name.
    private static bool IsWrong(string file, string extension)
    {
        var current = Path.GetExtension(file);
        if (current.Length == 0)
        {
            return true;
        }

        var normal = current.Equals(".jpeg", StringComparison.OrdinalIgnoreCase) ? ".jpg" : current;
        return Stills.Contains(normal) && Stills.Contains(extension)
            && !normal.Equals(extension, StringComparison.OrdinalIgnoreCase);
    }

    private static void Move(string from, string to, List<PlannedMove> moves)
    {
        SafeFile.Move(from, to);
        moves.Add(new PlannedMove(from, to));
    }
}
