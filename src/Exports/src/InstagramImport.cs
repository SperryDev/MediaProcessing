using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;

namespace MediaProcessing.Exports;

/// <summary>Instagram data exports. Several zips of one user are one export; each user is kept apart.</summary>
public static partial class InstagramImport
{
    private static readonly UTF8Encoding Strict = new(false, throwOnInvalidBytes: true);
    private static readonly (string Pattern, string Key)[] Sections =
    [
        ("posts_", "ig_posts"), ("stories", "ig_stories"), ("reels", "ig_reels_media"),
        ("archived_posts", "ig_archived_post_media"), ("profile_photos", "ig_profile_picture"), ("other", "ig_other"),
    ];

    private static readonly string[] DateNames = ["date_time_original", "date_time_digitized"];

    private static readonly (string Name, string Field)[] ExifFields =
    [
        ("lens_model", "XMP-exifEX:LensModel"), ("lens_make", "XMP-exifEX:LensMake"),
        ("device_id", "XMP:ImageUniqueID"), ("camera_position", "XMP-exifEX:CameraPosition"),
    ];

    [GeneratedRegex(@"^instagram-(.+?)-\d{4}-\d{2}-\d{2}", RegexOptions.IgnoreCase)]
    private static partial Regex ZipName();

    [GeneratedRegex(@"(?<!\w)#(\w+)")]
    private static partial Regex Hashtag();

    public static IReadOnlyList<ImportPlan> Prepare(string source, string temp)
    {
        var scan = InputScan.Scan(source);
        if (scan.Archives.Count == 0)
        {
            // Either one export, or a folder of them.
            var roots = Directory.EnumerateDirectories(source)
                .Where(d => Directory.EnumerateFiles(d, "personal_information.json", SearchOption.AllDirectories).Any())
                .ToList();
            var whole = roots.Count < 2 || Directory.EnumerateFiles(source, "personal_information.json").Any();
            return [.. (whole ? [Path.GetFullPath(source)] : roots).Select(root => Read(root, null))];
        }

        var plans = new List<ImportPlan>();
        var groups = scan.Archives.GroupBy(
            a => ZipName().Match(Path.GetFileName(a)) is { Success: true } m ? m.Groups[1].Value : Path.GetFileNameWithoutExtension(a),
            StringComparer.OrdinalIgnoreCase);
        var number = 0;
        foreach (var group in groups)
        {
            var folder = Path.Combine(temp, "instagram" + number++.ToString(CultureInfo.InvariantCulture));
            var results = group.Select(z => (Zip: z, Result: ZipExtractor.Extract(z, folder, long.MaxValue, keepFolders: true))).ToList();
            var plan = Read(folder, group.Key);
            plans.Add(plan with
            {
                Archives = results,
                Problems = [.. plan.Problems, .. results.SelectMany(r => r.Result.Problems.Select(p => (r.Zip, p)))],
            });
        }

        return plans;
    }

    private static ImportPlan Read(string root, string? zipUser)
    {
        var scan = InputScan.Scan(root);
        var json = scan.Others.Where(f => Path.GetExtension(f).Equals(".json", StringComparison.OrdinalIgnoreCase)).ToList();
        var user = json.Where(f => Path.GetFileName(f).StartsWith("personal_information", StringComparison.OrdinalIgnoreCase))
            .Select(f => Username(Json.Load(f))).FirstOrDefault(u => u is not null)
            ?? zipUser ?? Path.GetFileName(Path.TrimEndingDirectorySeparator(root));
        user = string.Concat(user.Split(Path.GetInvalidFileNameChars())).Trim('.', ' ');

        var entries = new Dictionary<string, ImportInfo>(StringComparer.OrdinalIgnoreCase);
        foreach (var file in json)
        {
            var name = Path.GetFileNameWithoutExtension(file);
            var section = Sections.FirstOrDefault(s => name.StartsWith(s.Pattern, StringComparison.OrdinalIgnoreCase));
            if (section.Key is null)
            {
                continue;
            }

            var document = Json.Load(file);
            var records = document.ValueKind == JsonValueKind.Array
                ? Json.Items(document)
                : Json.Items(Json.Get(document, section.Key) ?? document);
            foreach (var record in records)
            {
                var media = Json.Get(record, "media") is { } list ? Json.Items(list) : [record];
                foreach (var entry in media)
                {
                    if (Json.Text(entry, "uri") is { } uri)
                    {
                        entries.TryAdd(
                            Uri.UnescapeDataString(uri).Replace('\\', '/').TrimStart('/'), Describe(entry, record, user));
                    }
                }
            }
        }

        var files = scan.Media.ToDictionary(
            f => Path.GetRelativePath(root, f).Replace('\\', '/'), f => f, StringComparer.OrdinalIgnoreCase);
        var items = new List<ImportItem>();
        foreach (var (relative, file) in files)
        {
            var info = entries.GetValueOrDefault(relative) ?? new ImportInfo { Batch = user };
            info.Fields["XMP:Source"] = "Instagram";
            info.Fields["IPTC:Source"] = "Instagram";
            items.Add(new ImportItem(file, info));
        }

        return new ImportPlan(root, items)
        {
            Problems = [.. entries.Keys.Where(k => !files.ContainsKey(k) && !k.Contains("://", StringComparison.Ordinal))
                .Select(k => (k, "The export lists this file, but it is missing."))],
        };
    }

    // The name sits under a "Username" key at a depth that has changed between export versions.
    private static string? Username(JsonElement element)
    {
        if (element.ValueKind == JsonValueKind.Object)
        {
            if (Json.Get(element, "Username", "value") is { ValueKind: JsonValueKind.String } value)
            {
                return value.GetString();
            }

            return element.EnumerateObject().Select(p => Username(p.Value)).FirstOrDefault(u => u is not null);
        }

        return element.ValueKind == JsonValueKind.Array
            ? element.EnumerateArray().Select(Username).FirstOrDefault(u => u is not null)
            : null;
    }

    private static ImportInfo Describe(JsonElement entry, JsonElement record, string user)
    {
        var exif = Json.Items(Json.Get(entry, "media_metadata", "photo_exif_data")
            ?? Json.Get(entry, "media_metadata", "video_metadata", "exif_data")).FirstOrDefault();
        var seconds = Seconds(Json.Get(entry, "creation_timestamp") ?? Json.Get(record, "creation_timestamp"));
        double? Number(string name) =>
            Json.Get(exif, name) is { ValueKind: JsonValueKind.Number } n ? n.GetDouble() : null;
        var (latitude, longitude) = (Number("latitude"), Number("longitude"));
        var nowhere = Math.Abs(latitude ?? 0) < 0.0001 && Math.Abs(longitude ?? 0) < 0.0001;
        var info = new ImportInfo
        {
            Batch = user,
            Utc = seconds is { } s ? DateTimeOffset.FromUnixTimeSeconds(s) : null,
            LocalStamp = DateNames
                .Select(n => Json.Text(exif, n))
                .FirstOrDefault(v => CaptureDate.Parse(v) is not null),
            Latitude = nowhere ? null : latitude,
            Longitude = nowhere ? null : longitude,
        };

        var title = Json.Text(entry, "title") ?? Json.Text(record, "title");
        if (title is not null)
        {
            var caption = Repair(title);
            info.Describe(caption);
            info.Keywords.AddRange(Hashtag().Matches(caption).Select(m => m.Groups[1].Value)
                .Distinct(StringComparer.OrdinalIgnoreCase));
        }

        foreach (var (name, field) in ExifFields)
        {
            if (Json.Text(exif, name) is { } value)
            {
                info.Fields[field] = value;
            }
        }

        return info;
    }

    private static long? Seconds(JsonElement? element)
    {
        long value = 0;
        var ok = element switch
        {
            { ValueKind: JsonValueKind.Number } n => n.TryGetInt64(out value),
            { ValueKind: JsonValueKind.String } t => long.TryParse(t.GetString(), CultureInfo.InvariantCulture, out value),
            _ => false,
        };
        // Some files count in milliseconds.
        value = value > 100_000_000_000 ? value / 1000 : value;
        return ok && value is > 0 and < 253_402_300_799 ? value : null;
    }

    /// <summary>
    /// Instagram writes UTF-8 bytes as separate characters. Text that does not read back as valid UTF-8
    /// was not damaged that way and is left alone.
    /// </summary>
    public static string Repair(string text)
    {
        ArgumentNullException.ThrowIfNull(text);
        if (text.Any(c => c > 0xFF))
        {
            return text;
        }

        try
        {
            return Strict.GetString(Encoding.Latin1.GetBytes(text));
        }
        catch (DecoderFallbackException)
        {
            return text;
        }
    }
}
