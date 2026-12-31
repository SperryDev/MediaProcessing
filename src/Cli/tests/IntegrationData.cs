using System.IO.Compression;

namespace MediaProcessing.Core.Tests;

// Extracts the personal integration-test archive once. Both paths come from the environment and are never committed.
internal static class IntegrationData
{
    private const string Marker = ".complete";

    public static string? Ensure() => Ensure(
        Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA_ZIP"),
        Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_DATA"));

    public static string? Ensure(string? archive, string? folder)
    {
        if (folder is null)
        {
            return null;
        }

        // A folder counts as extracted only when its marker exists; anything else is an interrupted run.
        if (File.Exists(Path.Combine(folder, Marker)))
        {
            return folder;
        }

        if (archive is null || !File.Exists(archive))
        {
            return null;
        }

        // Extract beside the target, mark it complete, then move it into place.
        var partial = folder + ".extracting";
        if (Directory.Exists(partial))
        {
            Directory.Delete(partial, recursive: true);
        }

        ZipFile.ExtractToDirectory(archive, partial);
        File.WriteAllText(Path.Combine(partial, Marker), archive);
        if (Directory.Exists(folder))
        {
            Directory.Delete(folder, recursive: true);
        }

        Directory.Move(partial, folder);
        return folder;
    }
}
