using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Exports;

internal sealed class TikTokImporter : IExportImporter
{
    public PipelineKind Kind => PipelineKind.TikTok;

    public async Task<IReadOnlyList<ImportPlan>> ImportAsync(ImportRequest request, CancellationToken cancellation)
    {
        var handler = request.Downloads ?? throw new FatalRunException("No download handler was provided for TikTok.");
        return [await new TikTokImport(handler, request.Wait)
            .PrepareAsync(request.Source, request.Cache, request.Known, cancellation).ConfigureAwait(false)];
    }
}
