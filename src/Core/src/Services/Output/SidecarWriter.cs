using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Services.Output;

/// <summary>Writes sidecars next to delivered media. An existing sidecar is never overwritten.</summary>
public sealed class SidecarWriter(ExifToolSession exiftool)
{
    private static readonly JsonSerializerOptions Options = new() { WriteIndented = true };
    private static readonly string[] DescriptionTags = ["Description", "ImageDescription", "Caption-Abstract"];

    public static bool WritesXmp(OutputLayout layout) =>
        layout is OutputLayout.PhotoPrism or OutputLayout.Flat or OutputLayout.Lightroom;

    public static bool WritesJson(OutputLayout layout) =>
        layout is OutputLayout.Lightroom or OutputLayout.GooglePhotos;

    public void Write(string media, OutputLayout layout)
    {
        if (WritesXmp(layout))
        {
            WriteXmp(media);
        }

        if (WritesJson(layout))
        {
            WriteJson(media);
        }
    }

    // name.xmp, or name.ext.xmp when another file of the same name already has one.
    private void WriteXmp(string media)
    {
        var path = Path.ChangeExtension(media, ".xmp");
        if (File.Exists(path))
        {
            path = media + ".xmp";
        }

        if (File.Exists(path))
        {
            return;
        }

        var description = Description(new ExifToolMetadataReader(exiftool).Read(media));
        string[] extra = description is null ? [] : ["-XMP-dc:Description=" + description];
        var reply = exiftool.Execute(["-tagsFromFile", media, "-all:all", .. extra, path]);
        if (!File.Exists(path))
        {
            throw new ToolFailedException($"exiftool could not write '{path}': {reply.Errors}");
        }
    }

    private static string? Description(MediaTags tags) =>
        DescriptionTags.Select(tags.Find).FirstOrDefault(v => !string.IsNullOrWhiteSpace(v));

    private void WriteJson(string media)
    {
        var path = media + ".json";
        if (File.Exists(path))
        {
            return;
        }

        var tags = new ExifToolMetadataReader(exiftool).Read(media);
        var json = new Dictionary<string, object>
        {
            ["title"] = Path.GetFileName(media),
            ["description"] = Description(tags) ?? "",
        };
        if (CaptureDate.Best(tags, Path.GetExtension(media)) is { } date)
        {
            var taken = new DateTimeOffset(date.Local, date.Offset ?? TimeZoneInfo.Local.GetUtcOffset(date.Local));
            json["photoTakenTime"] = new
            {
                timestamp = taken.ToUnixTimeSeconds().ToString(CultureInfo.InvariantCulture),
                formatted = taken.UtcDateTime.ToString("MMM d, yyyy, h:mm:ss tt 'UTC'", CultureInfo.InvariantCulture),
            };
        }

        if (OffsetPlan.Coordinate(tags, "GPSLatitude", 'S') is { } latitude
            && OffsetPlan.Coordinate(tags, "GPSLongitude", 'W') is { } longitude)
        {
            var geo = new
            {
                latitude = Math.Round(latitude, 7),
                longitude = Math.Round(longitude, 7),
                altitude = 0.0,
                latitudeSpan = 0.0,
                longitudeSpan = 0.0,
            };
            json["geoData"] = geo;
            json["geoDataExif"] = geo;
        }

        var people = (tags.Find("PersonInImage") ?? "")
            .Split(',', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
        if (people.Length > 0)
        {
            json["people"] = people.Select(name => new { name }).ToArray();
        }

        File.WriteAllText(path, JsonSerializer.Serialize(json, Options));
    }
}
