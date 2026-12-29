using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Models;

/// <summary>One file, or a Live Photo's still and video, which are always processed together.</summary>
public sealed record MediaGroup(MediaItem Primary, MediaItem? Video = null, string MatchedBy = "")
{
    public long Size => Primary.Size + (Video?.Size ?? 0);
}
