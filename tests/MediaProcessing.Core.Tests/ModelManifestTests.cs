using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Tests;

public sealed class ModelManifestTests
{
    private const string Hash = "e4165e3a71af97f1b4820da61079826d8752a2088e313af0c7d346796c38eff5";

    private static string Entry(string url = "https://example.test/m.onnx", string hash = Hash, string licence = "MIT") =>
        $$"""{"models":[{"name":"m","file":"m.onnx","url":"{{url}}","sha256":"{{hash}}","licence":"{{licence}}"}]}""";

    [Fact]
    public void A_complete_entry_is_accepted() => Assert.Equal("m", Assert.Single(ModelManifest.Parse(Entry())).Name);

    [Theory]
    [InlineData("", Hash, "MIT", "url")]
    [InlineData("http://example.test/m.onnx", Hash, "MIT", "url")]
    [InlineData("https://example.test/m.onnx", "", "MIT", "sha256")]
    [InlineData("https://example.test/m.onnx", "abc", "MIT", "sha256")]
    [InlineData("https://example.test/m.onnx", Hash, "", "licence")]
    public void An_entry_without_a_url_hash_or_licence_is_rejected(string url, string hash, string licence, string named)
    {
        var error = Assert.Throws<FormatException>(() => ModelManifest.Parse(Entry(url, hash, licence)));
        Assert.Contains(named, error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public void The_shipped_manifest_is_valid() => Assert.NotEmpty(ModelManifest.Shipped());
}
