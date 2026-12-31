using MediaProcessing.Core.Contracts;

namespace MediaProcessing.Exports;

public static class ExportImporters
{
    /// <summary>One importer for each kind of export.</summary>
    public static IReadOnlyList<IExportImporter> All() =>
        [new SnapchatImporter(), new InstagramImporter(), new TikTokImporter()];
}
