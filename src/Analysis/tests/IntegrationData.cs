using System.IO.Compression;

namespace MediaProcessing.Core.Tests;

// Extracts the personal integration-test archive once. Both paths come from the environment and are never committed.
internal static class IntegrationData
{
    public static string? Ensure() => Ensure(
        Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA_ZIP"),
        Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA"));

    public static string? Ensure(string? archive, string? folder)
    {
        if (folder is null)
        {
            return null;
        }

        if (Directory.Exists(folder) && Directory.EnumerateFileSystemEntries(folder).Any())
        {
            return folder;
        }

        if (archive is null || !File.Exists(archive))
        {
            return null;
        }

        // Extract beside the target, then move it into place, so an interrupted run never looks finished.
        var partial = folder + ".extracting";
        if (Directory.Exists(partial))
        {
            Directory.Delete(partial, recursive: true);
        }

        ZipFile.ExtractToDirectory(archive, partial);
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder);
        }

        Directory.Move(partial, folder);
        return folder;
    }
}
