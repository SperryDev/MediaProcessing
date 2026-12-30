using System.Globalization;

namespace MediaProcessing.Core.Services.Metadata;

/// <summary>Tidies camera names and reads the capture mode from the tags.</summary>
public static class Camera
{
    private static readonly Dictionary<string, string> Brands = new(StringComparer.OrdinalIgnoreCase)
    {
        ["apple"] = "Apple",
        ["nikon"] = "Nikon",
        ["nikon corporation"] = "Nikon",
        ["canon"] = "Canon",
        ["canon inc."] = "Canon",
        ["sony"] = "Sony",
        ["samsung"] = "Samsung",
        ["samsung electronics co., ltd."] = "Samsung",
        ["olympus imaging corp."] = "Olympus",
        ["olympus corporation"] = "Olympus",
        ["om digital solutions corporation"] = "OM System",
        ["fujifilm"] = "Fujifilm",
        ["fuji photo film co., ltd."] = "Fujifilm",
        ["leica camera ag"] = "Leica",
        ["ricoh imaging company, ltd."] = "Ricoh",
        ["ricoh"] = "Ricoh",
        ["panasonic"] = "Panasonic",
        ["matsushita electric ind.co.,ltd"] = "Panasonic",
        ["dji"] = "DJI",
        ["gopro"] = "GoPro",
        ["google"] = "Google",
        ["huawei"] = "Huawei",
        ["huawei technologies co., ltd."] = "Huawei",
        ["motorola"] = "Motorola",
        ["motorola mobility llc"] = "Motorola",
        ["lg electronics"] = "LG",
        ["htc"] = "HTC",
        ["htc corporation"] = "HTC",
        ["oneplus"] = "OnePlus",
        ["xiaomi"] = "Xiaomi",
    };

    /// <summary>The preferred spelling of a make, or null when nothing should change.</summary>
    public static string? NormalizedMake(string? make)
    {
        var trimmed = make?.Trim() ?? "";
        return Brands.TryGetValue(trimmed, out var brand) && brand != trimmed ? brand : null;
    }

    /// <summary>The model without a leading copy of the make, or null when nothing should change.</summary>
    public static string? NormalizedModel(string? model, string? make)
    {
        if (string.IsNullOrWhiteSpace(model) || string.IsNullOrWhiteSpace(make)
            || !model.StartsWith(make, StringComparison.OrdinalIgnoreCase))
        {
            return null;
        }

        var stripped = model[make.Length..].TrimStart(' ', '-', '_', ':');
        return string.IsNullOrWhiteSpace(stripped) ? null : stripped;
    }

    public static string Mode(MediaTags tags, bool isVideo, string extension)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(extension);
        bool Set(string name) => !string.IsNullOrWhiteSpace(tags.Find(name));
        bool NotZero(string name) => Set(name) && tags.Find(name) != "0";

        if (Set("BurstUUID")) { return "burst"; }
        if (NotZero("NightModeAutoExposure") || NotZero("NightModeActiveTime") || NotZero("NightMode")) { return "night"; }
        if (Set("PortraitVersion")) { return "portrait"; }
        if (tags.Find("FocusMode")?.Contains("macro", StringComparison.OrdinalIgnoreCase) == true
            || tags.Find("SubjectDistanceRange") is "1" or "Macro")
        {
            return "macro";
        }

        if (Set("ProjectionType") || Set("FullPanoWidthPixels")) { return "panorama"; }
        if (Set("HDRHeadroom") || tags.Find("CustomRendered")?.StartsWith("HDR", StringComparison.OrdinalIgnoreCase) == true)
        {
            return "hdr";
        }

        return isVideo ? VideoMode(tags) : StillMode(tags, extension);
    }

    private static string VideoMode(MediaTags tags)
    {
        if (!string.IsNullOrWhiteSpace(tags.Find("CinematicVideoStyle"))
            || !string.IsNullOrWhiteSpace(tags.Find("SpatialOverCaptureGroupID")))
        {
            return "cinematic";
        }

        if (double.TryParse(tags.Find("VideoFrameRate"), CultureInfo.InvariantCulture, out var rate) && rate >= 120)
        {
            return "slowmo";
        }

        return tags.Find("CaptureMode") == "Time-lapse" ? "timelapse" : "standard";
    }

    private static string StillMode(MediaTags tags, string extension)
    {
        if (extension.Equals(".heic", StringComparison.OrdinalIgnoreCase)
            && (tags.Find("BitsPerSample") == "32" || tags.Find("CFAPattern") is not null
                || tags.Find("LinearizationTable") is not null))
        {
            return "proraw";
        }

        return tags.Find("LivePhotoAuto") == "1" ? "longexposure" : "standard";
    }
}
