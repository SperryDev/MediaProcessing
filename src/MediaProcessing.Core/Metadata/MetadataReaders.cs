using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Tools;
using MetadataExtractor;
using MetadataExtractor.Formats.Exif;
using MetadataExtractor.Formats.QuickTime;
using Directory = MetadataExtractor.Directory;

namespace MediaProcessing.Core.Metadata;

public interface IMetadataReader
{
    MediaTags Read(string path);
}

public sealed class ExifToolMetadataReader(ExifToolSession exiftool) : IMetadataReader
{
    public MediaTags Read(string path)
    {
        var reply = exiftool.Execute(["-json", "-G1", "-n", path]);
        var tags = new Dictionary<string, string>(StringComparer.Ordinal);
        if (reply.Output.Length > 0)
        {
            using var document = JsonDocument.Parse(reply.Output);
            foreach (var property in document.RootElement[0].EnumerateObject())
            {
                tags[property.Name] = property.Value.ValueKind == JsonValueKind.Array
                    ? string.Join("; ", property.Value.EnumerateArray().Select(v => v.ToString()))
                    : property.Value.ToString();
            }
        }

        return new MediaTags(tags);
    }
}

/// <summary>
/// Reads the tags the pipeline needs inside this process, which is much faster than asking exiftool.
/// HEIC and files it cannot read go to the fallback.
/// </summary>
public sealed class FastMetadataReader(IMetadataReader fallback) : IMetadataReader
{
    private static readonly (string Name, int Tag)[] ImageTags =
    [
        ("Make", ExifDirectoryBase.TagMake),
        ("Model", ExifDirectoryBase.TagModel),
        ("Software", ExifDirectoryBase.TagSoftware),
        ("ImageDescription", ExifDirectoryBase.TagImageDescription),
        ("DateTimeOriginal", ExifDirectoryBase.TagDateTimeOriginal),
        ("CreateDate", ExifDirectoryBase.TagDateTimeDigitized),
        ("OffsetTimeOriginal", ExifDirectoryBase.TagTimeZoneOriginal),
    ];

    public MediaTags Read(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        var extension = Path.GetExtension(path);
        if (extension.Equals(".heic", StringComparison.OrdinalIgnoreCase)
            || extension.Equals(".heif", StringComparison.OrdinalIgnoreCase))
        {
            return fallback.Read(path);
        }

        try
        {
            return Map(ImageMetadataReader.ReadMetadata(path));
        }
        catch (Exception ex) when (ex is ImageProcessingException or MetadataException or ArgumentException
            or IndexOutOfRangeException or EndOfStreamException)
        {
            return fallback.Read(path);
        }
    }

    private static MediaTags Map(IReadOnlyList<Directory> directories)
    {
        var tags = new Dictionary<string, string>(StringComparer.Ordinal);
        foreach (var directory in directories)
        {
            if (directory is ExifDirectoryBase)
            {
                foreach (var (name, tag) in ImageTags)
                {
                    Add(tags, "Exif:" + name, directory.GetString(tag));
                }

                Add(tags, "Exif:UserComment", directory.GetDescription(ExifDirectoryBase.TagUserComment));
                Add(tags, "Exif:SubSecTimeOriginal", directory.GetString(ExifDirectoryBase.TagSubsecondTimeOriginal));
            }
            else if (directory is QuickTimeTrackHeaderDirectory
                && directory.TryGetDateTime(QuickTimeTrackHeaderDirectory.TagCreated, out var track))
            {
                Add(tags, "Track:TrackCreateDate", Format(track));
            }
            else if (directory is QuickTimeMovieHeaderDirectory
                && directory.TryGetDateTime(QuickTimeMovieHeaderDirectory.TagCreated, out var movie))
            {
                Add(tags, "QuickTime:CreateDate", Format(movie));
                Add(tags, "QuickTime:MediaCreateDate", Format(movie));
            }
            else if (directory is QuickTimeMetadataHeaderDirectory)
            {
                foreach (var tag in directory.Tags)
                {
                    var name = tag.Name[(tag.Name.LastIndexOf('.') + 1)..].Replace(" ", "", StringComparison.Ordinal);
                    Add(tags, "Keys:" + name, tag.Description);
                }
            }
        }

        AddSubsecondDate(tags);
        return new MediaTags(tags);
    }

    private static void AddSubsecondDate(Dictionary<string, string> tags)
    {
        if (tags.TryGetValue("Exif:DateTimeOriginal", out var date)
            && tags.TryGetValue("Exif:SubSecTimeOriginal", out var fraction))
        {
            tags["Composite:SubSecDateTimeOriginal"] =
                $"{date}.{fraction}{tags.GetValueOrDefault("Exif:OffsetTimeOriginal")}";
        }
    }

    private static string Format(DateTime value) => value.ToString("yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture);

    private static void Add(Dictionary<string, string> tags, string key, string? value)
    {
        if (!string.IsNullOrEmpty(value))
        {
            tags.TryAdd(key, value);
        }
    }
}
