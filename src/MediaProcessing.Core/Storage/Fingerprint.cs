using System.Security.Cryptography;

namespace MediaProcessing.Core.Storage;

/// <summary>What duplicate detection remembers about a file. Perceptual data is null when not computed.</summary>
public sealed record Fingerprint(string ContentHash, ulong? PerceptualHash = null, float[]? Histogram = null);

public interface IFileFingerprinter
{
    Fingerprint Fingerprint(string path);
}

/// <summary>Hashes the whole file. The duplicate unit replaces this with a hash that ignores metadata.</summary>
public sealed class FileHashFingerprinter : IFileFingerprinter
{
    public Fingerprint Fingerprint(string path)
    {
        using var stream = File.OpenRead(path);
        return new Fingerprint(Convert.ToHexString(SHA256.HashData(stream)));
    }
}
