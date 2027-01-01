using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Contracts;

/// <summary>Looks at a picture or video and adds what it finds to the pending metadata.</summary>
public interface IImageAnalyzer
{
    Task AnalyzeAsync(
        string path, bool isVideo, MediaTags tags, PendingMetadata pending, string workFolder,
        CancellationToken cancellation);
}
