using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Tests;

public sealed class AiSettingsTests
{
    [Fact]
    public void Analyses_and_model_paths_are_read()
    {
        var settings = Settings.Parse("""{"ai":["face"],"modelPaths":{"art":"C:/a.onnx"},"modelFolder":"C:/m"}""");

        Assert.Equal(["face"], settings.Ai);
        Assert.Equal("C:/a.onnx", settings.ModelPaths["art"]);
        Assert.Equal("C:/m", settings.ModelFolder);
    }

    [Fact]
    public void Nsfw_detector_defaults_match_the_rule()
    {
        var detector = Settings.Default.NsfwDetector;

        Assert.True(detector.Enabled);
        Assert.Equal(0.5, detector.Confidence);
        Assert.Equal("auto", detector.Provider);
    }

    [Fact]
    public void Nsfw_detector_confidence_and_provider_are_read_from_the_settings_file()
    {
        var settings = Settings.Parse("""{"nsfwDetector":{"enabled":false,"confidence":0.7,"provider":"cpu"}}""");

        Assert.False(settings.NsfwDetector.Enabled);
        Assert.Equal(0.7, settings.NsfwDetector.Confidence);
        Assert.Equal("cpu", settings.NsfwDetector.Provider);
    }

    [Theory]
    [InlineData("""{"ai":["faces"]}""")]
    [InlineData("""{"ai":"face"}""")]
    [InlineData("""{"modelPaths":[]}""")]
    public void Wrong_values_are_refused(string json) => Assert.Throws<FormatException>(() => Settings.Parse(json));
}
