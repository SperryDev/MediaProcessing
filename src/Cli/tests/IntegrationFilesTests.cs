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

    [Theory]
    [InlineData(null, "run", "MEDIAPROCESSING_TEST_SOURCE")]
    [InlineData("pick", null, "MEDIAPROCESSING_TEST_RUN")]
    [InlineData("absent", "run", "MEDIAPROCESSING_TEST_SOURCE")]
    [InlineData("..", "run", "MEDIAPROCESSING_TEST_SOURCE")]
    [InlineData("pick/deeper", "run", "MEDIAPROCESSING_TEST_SOURCE")]
    [InlineData("pick", "master", "MEDIAPROCESSING_TEST_RUN")]
    [InlineData("pick", "master/pick", "MEDIAPROCESSING_TEST_RUN")]
    [InlineData("pick", ".", "MEDIAPROCESSING_TEST_RUN")]
    public void Unsafe_or_unset_run_settings_name_the_variable(string? source, string? run, string variable)
    {
        var master = Path.Combine(_temp.Path, "master");
        Directory.CreateDirectory(Path.Combine(master, "pick", "deeper"));

        var problem = IntegrationFiles.RunProblem(master, source, run is null ? null : Path.Combine(_temp.Path, run));

        Assert.Contains(variable, problem);
    }

    [Fact]
    public void A_folder_of_the_master_can_be_copied_beside_it()
    {
        var master = Path.Combine(_temp.Path, "master");
        Directory.CreateDirectory(Path.Combine(master, "pick"));

        // The run folder name starts with the master's, which must not count as being inside it.
        Assert.Null(IntegrationFiles.RunProblem(master, "pick", master + "-run", Path.Combine(_temp.Path, "data.zip")));
    }

    [Fact]
    public void A_run_folder_holding_the_archive_is_refused()
    {
        var master = Path.Combine(_temp.Path, "master");
        Directory.CreateDirectory(Path.Combine(master, "pick"));
        var run = Path.Combine(_temp.Path, "run");

        var problem = IntegrationFiles.RunProblem(master, "pick", run, Path.Combine(run, "data.zip"));

        Assert.Contains("MEDIAPROCESSING_TEST_RUN", problem);
    }

    [Fact]
    public void Folders_count_as_present()
    {
        Directory.CreateDirectory(Path.Combine(_temp.Path, "snap_test"));

        Assert.Empty(IntegrationFiles.MissingFiles(_temp.Path, ["snap_test"]));
    }
}
