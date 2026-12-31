using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Exports;

internal sealed class SnapchatImporter : IExportImporter
{
    public PipelineKind Kind => PipelineKind.Snapchat;

    public Task<IReadOnlyList<ImportPlan>> ImportAsync(ImportRequest request, CancellationToken cancellation) =>
        Task.FromResult(SnapchatImport.Prepare(request.Source, request.GalleryPath, request.Temp));
}
