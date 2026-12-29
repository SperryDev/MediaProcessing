using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Services.Input;

/// <summary>Moves that never overwrite and never leave a half written file under the final name.</summary>
public static class SafeFile
{
    public static void Move(string source, string destination)
    {
        if (File.Exists(destination))
        {
            throw new IOException($"'{destination}' already exists.");
        }

        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(destination))!);
        if (string.Equals(Path.GetPathRoot(Path.GetFullPath(source)), Path.GetPathRoot(Path.GetFullPath(destination)),
            StringComparison.OrdinalIgnoreCase))
        {
            File.Move(source, destination);
        }
        else
        {
            CopyThenDelete(source, destination, File.Copy);
        }
    }

    public static void CopyThenDelete(string source, string destination, Action<string, string> copy)
    {
        ArgumentNullException.ThrowIfNull(copy);
        var partial = $"{destination}.{Guid.NewGuid():N}.partial";
        try
        {
            copy(source, partial);
            var fingerprinter = new FileHashFingerprinter();
            if (fingerprinter.Fingerprint(source).ContentHash != fingerprinter.Fingerprint(partial).ContentHash)
            {
                throw new IOException($"The copy of '{source}' does not match it.");
            }

            File.Move(partial, destination);
        }
        finally
        {
            File.Delete(partial);
        }

        File.Delete(source);
    }
}
