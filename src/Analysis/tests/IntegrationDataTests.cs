using System.IO.Compression;

namespace MediaProcessing.Core.Tests;

public sealed class IntegrationDataTests : IDisposable
{
    private readonly TempFolder _temp = new();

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
    public void Leaves_an_existing_folder_alone()
    {
        var zip = MakeZip("two.txt");
        var folder = Path.Combine(_temp.Path, "extracted");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "one.txt"), "x");

        IntegrationData.Ensure(zip, folder);

        Assert.False(File.Exists(Path.Combine(folder, "two.txt")));
    }

    [Fact]
    public void Returns_null_without_an_archive_or_folder()
    {
        Assert.Null(IntegrationData.Ensure(null, Path.Combine(_temp.Path, "x")));
        Assert.Null(IntegrationData.Ensure(Path.Combine(_temp.Path, "missing.zip"), Path.Combine(_temp.Path, "x")));
        Assert.Null(IntegrationData.Ensure(MakeZip("a.txt"), null));
    }

    [Fact]
    [Trait("Category", "Integration")]
    public void Real_archive_extracts_when_configured()
    {
        IntegrationData.Ensure();
        var zip = Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA_ZIP");
        var folder = Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA");
        if (zip is null || folder is null)
        {
            Assert.Skip("Set MEDIAPROCESSING_TEST_DATA_ZIP and MEDIAPROCESSING_TEST_DATA to run.");
            return;
        }

        Assert.NotNull(IntegrationData.Ensure(zip, folder));
    }
}
