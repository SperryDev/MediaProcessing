using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Contracts;

/// <summary>Writes a description of a file from its metadata.</summary>
public interface ICaptionWriter
{
    Task EnrichAsync(MediaTags tags, PendingMetadata pending, CancellationToken cancellation);
}
