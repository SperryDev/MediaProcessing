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
    public void Art_without_a_model_path_is_not_asked_for_until_it_is_built()
    {
        using var ai = Compose(Settings.Default with { Ai = ["art"] });

        Assert.Null(ai.Analyzer);
    }

    [Fact]
    public void Art_is_asked_for_once_it_is_built_in_the_model_folder()
    {
        _temp.File("art-classifier.onnx", "x");
        using var ai = Compose(Settings.Default with { Ai = ["art"] });

        Assert.NotNull(ai.Analyzer);
    }
}
