namespace MediaProcessing.Core.Models;

public sealed record DuplicateMove(string From, string To, string DuplicateOf)
{
    /// <summary>"near-duplicate" for a look-alike that was moved; null for an exact copy.</summary>
    public string? Role { get; init; }
}
