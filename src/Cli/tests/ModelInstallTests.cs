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
    public void The_install_builds_art_and_scene_only_while_they_are_missing()
    {
        Assert.Equal(["art", "scene"], ModelInstallPlan.For([], _temp.Path, "tools").Builds.Select(b => b.Name));

        _temp.File("art-classifier.onnx", "x");

        Assert.Equal(["scene"], ModelInstallPlan.For([], _temp.Path, "tools").Builds.Select(b => b.Name));
    }

    [Fact]
    public void Each_build_runs_its_tool_script_into_the_model_folder()
    {
        var scene = ModelInstallPlan.For([], _temp.Path, "tools").Builds.Single(b => b.Name == "scene");

        Assert.Equal(Path.Combine("tools", "New-SceneModel.ps1"), scene.Script);
        Assert.Equal(_temp.Path, scene.OutputRoot);
    }
}
