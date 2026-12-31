using System.IO.Compression;

namespace MediaProcessing.Core.Tests;

public sealed class IntegrationDataTests : IDisposable
{
    private readonly TempFolder _temp = new();

    private readonly IntegrationFiles _files;

    public IntegrationDataTests(IntegrationFiles files) => _files = files;

    public void Dispose() => _temp.Dispose();

    private string MakeZip(params string[] names)
    {
        var zip = Path.Combine(_temp.Path, "data.zip");
        using var archive = ZipFile.Open(zip, ZipArchiveMode.Create);
        foreach (var name in names)
        {
            using var writer = new StreamWriter(archive.CreateEntry(name).Open());
            writer.Write("x");
        }

        return zip;
    }

    [Fact]
    public void Extracts_the_archive_when_the_folder_is_missing()
    {
        var zip = MakeZip("a/one.txt");
        var folder = Path.Combine(_temp.Path, "extracted");

        var result = IntegrationData.Ensure(zip, folder);

        Assert.Equal(folder, result);
        Assert.True(File.Exists(Path.Combine(folder, "a", "one.txt")));
        Assert.False(Directory.Exists(folder + ".extracting"));
    }

    [Fact]
    public void Leaves_a_completed_folder_alone()
    {
        var zip = MakeZip("two.txt");
        var folder = Path.Combine(_temp.Path, "extracted");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, ".complete"), "x");

        IntegrationData.Ensure(zip, folder);

        Assert.False(File.Exists(Path.Combine(folder, "two.txt")));
    }

    [Fact]
    public void Rebuilds_a_folder_without_the_completion_marker()
    {
        var zip = MakeZip("two.txt");
        var folder = Path.Combine(_temp.Path, "extracted");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "one.txt"), "x");

        IntegrationData.Ensure(zip, folder);

        Assert.True(File.Exists(Path.Combine(folder, "two.txt")));
        Assert.False(File.Exists(Path.Combine(folder, "one.txt")));
    }

    [Fact]
    public void Returns_null_without_an_archive_or_folder()
    {
        Assert.Null(IntegrationData.Ensure(null, Path.Combine(_temp.Path, "x")));
        Assert.Null(IntegrationData.Ensure(Path.Combine(_temp.Path, "missing.zip"), Path.Combine(_temp.Path, "x")));
        Assert.Null(IntegrationData.Ensure(MakeZip("a.txt"), null));
    }

    [Theory]
    [Trait("Category", "Integration")]
    [InlineData("insta_test")]
    [InlineData("snap_test")]
    [InlineData("main_gallery_test")]
    [InlineData("gallary_test")]
    [InlineData("tiktok_test")]
    public void Each_test_set_copies_into_the_run_folder(string set)
    {
        _files.RequireData();
        var work = _files.FreshCopy(set);
        Assert.NotEmpty(Directory.EnumerateFileSystemEntries(work));
    }
}
