namespace MediaProcessing.Core.Tests;

public sealed class IntegrationFilesTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    [Fact]
    public void Missing_files_are_listed_by_name()
    {
        _temp.File("present.onnx");

        var missing = IntegrationFiles.MissingFiles(_temp.Path, ["present.onnx", "absent.onnx"]);

        Assert.Equal("absent.onnx", Assert.Single(missing));
    }

    [Fact]
    public void Folders_count_as_present()
    {
        Directory.CreateDirectory(Path.Combine(_temp.Path, "snap_test"));

        Assert.Empty(IntegrationFiles.MissingFiles(_temp.Path, ["snap_test"]));
    }
}
