using MediaProcessing.Core.Exports;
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

    [Theory]
    [InlineData("""{"ai":["faces"]}""")]
    [InlineData("""{"ai":"face"}""")]
    [InlineData("""{"modelPaths":[]}""")]
    public void Wrong_values_are_refused(string json) => Assert.Throws<FormatException>(() => Settings.Parse(json));
}
