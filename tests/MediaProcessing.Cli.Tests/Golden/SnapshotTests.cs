using MediaProcessing.Core.Exports;

namespace MediaProcessing.Cli.Tests.Golden;

public sealed class SnapshotTests
{
    [Fact]
    public void Loads_the_json_written_by_the_export_script()
    {
        const string json = """{"files":[{"path":"a/1.jpg","contentHash":"AB","fields":{"IFD0:Make":"Apple"}}]}""";

        var file = Assert.Single(Snapshot.Parse(json).Files);

        Assert.Equal(("a/1.jpg", "AB", "Apple"), (file.Path, file.ContentHash, file.Fields["IFD0:Make"]));
    }

    [Theory]
    [InlineData("{}")]
    [InlineData("""{"files":[{"path":"a"}]}""")]
    public void An_incomplete_snapshot_is_rejected(string json) =>
        Assert.Throws<FormatException>(() => Snapshot.Parse(json));
}
