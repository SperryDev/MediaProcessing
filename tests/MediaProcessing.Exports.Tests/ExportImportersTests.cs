using MediaProcessing.Core.Models;

namespace MediaProcessing.Exports.Tests;

public sealed class ExportImportersTests
{
    [Fact]
    public void The_default_composition_has_an_importer_for_each_export()
    {
        var kinds = ExportImporters.All().Select(i => i.Kind).Order();

        Assert.Equal([PipelineKind.Snapchat, PipelineKind.Instagram, PipelineKind.TikTok], kinds);
    }
}
