using System.Security.Cryptography;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Storage;

/// <summary>Hashes the whole file. The duplicate unit replaces this with a hash that ignores metadata.</summary>
public sealed class FileHashFingerprinter : IFileFingerprinter
{
    public Fingerprint Fingerprint(string path) =>
        Fingerprint(path, CancellationToken.None);

    /// <summary>Synchronous: the safety checks read whole files and do not cancel. The token is checked before the read.</summary>
    public Fingerprint Fingerprint(string path, CancellationToken cancellation)
    {
        cancellation.ThrowIfCancellationRequested();
        using var stream = File.OpenRead(path);
        return new Fingerprint(Convert.ToHexString(SHA256.HashData(stream)));
    }
}
