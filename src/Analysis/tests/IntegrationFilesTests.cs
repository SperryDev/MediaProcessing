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
    public void Reset_copy_discards_changes_and_leaves_the_master_alone()
    {
        var master = Path.Combine(_temp.Path, "master");
        _temp.File("master/keep.txt");
        var work = Path.Combine(_temp.Path, "work");

        IntegrationFiles.ResetCopy(master, work);
        File.WriteAllText(Path.Combine(work, "changed.txt"), "x");
        File.WriteAllText(Path.Combine(work, "keep.txt"), "changed");
        IntegrationFiles.ResetCopy(master, work);

        Assert.False(File.Exists(Path.Combine(work, "changed.txt")));
        Assert.Equal("x", File.ReadAllText(Path.Combine(work, "keep.txt")));
        Assert.False(File.Exists(Path.Combine(master, "changed.txt")));
    }

    [Fact]
    public void Folders_count_as_present()
    {
        Directory.CreateDirectory(Path.Combine(_temp.Path, "snap_test"));

        Assert.Empty(IntegrationFiles.MissingFiles(_temp.Path, ["snap_test"]));
    }
}
