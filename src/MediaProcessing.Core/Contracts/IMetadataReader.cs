using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Exports;
using MediaProcessing.Core.Services.Metadata;
using MetadataExtractor;
using MetadataExtractor.Formats.Exif;
using MetadataExtractor.Formats.QuickTime;
using Directory = MetadataExtractor.Directory;

namespace MediaProcessing.Core.Contracts;

public interface IMetadataReader
{
    MediaTags Read(string path);
}
