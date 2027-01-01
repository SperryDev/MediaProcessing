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

    // A fresh copy of one test set (a folder of the master) under MEDIAPROCESSING_TEST_RUN/<set>, for a test that
    // changes files. The master itself is never written to.
    public string FreshCopy(string set)
    {
        if (Data is null)
        {
            Assert.Skip("Set MEDIAPROCESSING_TEST_DATA_ZIP and MEDIAPROCESSING_TEST_DATA to extract the test archive.");
            return string.Empty;
        }

        var run = Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_RUN");
        var problem = RunProblem(Data, set, run, Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA_ZIP"));
        if (problem is not null)
        {
            Assert.Skip(problem);
            return string.Empty;
        }

        return ResetCopy(Path.Combine(Data, set), Path.Combine(run!, set));
    }

    // Why `source` cannot be copied from `master` to `run`, or null when it can. The run folder is deleted
    // before each copy, so it must not overlap the master or hold the archive.
    public static string? RunProblem(string master, string? source, string? run, string? archive = null)
    {
        if (string.IsNullOrWhiteSpace(source))
        {
            return "Set MEDIAPROCESSING_TEST_SOURCE to the name of the folder in the test data to copy.";
        }

        if (string.IsNullOrWhiteSpace(run))
        {
            return "Set MEDIAPROCESSING_TEST_RUN to the folder the test run works in.";
        }

        var folder = Path.GetFullPath(Path.Combine(master, source));
        var parent = Path.GetDirectoryName(folder);
        if (parent is null || Path.GetRelativePath(master, parent) != "." || !Directory.Exists(folder))
        {
            return "MEDIAPROCESSING_TEST_SOURCE must name an existing folder directly inside the test data.";
        }

        if (IsWithin(run, master) || IsWithin(master, run) || (!string.IsNullOrWhiteSpace(archive) && IsWithin(archive, run)))
        {
            return "MEDIAPROCESSING_TEST_RUN is deleted on each run, so it must be separate from the test data and archive.";
        }

        return null;
    }

    private static bool IsWithin(string path, string folder)
    {
        var relative = Path.GetRelativePath(folder, path);
        return !Path.IsPathRooted(relative)
            && relative != ".."
            && !relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal);
    }

    // Deletes `work` and copies `master` into it, so the copy matches the master exactly.
    public static string ResetCopy(string master, string work)
    {
        if (Directory.Exists(work))
        {
            Directory.Delete(work, recursive: true);
        }

        Directory.CreateDirectory(work);
        foreach (var directory in Directory.EnumerateDirectories(master, "*", SearchOption.AllDirectories))
        {
            Directory.CreateDirectory(Path.Combine(work, Path.GetRelativePath(master, directory)));
        }

        foreach (var file in Directory.EnumerateFiles(master, "*", SearchOption.AllDirectories))
        {
            File.Copy(file, Path.Combine(work, Path.GetRelativePath(master, file)), overwrite: true);
        }

        return work;
    }

    // The names that are neither a file nor a folder under `folder`. Empty when everything is present.
    public static IReadOnlyList<string> MissingFiles(string folder, IEnumerable<string> names) =>
        names.Where(name => !File.Exists(Path.Combine(folder, name)) && !Directory.Exists(Path.Combine(folder, name))).ToList();
}
