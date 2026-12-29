using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Input;
using MediaProcessing.Core.Metadata;

namespace MediaProcessing.Core.Exports;

/// <summary>What an export says about one media file. Anything the file already records wins over it.</summary>
public sealed record ImportInfo
{
    public DateTimeOffset? Utc { get; init; }

    /// <summary>A camera time in <c>yyyy:MM:dd HH:mm:ss</c>, preferred over <see cref="Utc"/>.</summary>
    public string? LocalStamp { get; init; }
    public double? Latitude { get; init; }
    public double? Longitude { get; init; }
    public Dictionary<string, string> Fields { get; } = new(StringComparer.Ordinal);
    public List<string> Keywords { get; } = [];
    public string Suffix { get; init; } = "";
    public string? Batch { get; init; }
    public string? Cover { get; init; }

    public void Apply(MediaTags tags, PendingMetadata pending, string? homeTimeZone)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(pending);
        if (CaptureDate.Parse(tags.Find("DateTimeOriginal")) is null)
        {
            var stamp = LocalStamp;
            if (stamp is null && Utc is { } utc)
            {
                var local = homeTimeZone is null ? utc : TimeZoneInfo.ConvertTime(utc, TimeZoneInfo.FindSystemTimeZoneById(homeTimeZone));
                stamp = local.ToString("yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture);
                var offset = local.ToString("zzz", CultureInfo.InvariantCulture);
                pending.Set("OffsetTimeOriginal", offset);
                pending.Set("OffsetTime", offset);
                pending.Set("OffsetTimeDigitized", offset);
            }

            if (stamp is not null)
            {
                pending.Set("AllDates", stamp);
                pending.Set("DateTimeOriginal", stamp);
            }
        }

        if (Latitude is { } latitude && Longitude is { } longitude && tags.Find("GPSLatitude") is null)
        {
            pending.Set("GPSLatitude", Math.Abs(latitude).ToString(CultureInfo.InvariantCulture));
            pending.Set("GPSLatitudeRef", latitude >= 0 ? "N" : "S");
            pending.Set("GPSLongitude", Math.Abs(longitude).ToString(CultureInfo.InvariantCulture));
            pending.Set("GPSLongitudeRef", longitude >= 0 ? "E" : "W");
        }

        foreach (var (field, value) in Fields)
        {
            pending.Set(field, value);
        }

        foreach (var keyword in Keywords)
        {
            pending.AddKeyword(keyword);
        }
    }

    public void Describe(string text)
    {
        if (!string.IsNullOrWhiteSpace(text))
        {
            Fields["XMP:Description"] = text;
            Fields["IPTC:Caption-Abstract"] = text;
            Fields["EXIF:ImageDescription"] = text;
        }
    }
}

public sealed record ImportItem(string Path, ImportInfo Info);

/// <summary>Files of one export under one root, with the archives they came from and what was wrong.</summary>
public sealed record ImportPlan(string Root, IReadOnlyList<ImportItem> Items)
{
    public string? Gallery { get; init; }
    public IReadOnlyList<(string Zip, ZipResult Result)> Archives { get; init; } = [];
    public IReadOnlyList<(string Item, string Problem)> Problems { get; init; } = [];
}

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
            throw new Diagnostics.FatalRunException($"'{path}' is not valid JSON: {ex.Message}", ex);
        }
    }
}
