namespace MediaProcessing.Core.Services.Metadata;

/// <summary>The start of a renamed file. New prefixes are added here and nowhere else.</summary>
public static class FilePrefix
{
    // Source, then the still and video prefixes.
    private static readonly Dictionary<string, (string Image, string Video)> BySource = new(StringComparer.Ordinal)
    {
        ["Snapchat"] = ("SNAP_IMG", "SNAP_VID"),
        ["SnapchatChat"] = ("SNAP_CHAT_IMG", "SNAP_CHAT_VID"),
        ["SnapchatChatUnknown"] = ("SNAP_CHAT_IMG_UNK", "SNAP_CHAT_VID_UNK"),
        ["Instagram"] = ("INSTA_IMG", "INSTA_VID"),
        ["Ring"] = ("RING", "RING"),
        ["ScreenRecording"] = ("SCREENRECORDING", "SCREEN_REC"),
        ["TikTok"] = ("TIKTOK", "TIKTOK"),
        ["CapCut"] = ("TIKTOK", "TIKTOK"),
        ["Apple"] = ("CAM_IMG", "CAM_VID"),
        ["Photoshop"] = ("PS_IMG", "PS_VID"),
        ["Picsart"] = ("PICSART_IMG", "PICSART_VID"),
        ["Nikon"] = ("NIK_IMG", "NIK_VID"),
        ["Lensa"] = ("LENSA_IMG", "LENSA_VID"),
        ["iPhoto"] = ("APPLE_IMG", "APPLE_VID"),
        ["Google"] = ("GOOG_IMG", "GOOG_VID"),
        ["Picasa"] = ("PICASA_IMG", "PICASA_VID"),
        ["WindowsPhone"] = ("WIN_PH_IMG", "WIN_PH_VID"),
        ["Konica"] = ("KONICA_IMG", "KONICA_VID"),
        ["Olympus"] = ("OLYMPUS_IMG", "OLYMPUS_VID"),
        ["Nokia"] = ("NOKIA_IMG", "NOKIA_VID"),
        ["Canon"] = ("CANON_IMG", "CANON_VID"),
    };

    public static string For(
        bool isVideo, string extension, string source, string make = "", string? software = null,
        string? captureMode = null, bool isArt = false, string? pipeline = null)
    {
        ArgumentNullException.ThrowIfNull(extension);
        ArgumentNullException.ThrowIfNull(source);
        if (isArt)
        {
            return string.IsNullOrWhiteSpace(pipeline) || pipeline.Equals("gallery", StringComparison.OrdinalIgnoreCase)
                ? "ART_"
                : $"{pipeline.Trim().ToUpperInvariant()}-Art_";
        }

        switch (captureMode)
        {
            case "cinematic": return "CINE_VID";
            case "slowmo": return "SLOMO_VID";
            case "timelapse": return "TLAPSE_VID";
            case "longexposure": return "LONGEXP_IMG";
        }

        if (!isVideo && extension.Equals(".dng", StringComparison.OrdinalIgnoreCase))
        {
            return "RAW";
        }

        if (!isVideo && extension.Equals(".webp", StringComparison.OrdinalIgnoreCase))
        {
            return source switch
            {
                "Snapchat" => "SNAP_WEBP",
                "SnapchatChat" => "SNAP_CHAT_WEBP",
                "SnapchatChatUnknown" => "SNAP_CHAT_WEBP_UNK",
                _ => "WEBP",
            };
        }

        if (BySource.TryGetValue(source, out var prefixes))
        {
            return isVideo ? prefixes.Video : prefixes.Image;
        }

        if (isVideo)
        {
            return MediaSource.IsEditorExport(software) ? "TIKTOK" : "VID";
        }

        return string.IsNullOrWhiteSpace(make) ? "IMG" : "CAM_IMG";
    }
}
