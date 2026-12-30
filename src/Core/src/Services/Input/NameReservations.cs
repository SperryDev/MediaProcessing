using System.Globalization;

namespace MediaProcessing.Core.Services.Input;

/// <summary>Hands out file names that are free on disk and not yet promised to another file of this run.</summary>
public sealed class NameReservations(Func<string, bool>? isTaken = null)
{
    private readonly HashSet<string> _reserved = new(StringComparer.OrdinalIgnoreCase);

    public string Reserve(string folder, string fileName)
    {
        var stem = Path.GetFileNameWithoutExtension(fileName);
        var extension = Path.GetExtension(fileName);
        var path = Path.Combine(folder, fileName);
        for (var i = 1; File.Exists(path) || Directory.Exists(path) || isTaken?.Invoke(path) == true || !_reserved.Add(path); i++)
        {
            path = Path.Combine(folder, string.Create(CultureInfo.InvariantCulture, $"{stem}_{i:D3}{extension}"));
        }

        return path;
    }
}
