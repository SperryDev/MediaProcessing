using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Pipeline;

/// <summary>One media file in a chunk: the staged copy, what it is, and what is pending for it.</summary>
internal sealed class Staged(string source, string path)
{
    private static readonly string[] Videos = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv"];

    public string Source { get; } = source;
    public string Path { get; set; } = path;
    public MediaTags Tags { get; set; } = new(new Dictionary<string, string>());
    public PendingMetadata Pending { get; } = new();
    public CaptureDate? Date { get; set; }
    public Staged? Video { get; set; }
    public bool IsPairedVideo { get; set; }
    public string? NewName { get; set; }
    public string Folder { get; init; } = "";
    public List<string> Companions { get; } = [];
    public bool Failed { get; set; }
    /// <summary>"-original" or "-edit" for a picture kept beside an edit of it.</summary>
    public string RoleSuffix { get; set; } = "";
    /// <summary>Hopelessly blurred, so it is delivered to the Rejects folder.</summary>
    public bool Rejected => Pending.Keywords.Contains("pipeline:quality:unrecoverable-blur");
    public bool IsVideo => Videos.Contains(System.IO.Path.GetExtension(Path), StringComparer.OrdinalIgnoreCase);
}
