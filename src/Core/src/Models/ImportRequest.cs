namespace MediaProcessing.Core.Models;

/// <summary>What an importer may need. <see cref="Known"/> holds what an earlier run already delivered.</summary>
public sealed record ImportRequest(
    string Source, string? GalleryPath, string Temp, string Cache, IReadOnlySet<string> Known,
    HttpMessageHandler? Downloads, Func<TimeSpan, CancellationToken, Task> Wait);
