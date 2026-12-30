namespace MediaProcessing.Core.Tests;

// One per test run, registered in IntegrationFixtures.cs. Integration tests ask it for the personal files they need:
// the archive is extracted on first use, and a test that lacks a file is skipped with the exact list of what is missing.
public sealed class IntegrationFiles
{
    public static readonly string[] DataFolders = ["gallary_test", "insta_test", "main_gallery_test", "snap_test", "tiktok_test"];

    private readonly Lazy<string?> _data = new(() => IntegrationData.Ensure());

    // Extracts the archive the first time an integration test asks for it.
    public string? Data => _data.Value;

    public void RequireData()
    {
        if (Data is null)
        {
            Assert.Skip("Set MEDIAPROCESSING_TEST_DATA_ZIP and MEDIAPROCESSING_TEST_DATA to extract the test archive.");
            return;
        }

        var missing = MissingFiles(Data, DataFolders);
        if (missing.Count > 0)
        {
            Assert.Skip($"The test data folder {Data} is missing: {string.Join(", ", missing)}.");
        }
    }

    // Returns the folder named by an environment variable, or skips when it is unset or lacks the listed files.
    public static string RequireFolder(string variable, params string[] files)
    {
        var folder = Environment.GetEnvironmentVariable(variable);
        if (folder is null || !Directory.Exists(folder))
        {
            Assert.Skip($"Set {variable} to an existing folder to run this test.");
            return string.Empty;
        }

        var missing = MissingFiles(folder, files);
        if (missing.Count > 0)
        {
            Assert.Skip($"{variable} is missing: {string.Join(", ", missing)}.");
        }

        return folder;
    }

    // Returns the file named by an environment variable, or skips when it is unset or missing.
    public static string RequireFile(string variable)
    {
        var path = Environment.GetEnvironmentVariable(variable);
        if (path is null || !File.Exists(path))
        {
            Assert.Skip($"Set {variable} to an existing file to run this test.");
            return string.Empty;
        }

        return path;
    }

    // The names that are neither a file nor a folder under `folder`. Empty when everything is present.
    public static IReadOnlyList<string> MissingFiles(string folder, IEnumerable<string> names) =>
        names.Where(name => !File.Exists(Path.Combine(folder, name)) && !Directory.Exists(Path.Combine(folder, name))).ToList();
}
