using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Enrich;

/// <summary>
/// Queues the fields that can be derived without a model. Values the file already has are not queued again.
/// </summary>
public static partial class Enricher
{
    private const string SrgbProfile = "sRGB IEC61966-2.1";

    private static readonly HashSet<string> TaggedSources = new(StringComparer.Ordinal)
    {
        "Snapchat", "Instagram", "Ring", "CapCut", "TikTok", "Facebook", "iPhoto", "Picsart", "Lensa", "Google",
        "Picasa", "WindowsPhone", "Photoshop", "Nikon", "Konica", "Olympus", "Nokia", "Canon",
    };

    private static readonly Dictionary<string, string> Profiles = new(StringComparer.OrdinalIgnoreCase)
    {
        ["ca1a9582257f104d389913d5d1ea1582"] = "Display P3",
        ["00000000000000000000000000000000"] = SrgbProfile,
        ["f6d50084fa0fd8639a494bdf79889c7f"] = SrgbProfile,
        ["7fb8e89f646f7c1c68cca99bb01b4e2d"] = "Adobe RGB (1998)",
        ["e803c0baa6d44acb8e80e42ed67e6f04"] = "ProPhoto RGB",
    };

    // EXIF light source code, the words exiftool uses for it, the number written back and the XMP name.
    private static readonly (int[] Codes, string[] Words, int Write, string Name)[] Lights =
    [
        ([1, 9, 18, 19, 20, 21, 23], ["daylight", "fine weather", "standard light b", "standard light c"], 1, "Daylight"),
        ([10, 22], ["cloudy", "d75"], 10, "Cloudy"),
        ([11], ["shade"], 11, "Shade"),
        ([2, 12, 13, 14, 15], ["fluorescent"], 2, "Fluorescent"),
        ([3, 17, 24], ["tungsten", "incandescent", "standard light a", "iso studio"], 3, "Tungsten"),
        ([4], ["flash"], 4, "Flash"),
    ];

    [GeneratedRegex("^[0-9a-fA-F]{32}$")]
    private static partial Regex Hash();

    [GeneratedRegex(@"iPhone\s*(\d{1,2})\b", RegexOptions.IgnoreCase)]
    private static partial Regex Generation();

    public static void Apply(EnrichInput input, PendingMetadata pending)
    {
        ArgumentNullException.ThrowIfNull(input);
        ArgumentNullException.ThrowIfNull(pending);
        var tags = input.Tags;
        void Put(string field, string? value)
        {
            var name = field[(field.IndexOf(':') + 1)..].TrimEnd('#');
            if (!string.IsNullOrWhiteSpace(value) && tags.Find(name) != value)
            {
                pending.Set(field, value);
            }
        }

        void Keyword(string keyword)
        {
            var existing = (tags.Find("Keywords") ?? tags.Find("Subject") ?? "").Split("; ");
            if (!existing.Contains(keyword))
            {
                pending.AddKeyword(keyword);
            }
        }

        var source = MediaSource.Detect(tags, input.FileName);
        if (TaggedSources.Contains(source))
        {
            Put("XMP:Source", source);
            Put("IPTC:Source", source);
        }

        Identity(tags, source, Put, pending);
        Location(input.Place, Put);
        Dates(input, Put);
        CameraDetails(input, source, Put, Keyword);
        if (!input.IsVideo && tags.Find("GPSAltitudeRef") is null
            && double.TryParse(tags.Find("GPSAltitude"), CultureInfo.InvariantCulture, out var altitude))
        {
            pending.Set("EXIF:GPSAltitudeRef#", altitude >= 0 ? "0" : "1");
        }

        Rights(tags, pending);
    }

    /// <summary>Queues the rights fields every metadata write carries, where the file does not have them.</summary>
    public static void Rights(MediaTags tags, PendingMetadata pending)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(pending);
        foreach (var (field, value) in new[]
        {
            ("XMP-plus:DataMining#", "DMI-PROHIBITED-GENAIMLTRAINING"),
            ("XMP-xmpRights:Marked", "True"),
            ("XMP-plus:ImageFileConstraints#", "IF-MMD"),
            ("XMP-xmpRights:UsageTerms", "Private - All rights reserved"),
        })
        {
            if (tags.Find(field[(field.IndexOf(':') + 1)..].TrimEnd('#')) != value)
            {
                pending.Set(field, value);
            }
        }
    }

    private static void Identity(MediaTags tags, string source, Action<string, string?> put, PendingMetadata pending)
    {
        if (tags.Find("Copyright") is { Length: > 0 } copyright)
        {
            if (source is "CapCut" or "TikTok" && Hash().IsMatch(copyright))
            {
                put("XMP:ImageUniqueID", copyright);
            }

            put("XMP:Rights", copyright);
            put("IPTC:CopyrightNotice", copyright);
            // A lookup by name would find the value being copied, so the EXIF group is checked by itself.
            if (!tags.All.ContainsKey("IFD0:Copyright"))
            {
                pending.Set("EXIF:Copyright", copyright);
            }
        }

        put("XMP:Creator", tags.Find("Artist"));
        put("IPTC:By-line", tags.Find("Artist"));
        if (tags.Find("Artist") is { Length: > 0 } artist && !tags.All.ContainsKey("IFD0:Artist"))
        {
            pending.Set("EXIF:Artist", artist);
        }
        if (source == "Instagram")
        {
            InstagramComment(tags.Find("UserComment") ?? tags.Find("Description"), put, pending);
        }
    }

    private static void InstagramComment(string? comment, Action<string, string?> put, PendingMetadata pending)
    {
        if (comment is null)
        {
            return;
        }

        var decoded = new byte[comment.Length];
        if (Convert.TryFromBase64String(comment, decoded, out var count))
        {
            comment = Encoding.UTF8.GetString(decoded, 0, count);
        }

        if (!comment.Contains("\"eId\"", StringComparison.Ordinal))
        {
            return;
        }

        try
        {
            using var document = JsonDocument.Parse(comment);
            var root = document.RootElement;
            put("XMP:Description", First(root, "caption", "CaptionText", "comment", "text", "title"));
            var creator = First(root, "username", "acc", "account", "owner", "author");
            put("XMP:Creator", creator);
            put("IPTC:By-line", creator);
            foreach (var key in new[] { "tagged_users", "people", "mentions", "usertags" })
            {
                if (root.TryGetProperty(key, out var list) && list.ValueKind == JsonValueKind.Array)
                {
                    foreach (var item in list.EnumerateArray())
                    {
                        var person = item.ValueKind == JsonValueKind.String ? item.GetString()
                            : item.ValueKind == JsonValueKind.Object ? First(item, "username", "name", "user") : null;
                        pending.AddPerson(person ?? "");
                    }
                }
            }
        }
        catch (JsonException)
        {
            // A comment that only looks like Instagram's carries nothing to copy.
        }
    }

    private static string? First(JsonElement element, params string[] names)
    {
        foreach (var name in names)
        {
            if (element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
                && !string.IsNullOrWhiteSpace(value.GetString()))
            {
                return value.GetString();
            }
        }

        return null;
    }

    private static void Location(Place? place, Action<string, string?> put)
    {
        if (place is null)
        {
            return;
        }

        put("XMP-photoshop:City", place.City);
        put("XMP-iptcCore:City", place.City);
        put("IPTC:City", place.City);
        put("XMP-photoshop:State", place.State);
        put("XMP-iptcCore:ProvinceState", place.State);
        put("IPTC:Province-State", place.State);
        put("XMP-photoshop:Country", place.Country);
        put("XMP-iptcCore:CountryName", place.Country);
        put("IPTC:Country-PrimaryLocationName", place.Country);
        put("XMP-iptcCore:CountryCode", place.CountryCode);
        put("IPTC:Country-PrimaryLocationCode", place.CountryCode);
        put("XMP-iptcCore:Location", place.Venue);
        // IPTC holds 32 characters here.
        put("IPTC:Sub-location", place.Venue is { Length: > 32 } venue ? venue[..32] : place.Venue);
    }

    private static void Dates(EnrichInput input, Action<string, string?> put)
    {
        if (input.Date is not { } date || input.Tags.Find("DateCreated") is not null)
        {
            return;
        }

        var offset = date.Offset is { } o
            ? (o < TimeSpan.Zero ? "-" : "+") + o.ToString(@"hh\:mm", CultureInfo.InvariantCulture)
            : "";
        var iso = date.Local.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture) + offset;
        if (input.IsVideo)
        {
            put("XMP:DateCreated", iso);
            return;
        }

        put("IPTC:DateCreated", date.Local.ToString("yyyyMMdd", CultureInfo.InvariantCulture));
        put("IPTC:TimeCreated", date.Local.ToString("HHmmss", CultureInfo.InvariantCulture)
            + offset.Replace(":", "", StringComparison.Ordinal));
        put("XMP-photoshop:DateCreated", iso);
    }

    private static void CameraDetails(
        EnrichInput input, string source, Action<string, string?> put, Action<string> keyword)
    {
        var tags = input.Tags;
        var make = tags.Find("Make");
        var model = tags.Find("Model");
        put("EXIF:Make", Camera.NormalizedMake(make));
        put("EXIF:Model", Camera.NormalizedModel(model, make));

        if (!input.IsVideo && make == "Apple" && tags.Find("CameraType") is "1" or "2") { keyword("Selfie"); }
        if (tags.Find("HDRHeadroom") is not null) { keyword("HDR"); }
        if (tags.Find("PortraitEffectsMatte") is not null) { keyword("PortraitMatte"); }
        var mode = Camera.Mode(tags, input.IsVideo, Path.GetExtension(input.FileName));
        if (mode != "standard") { keyword(ModeKeyword(mode)); }

        put("XMP-crs:Temperature", tags.Find("ColorTemperature"));
        Light(tags.Find("LightSource"), put);
        put("XMP-photoshop:ICCProfile", Profile(input, source));

        if (string.IsNullOrWhiteSpace(tags.Find("LensModel")))
        {
            double? focal = double.TryParse(tags.Find("FocalLength")?.Split(' ')[0], CultureInfo.InvariantCulture, out var f)
                ? f : null;
            long? pixels = long.TryParse(tags.Find("ImageWidth"), out var w) && long.TryParse(tags.Find("ImageHeight"), out var h)
                ? w * h : null;
            if (LensTable.Find(make, model, focal, pixels) is { } lens)
            {
                put("EXIF:LensModel", lens.Name);
                put("EXIF:LensInfo", lens.Info);
                keyword("pipeline:camera:" + lens.Camera);
            }
        }
    }

    private static string ModeKeyword(string mode) => mode switch
    {
        "proraw" => "ProRAW",
        "slowmo" => "Slow Motion",
        "timelapse" => "Time-Lapse",
        "longexposure" => "Long Exposure",
        "hdr" => "HDR",
        _ => CultureInfo.InvariantCulture.TextInfo.ToTitleCase(mode),
    };

    private static void Light(string? value, Action<string, string?> put)
    {
        if (string.IsNullOrWhiteSpace(value) || value is "0" or "255" or "Unknown" or "Other")
        {
            return;
        }

        var number = int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out var code);
        foreach (var light in Lights)
        {
            if (number ? light.Codes.Contains(code)
                : light.Words.Any(w => value.Contains(w, StringComparison.OrdinalIgnoreCase)))
            {
                put("EXIF:LightSource", light.Write.ToString(CultureInfo.InvariantCulture));
                put("XMP-crs:WhiteBalance", light.Name);
                return;
            }
        }
    }

    // The recorded profile wins. An iPhone still without one is P3 from the iPhone 7 on.
    private static string? Profile(EnrichInput input, string source)
    {
        var tags = input.Tags;
        if (tags.Find("ProfileID") is { } id && Profiles.TryGetValue(id.Replace(" ", "", StringComparison.Ordinal), out var known)
            && known.Length > 0 && id.Any(c => c is not ('0' or ' ')))
        {
            return known;
        }

        if (tags.Find("ProfileDescription") is { Length: > 0 } description)
        {
            return description;
        }

        if (input.IsVideo || tags.Find("ICCProfile") is not null || source is not ("Apple" or "unknown")
            || tags.Find("Make") != "Apple")
        {
            return null;
        }

        var match = Generation().Match(tags.Find("Model") ?? "");
        var generation = match.Success ? int.Parse(match.Groups[1].Value, CultureInfo.InvariantCulture)
            : input.Date?.Local > new DateTime(2018, 9, 12) ? 8 : (int?)null;
        return generation is null ? null : generation >= 7 ? "Display P3" : SrgbProfile;
    }
}
