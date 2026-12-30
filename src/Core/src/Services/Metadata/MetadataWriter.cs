using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Services.Metadata;

/// <summary>
/// Writes queued changes with exiftool. Call it on a staged copy only. exiftool replaces the file only when
/// the whole write succeeded, so a failure leaves it as it was.
/// </summary>
public sealed class MetadataWriter(ExifToolSession exiftool)
{
    public static IReadOnlyList<string> Arguments(PendingMetadata pending, bool isVideo)
    {
        ArgumentNullException.ThrowIfNull(pending);
        if (pending.Values.ContainsKey("IPTC:DateCreated") != pending.Values.ContainsKey("IPTC:TimeCreated"))
        {
            throw new InvalidOperationException("IPTC:DateCreated and IPTC:TimeCreated must be written together.");
        }

        var arguments = new List<string> { "-overwrite_original", "-IPTCDigest=new", "-charset", "iptc=utf8" };
        foreach (var (field, value) in pending.Values)
        {
            if (!(isVideo && field.Contains("OffsetTime", StringComparison.Ordinal)))
            {
                arguments.Add($"-{field}={value}");
            }
        }

        foreach (var keyword in pending.Keywords)
        {
            Append(arguments, "IPTC:Keywords", keyword);
            Append(arguments, "XMP-dc:Subject", keyword);
        }

        foreach (var person in pending.PeopleInImage)
        {
            Append(arguments, "XMP-iptcExt:PersonInImage", person);
        }

        foreach (var subject in pending.HierarchicalSubjects)
        {
            Append(arguments, "XMP-lr:HierarchicalSubject", subject);
        }

        if (arguments.Exists(a => a.StartsWith("-IPTC:", StringComparison.Ordinal)))
        {
            arguments.Add("-IPTC:CodedCharacterSet=UTF8");
        }

        return arguments;
    }

    public void Write(string path, PendingMetadata pending, bool isVideo)
    {
        var reply = exiftool.Execute([.. Arguments(pending, isVideo), path]);
        if (reply.Errors.Contains("Error", StringComparison.Ordinal)
            || !reply.Output.Contains("1 image files updated", StringComparison.Ordinal))
        {
            throw new ToolFailedException($"exiftool could not write '{path}': {reply.Errors} {reply.Output.Trim()}");
        }
    }

    // Removing before adding keeps a second run from repeating the entry.
    private static void Append(List<string> arguments, string tag, string value)
    {
        arguments.Add($"-{tag}-={value}");
        arguments.Add($"-{tag}+={value}");
    }
}
