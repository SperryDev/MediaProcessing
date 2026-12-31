using MediaProcessing.Analysis;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Cli.Tests;

public sealed class AiServicesTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private AiServices Compose(Settings settings) => new(settings, new ProcessRunner(), _temp.Path, null, _ => { });

    [Fact]
    public void Default_settings_give_an_analyzer_and_captions()
    {
        using var ai = Compose(Settings.Default);

        Assert.NotNull(ai.Analyzer);
        Assert.NotNull(ai.Captions);
    }

    [Fact]
    public void No_analyses_give_neither()
    {
        using var ai = Compose(Settings.Default with { Ai = [] });

        Assert.Null(ai.Analyzer);
        Assert.Null(ai.Captions);
    }

    [Fact]
    public void Art_without_a_model_path_is_asked_for_only_when_built_in()
    {
        using var ai = Compose(Settings.Default with { Ai = ["art"] });

        Assert.Equal(BundledModels.Has("art"), ai.Analyzer is not null);
    }
}
