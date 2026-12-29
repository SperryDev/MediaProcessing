using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Exports;

internal static class Json
{
    public static JsonElement? Get(JsonElement element, params string[] path)
    {
        foreach (var name in path)
        {
            if (element.ValueKind != JsonValueKind.Object || !element.TryGetProperty(name, out element))
            {
                return null;
            }
        }

        return element;
    }

    /// <summary>A text property, or null when it is missing or a placeholder.</summary>
    public static string? Text(JsonElement element, string name) =>
        Get(element, name) is { ValueKind: JsonValueKind.String } value
        && value.GetString() is { Length: > 0 } text && text is not ("N/A" or "None")
            ? text
            : null;

    public static IEnumerable<JsonElement> Items(JsonElement? element) => element switch
    {
        { ValueKind: JsonValueKind.Array } array => array.EnumerateArray(),
        { ValueKind: JsonValueKind.Object } single => [single],
        _ => [],
    };

    public static JsonElement Load(string path)
    {
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(path));
            return document.RootElement.Clone();
        }
        catch (JsonException ex)
        {
            throw new FatalRunException($"'{path}' is not valid JSON: {ex.Message}", ex);
        }
    }
}
