using MediaProcessing.Analysis;

namespace MediaProcessing.Cli.Tests;

public sealed class ModelInstallTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private static readonly IReadOnlyList<ModelEntry> Manifest =
    [
        new("llm", "llm.gguf", new Uri("https://example.test/llm"), "00", "MIT"),
        new("nsfw", "nsfw.onnx", new Uri("https://example.test/nsfw"), "00", "AGPL-3.0"),
    ];

    [Fact]
    public void The_install_downloads_every_model_except_the_language_model()
    {
        var plan = ModelInstallPlan.For(Manifest, _temp.Path, "tools");

        Assert.Equal(["nsfw"], plan.Downloads);
    }

    [Fact]
    public void The_install_builds_nothing_because_every_model_is_downloaded()
    {
        Assert.Empty(ModelInstallPlan.For(Manifest, _temp.Path, "tools").Builds);
    }
}
