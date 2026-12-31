namespace MediaProcessing.Core.Services.Metadata;

/// <summary>The tags of one file, keyed "Group:Name" as exiftool names them.</summary>
public sealed class MediaTags
{
    private readonly Dictionary<string, string> _byName = new(StringComparer.Ordinal);

    public MediaTags(IReadOnlyDictionary<string, string> tags)
    {
        ArgumentNullException.ThrowIfNull(tags);
        All = tags;
        foreach (var (key, value) in tags)
        {
            _byName.TryAdd(key[(key.LastIndexOf(':') + 1)..], value);
        }
    }

    public IReadOnlyDictionary<string, string> All { get; }

    /// <summary>The first tag with this name in any group, or null.</summary>
    public string? Find(string name) => _byName.GetValueOrDefault(name);
}
