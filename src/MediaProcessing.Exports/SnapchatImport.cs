using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;

namespace MediaProcessing.Exports;

/// <summary>A Snapchat data export: a folder, or zips extracted into run-owned temp.</summary>
public static partial class SnapchatImport
{
    [GeneratedRegex(@"_([0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12})-(main|overlay)(?:[-_]\d+)?\.", RegexOptions.IgnoreCase)]
    private static partial Regex Memory();

    [GeneratedRegex(@"^\d{4}-\d{2}-\d{2}_(.+?)$")]
    private static partial Regex Dated();

    [GeneratedRegex(@"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}")]
    private static partial Regex Stem();

    [GeneratedRegex(@"^(mydata~\d+)(?:-(\d+))?\.zip$", RegexOptions.IgnoreCase)]
    private static partial Regex Part();

    [GeneratedRegex(@"mid=([0-9A-F-]{36})", RegexOptions.IgnoreCase)]
    private static partial Regex MediaId();

    [GeneratedRegex(@"Latitude,\s*Longitude:\s*(-?\d+(?:\.\d*)?)\s*,\s*(-?\d+(?:\.\d*)?)")]
    private static partial Regex Location();

    /// <summary>Gallery files come first, so they are kept when the export holds the same picture.</summary>
    public static IReadOnlyList<ImportPlan> Prepare(string source, string? galleryPath, string temp)
    {
        var plans = new List<ImportPlan>();
        if (galleryPath is not null)
        {
            if (!Directory.Exists(galleryPath))
            {
                throw new FatalRunException($"The gallery folder '{galleryPath}' does not exist.");
            }

            var gallery = InputScan.Scan(galleryPath);
            var (root, archives) = Unpack(gallery.Archives, Path.Combine(temp, "gallery"));
            if (gallery.Media.Count > 0)
            {
                plans.Add(Plan(Path.GetFullPath(galleryPath), gallery.Media, [], []));
            }

            if (archives.Count > 0)
            {
                plans.Add(Plan(root, InputScan.Scan(root).Media, [], []) with { Archives = archives });
            }
        }

        var export = InputScan.Scan(source);
        CheckParts(export.Archives);
        var (extracted, zips) = Unpack(export.Archives, Path.Combine(temp, "export"));
        var scan = zips.Count > 0 ? InputScan.Scan(extracted) : export;
        var memories = new Dictionary<string, JsonElement>(StringComparer.OrdinalIgnoreCase);
        var chats = new Dictionary<string, (string User, JsonElement Message)>(StringComparer.Ordinal);
        foreach (var file in scan.Others.Where(f => Path.GetExtension(f).Equals(".json", StringComparison.OrdinalIgnoreCase)))
        {
            var name = Path.GetFileName(file);
            if (name.StartsWith("memories_history", StringComparison.OrdinalIgnoreCase))
            {
                ReadMemories(Json.Load(file), memories);
            }
            else if (name.StartsWith("chat_history", StringComparison.OrdinalIgnoreCase))
            {
                ReadChats(Json.Load(file), chats);
            }
        }

        var plan = Plan(zips.Count > 0 ? extracted : Path.GetFullPath(source), scan.Media, memories, chats);
        plans.Add(plan with
        {
            Archives = zips,
            Problems = [.. zips.SelectMany(z => z.Result.Problems.Select(p => (z.Zip, p)))],
        });
        return plans;
    }

    private static (string Root, List<(string Zip, ZipResult Result)> Archives) Unpack(IReadOnlyList<string> zips, string folder)
    {
        var results = zips.Select(z => (z, ZipExtractor.Extract(z, folder, long.MaxValue))).ToList();
        return (folder, results);
    }

    private static void CheckParts(IReadOnlyList<string> archives)
    {
        var groups = archives.Select(a => Part().Match(Path.GetFileName(a))).Where(m => m.Success)
            .GroupBy(m => m.Groups[1].Value, StringComparer.OrdinalIgnoreCase);
        foreach (var group in groups)
        {
            var numbers = group.Select(m => m.Groups[2].Success ? int.Parse(m.Groups[2].Value, CultureInfo.InvariantCulture) : 1).ToHashSet();
            var missing = Enumerable.Range(1, numbers.Max()).Where(n => !numbers.Contains(n)).ToList();
            if (missing.Count > 0)
            {
                throw new FatalRunException($"Part {string.Join(", ", missing)} of '{group.Key}' is missing.");
            }
        }
    }

    private static void ReadMemories(JsonElement json, Dictionary<string, JsonElement> memories)
    {
        foreach (var record in Json.Items(Json.Get(json, "Saved Media")))
        {
            var match = MediaId().Match(Json.Text(record, "Download Link") ?? "");
            if (match.Success)
            {
                memories.TryAdd(match.Groups[1].Value, record);
            }

            // A file named after its time instead of its id is matched by the time.
            if (Utc(Json.Text(record, "Date")) is { } date)
            {
                memories.TryAdd(date.ToString("yyyy-MM-dd_HH-mm-ss", CultureInfo.InvariantCulture), record);
            }
        }
    }

    private static void ReadChats(JsonElement json, Dictionary<string, (string, JsonElement)> chats)
    {
        if (json.ValueKind != JsonValueKind.Object)
        {
            return;
        }

        foreach (var conversation in json.EnumerateObject())
        {
            foreach (var message in Json.Items(conversation.Value))
            {
                foreach (var token in (Json.Text(message, "Media IDs") ?? "")
                    .Split('|', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries))
                {
                    chats.TryAdd(token, (conversation.Name, message));
                }
            }
        }
    }

    private static DateTimeOffset? Utc(string? text) =>
        DateTimeOffset.TryParseExact(
            text, "yyyy-MM-dd HH:mm:ss 'UTC'", CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var value)
            ? value
            : null;

    private static ImportPlan Plan(
        string root, IReadOnlyList<string> media, Dictionary<string, JsonElement> memories,
        Dictionary<string, (string User, JsonElement Message)> chats) =>
        new(root, [.. media.Select(file => new ImportItem(file, Describe(Path.GetFileName(file), memories, chats)))]);

    private static ImportInfo Describe(
        string name, Dictionary<string, JsonElement> memories,
        Dictionary<string, (string User, JsonElement Message)> chats)
    {
        ImportInfo info;
        var memory = Memory().Match(name);
        var token = Dated().Match(Path.GetFileNameWithoutExtension(name));
        var stem = Stem().Match(name);
        var id = memory.Success ? memory.Groups[1].Value.ToUpperInvariant() : null;
        JsonElement record = default;
        var found = (id is not null && memories.TryGetValue(id, out record))
            || (stem.Success && memories.TryGetValue(stem.Value, out record));
        if (memory.Success || found)
        {
            var suffix = memory.Success ? "-" + memory.Groups[2].Value.ToLowerInvariant() : "";
            if (found)
            {
                id ??= MediaId().Match(Json.Text(record, "Download Link") ?? "") is { Success: true } link
                    ? link.Groups[1].Value.ToUpperInvariant()
                    : null;
                var place = Location().Match(Json.Text(record, "Location") ?? "");
                var latitude = place.Success ? double.Parse(place.Groups[1].Value, CultureInfo.InvariantCulture) : 0;
                var longitude = place.Success ? double.Parse(place.Groups[2].Value, CultureInfo.InvariantCulture) : 0;
                // Snapchat writes 0, 0 when it does not know the place.
                var known = Math.Abs(latitude) >= 0.001 || Math.Abs(longitude) >= 0.001;
                info = new ImportInfo
                {
                    Utc = Utc(Json.Text(record, "Date")),
                    Latitude = known ? latitude : null,
                    Longitude = known ? longitude : null,
                    Suffix = suffix,
                };
                if (Json.Text(record, "Media Type") is { } type)
                {
                    info.Fields["XMP-dc:Description"] = $"Snapchat Memory ({type})";
                }

                info.Keywords.AddRange(["Snapchat", "Memory"]);
            }
            else
            {
                info = new ImportInfo { Suffix = suffix };
            }

            if (id is not null)
            {
                info.Fields["XMP-dc:Identifier"] = id;
            }
        }
        else if (token.Success && chats.TryGetValue(token.Groups[1].Value, out var chat))
        {
            info = new ImportInfo { Utc = Utc(Json.Text(chat.Message, "Created")) };
            if (Json.Text(chat.Message, "Content") is { } content)
            {
                info.Fields["XMP-dc:Description"] = content;
            }

            var sent = Flag(chat.Message, "IsSender");
            info.Keywords.Add(sent ? "Sent" : "Received");
            if (sent && Flag(chat.Message, "IsSaved"))
            {
                info.Keywords.Add("Was Saved");
            }

            info.Keywords.Add("Conversation: " + chat.User);
            info.Fields["XMP-dc:Identifier"] = token.Groups[1].Value;
        }
        else
        {
            info = new ImportInfo();
        }

        info.Fields["XMP:Source"] = "Snapchat";
        info.Fields["IPTC:Source"] = "Snapchat";
        return info;
    }

    private static bool Flag(JsonElement element, string name) =>
        Json.Get(element, name) is { } value
        && (value.ValueKind == JsonValueKind.True
            || (value.ValueKind == JsonValueKind.String && value.GetString() == "true"));
}
