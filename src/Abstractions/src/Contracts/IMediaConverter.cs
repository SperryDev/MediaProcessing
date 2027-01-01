using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Contracts;

/// <summary>Converts staged copies without changing them. One is made for each chunk and then disposed.</summary>
public interface IMediaConverter : IDisposable
{
    Task<IReadOnlyList<ConversionResult>> ConvertAllAsync(
        IReadOnlyList<(string Source, MediaTags Tags)> files, CancellationToken cancellation);
}
