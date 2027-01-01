using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Contracts;

public interface IMetadataReader
{
    MediaTags Read(string path);
}
