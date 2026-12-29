using System.Text;
using System.Text.RegularExpressions;

namespace MediaProcessing.Core.Services.Metadata;

/// <summary>Which app or device a file came from. New sources are added here and nowhere else.</summary>
public static partial class MediaSource
{
    public const string Unknown = "unknown";

    [GeneratedRegex("\"eId\"\\s*:")]
    private static partial Regex InstagramComment();

    [GeneratedRegex("\"source\"\\s*:\\s*\"?([^\",}]*)\"?")]
    private static partial Regex EditorSource();

    public static string Detect(MediaTags tags, string fileName)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(fileName);
        return FromNameAndCapture(tags, fileName) ?? FromSoftware(tags) ?? FromDescription(tags)
            ?? FromEditorExport(tags) ?? FromMake(tags) ?? Unknown;
    }

    /// <summary>True for video exports of the CapCut editor, which TikTok uses too.</summary>
    public static bool IsEditorExport(string? software) =>
        software is not null && (software.Contains("TEEditor", StringComparison.OrdinalIgnoreCase)
            || software.Contains("publicMode", StringComparison.OrdinalIgnoreCase)
            || software.Contains("transType", StringComparison.OrdinalIgnoreCase));

    private static string? FromNameAndCapture(MediaTags tags, string name)
    {
        if (Starts(name, "RingVideo") || tags.Find("Comment") == "-AMZN") { return "Ring"; }
        if (Starts(name, "cm-chat-media-")) { return "Chime"; }
        if (Starts(name, "ScreenRecording_") || tags.Find("Author") == "ReplayKitRecording") { return "ScreenRecording"; }
        if (tags.Find("UserComment") == "Screenshot" || tags.Find("ImageDescription") == "Screenshot") { return "Screenshot"; }
        if (Starts(name, "SNAP_") || tags.Find("Software") == "Snapchat"
            || HasSnapchatPayload(tags.Find("UserComment")) || HasSnapchatPayload(tags.Find("Description")))
        {
            return "Snapchat";
        }

        return null;
    }

    private static string? FromSoftware(MediaTags tags)
    {
        var software = tags.Find("Software");
        if (software == "Instagram" || InstagramComment().IsMatch(tags.Find("UserComment") ?? "")
            || tags.Find("VendorID") == "FFmpeg")
        {
            return "Instagram";
        }

        if (software is null) { return null; }
        if (software == "Facebook") { return "Facebook"; }
        if (Has(software, "iPhoto")) { return "iPhoto"; }
        if (Has(software, "Picsart")) { return "Picsart"; }
        if (Has(software, "Lensa")) { return "Lensa"; }
        if (software == "Google") { return "Google"; }
        if (Has(software, "Picasa")) { return "Picasa"; }
        if (software == "Windows Phone") { return "WindowsPhone"; }
        if (Has(software, "Photoshop")) { return "Photoshop"; }
        return Starts(software, "Capture NX") || Starts(software, "NIKON") ? "Nikon" : null;
    }

    private static string? FromDescription(MediaTags tags) => tags.Find("ImageDescription") switch
    {
        "KONICA MINOLTA DIGITAL CAMERA" => "Konica",
        "OLYMPUS DIGITAL CAMERA" => "Olympus",
        _ => null,
    };

    private static string? FromEditorExport(MediaTags tags)
    {
        var software = tags.Find("Software");
        if (!IsEditorExport(software)) { return null; }
        var source = EditorSource().Match(software!).Groups[1].Value;
        return source is "" or "0" ? "CapCut" : "TikTok";
    }

    private static string? FromMake(MediaTags tags)
    {
        var make = tags.Find("Make") ?? "";
        if (make == "Apple") { return "Apple"; }
        if (Starts(make, "NIKON")) { return "Nikon"; }
        if (Starts(make, "Nokia")) { return "Nokia"; }
        return Starts(make, "Canon") ? "Canon" : null;
    }

    private static bool HasSnapchatPayload(string? value)
    {
        if (string.IsNullOrEmpty(value)) { return false; }
        var bytes = new byte[value.Length];
        return Convert.TryFromBase64String(value, bytes, out var count)
            && Encoding.UTF8.GetString(bytes, 0, count).Contains("Snapchat/", StringComparison.OrdinalIgnoreCase);
    }

    private static bool Starts(string text, string prefix) => text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase);
    private static bool Has(string text, string part) => text.Contains(part, StringComparison.OrdinalIgnoreCase);
}
