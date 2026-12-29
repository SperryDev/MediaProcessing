using System.Security.Cryptography;

namespace MediaProcessing.Core.Models;

/// <summary>What duplicate detection remembers about a file. Perceptual data is null when not computed.</summary>
public sealed record Fingerprint(string ContentHash, ulong? PerceptualHash = null, float[]? Histogram = null)
{
    /// <summary>The perceptual hash of the picture turned by 90, 180 and 270 degrees. Not stored.</summary>
    public IReadOnlyList<ulong> Turned { get; init; } = [];
}
