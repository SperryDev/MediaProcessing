using System.Text.Json;

namespace MediaProcessing.Core.Models;

public sealed record ModelEntry(string Name, string File, Uri Url, string Sha256, string Licence);

/// <summary>
/// The models that may be downloaded. The list ships with the program, so the expected hashes never come from the
/// same place as the files.
/// </summary>
public static class ModelManifest
{
    public static IReadOnlyList<ModelEntry> Shipped()
    {
        using var stream = typeof(ModelManifest).Assembly.GetManifestResourceStream("models.json")
            ?? throw new InvalidOperationException("The model manifest is not part of this build.");
        using var reader = new StreamReader(stream);
        return Parse(reader.ReadToEnd());
    }

    public static IReadOnlyList<ModelEntry> Parse(string json)
    {
        using var document = JsonDocument.Parse(json);
        return [.. document.RootElement.GetProperty("models").EnumerateArray().Select(Read)];
    }

    private static ModelEntry Read(JsonElement entry)
    {
        string Text(string name) =>
            entry.TryGetProperty(name, out var value) && value.GetString() is { Length: > 0 } text
                ? text
                : throw new FormatException($"A model entry has no {name}.");

        var name = Text("name");
        var file = Text("file");
        if (!Uri.TryCreate(Text("url"), UriKind.Absolute, out var url) || url.Scheme != Uri.UriSchemeHttps)
        {
            throw new FormatException($"Model '{name}': the url must use https.");
        }

        var hash = Text("sha256");
        if (hash.Length != 64 || !hash.All(char.IsAsciiHexDigit))
        {
            throw new FormatException($"Model '{name}': sha256 must be 64 hexadecimal digits.");
        }

        if (Path.GetFileName(file) != file)
        {
            throw new FormatException($"Model '{name}': file must be a plain file name.");
        }

        return new ModelEntry(name, file, url, hash.ToLowerInvariant(), Text("licence"));
    }
}
