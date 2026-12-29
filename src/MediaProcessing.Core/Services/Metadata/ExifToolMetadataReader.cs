using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Exports;
using MediaProcessing.Core.Services.Tools;
using MetadataExtractor;
using MetadataExtractor.Formats.Exif;
using MetadataExtractor.Formats.QuickTime;
using Directory = MetadataExtractor.Directory;

namespace MediaProcessing.Core.Services.Metadata;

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
