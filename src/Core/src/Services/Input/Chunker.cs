using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Input;

public static class Chunker
{
    /// <summary>Splits work into chunks of at most <paramref name="maxBytes"/>. A larger group gets its own chunk.</summary>
    public static IReadOnlyList<IReadOnlyList<MediaGroup>> Split(IEnumerable<MediaGroup> groups, long maxBytes)
    {
        ArgumentNullException.ThrowIfNull(groups);
        ArgumentOutOfRangeException.ThrowIfNegativeOrZero(maxBytes);
        var chunks = new List<IReadOnlyList<MediaGroup>>();
        var current = new List<MediaGroup>();
        long size = 0;
        foreach (var group in groups)
        {
            if (current.Count > 0 && size + group.Size > maxBytes)
            {
                chunks.Add(current);
                current = [];
                size = 0;
            }

            current.Add(group);
            size += group.Size;
        }

        if (current.Count > 0)
        {
            chunks.Add(current);
        }

        return chunks;
    }
}
