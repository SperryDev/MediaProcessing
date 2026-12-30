using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Contracts;

/// <summary>Turns one kind of data export into files with what the export says about them.</summary>
public interface IExportImporter
{
    PipelineKind Kind { get; }

    Task<IReadOnlyList<ImportPlan>> ImportAsync(ImportRequest request, CancellationToken cancellation);
}
