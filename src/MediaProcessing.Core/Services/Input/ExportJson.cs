using System.Text.Json.Nodes;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Core.Services.Input;

/// <summary>
/// An export split over several zips repeats its JSON files. Extraction keeps every copy under a numbered
/// name; this joins them again. Run it on the extracted copies only.
/// </summary>
public static class ExportJson
{
    public static void Merge(string folder, params string[] baseNames)
    {
        ArgumentNullException.ThrowIfNull(baseNames);
        foreach (var baseName in baseNames)
        {
            var copies = Directory.EnumerateFiles(folder, baseName + "*.json")
                .Where(f => IsCopy(Path.GetFileNameWithoutExtension(f), baseName))
                .OrderBy(f => Path.GetFileNameWithoutExtension(f), StringComparer.OrdinalIgnoreCase)
                .ToList();
            if (copies.Count < 2)
            {
                continue;
            }

            var merged = new JsonObject();
            foreach (var copy in copies)
            {
                foreach (var (key, value) in JsonNode.Parse(File.ReadAllText(copy))!.AsObject())
                {
                    if (merged[key] is JsonArray existing && value is JsonArray more)
                    {
                        foreach (var item in more)
                        {
                            existing.Add(item?.DeepClone());
                        }
                    }
                    else
                    {
                        merged[key] = value?.DeepClone();
                    }
                }
            }

            File.WriteAllText(Path.Combine(folder, baseName + ".json"), merged.ToJsonString());
            foreach (var copy in copies.Where(c => !Path.GetFileNameWithoutExtension(c).Equals(baseName, StringComparison.OrdinalIgnoreCase)))
            {
                File.Delete(copy);
            }
        }
    }

    private static bool IsCopy(string name, string baseName)
    {
        var rest = name[baseName.Length..];
        return rest.Length == 0 || (rest[0] is '-' or '_' && rest.Length > 1 && rest[1..].All(char.IsAsciiDigit));
    }
}
