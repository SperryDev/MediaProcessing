using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Exports;

internal sealed class InstagramImporter : IExportImporter
{
    public PipelineKind Kind => PipelineKind.Instagram;

    public Task<IReadOnlyList<ImportPlan>> ImportAsync(ImportRequest request, CancellationToken cancellation) =>
        Task.FromResult(InstagramImport.Prepare(request.Source, request.Temp));
}
