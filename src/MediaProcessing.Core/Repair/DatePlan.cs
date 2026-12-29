using System.Text.RegularExpressions;
using MediaProcessing.Core.Metadata;

namespace MediaProcessing.Core.Repair;

public enum DateOrigin { Tags, FileName, Unknown }

/// <summary>The capture date a file is given, and where it came from.</summary>
public sealed partial record DatePlan(CaptureDate Date, DateOrigin Origin)
{
    /// <summary>Stamped on files with no date at all, so they sort together and can be found.</summary>
    public static readonly DateTime Sentinel = new(2003, 7, 4, 12, 0, 0);

    [GeneratedRegex(@"(?<!\d)((?:19|20)\d{2})[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?:[-_ T.]?([01]\d|2[0-3])[-_.]?([0-5]\d)[-_.]?([0-5]\d))?(?!\d)")]
    private static partial Regex NameDate();

    public static DateTime? FromName(string fileName)
    {
        var match = NameDate().Match(Path.GetFileNameWithoutExtension(fileName));
        if (!match.Success)
        {
            return null;
        }

        string Part(int group, string fallback) => match.Groups[group].Success ? match.Groups[group].Value : fallback;
        var text = $"{Part(1, "")}:{Part(2, "")}:{Part(3, "")} {Part(4, "12")}:{Part(5, "00")}:{Part(6, "00")}";
        return CaptureDate.Parse(text)?.Local;
    }

    public static DatePlan For(MediaTags tags, string fileName)
    {
        if (CaptureDate.Best(tags, Path.GetExtension(fileName)) is { } tagged)
        {
            return new DatePlan(tagged, DateOrigin.Tags);
        }

        return FromName(fileName) is { } named
            ? new DatePlan(new CaptureDate(named, null), DateOrigin.FileName)
            : new DatePlan(new CaptureDate(Sentinel, null), DateOrigin.Unknown);
    }
}
