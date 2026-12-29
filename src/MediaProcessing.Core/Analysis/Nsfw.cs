using System.Globalization;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Analysis;

/// <summary>Turns model outputs into decisions. No files, no models: numbers in, answers out.</summary>
public static class Nsfw
{
    private static readonly string[] Labels =
    [
        "FEMALE_GENITALIA_COVERED", "FACE_FEMALE", "BUTTOCKS_EXPOSED", "FEMALE_BREAST_EXPOSED",
        "FEMALE_GENITALIA_EXPOSED", "MALE_BREAST_EXPOSED", "ANUS_EXPOSED", "FEET_EXPOSED", "BELLY_COVERED",
        "FEET_COVERED", "ARMPITS_COVERED", "ARMPITS_EXPOSED", "FACE_MALE", "BELLY_EXPOSED",
        "MALE_GENITALIA_EXPOSED", "ANUS_COVERED", "FEMALE_BREAST_COVERED", "BUTTOCKS_COVERED",
    ];

    private static readonly string[] Explicit = ["FEMALE_GENITALIA_EXPOSED", "MALE_GENITALIA_EXPOSED", "ANUS_EXPOSED"];
    private static readonly string[] Topless = ["FEMALE_BREAST_EXPOSED"];
    private static readonly string[] Context = ["FEET_EXPOSED", "FACE_FEMALE", "FACE_MALE"];
    private static readonly string[] Suggestive = ["FEMALE_BREAST_COVERED", "BELLY_EXPOSED", "BUTTOCKS_EXPOSED"];
    private const float Explicitness = 0.5f;
    private const float Suggestiveness = 0.65f;

    /// <summary>The best score of each label in a [1, 4 + labels, boxes] output.</summary>
    public static IReadOnlyDictionary<string, float> Scores(Tensor output)
    {
        ArgumentNullException.ThrowIfNull(output);
        var boxes = output.Shape[2];
        return Labels.Select((label, i) => (label, score: output.Data.AsSpan((4 + i) * boxes, boxes).ToArray().Max()))
            .ToDictionary(p => p.label, p => p.score);
    }

    /// <returns>explicit, topless, nude_beach, suggestive or safe, and the labels that decided it.</returns>
    public static (string Scene, IReadOnlyList<string> Labels) Classify(IReadOnlyDictionary<string, float> scores)
    {
        ArgumentNullException.ThrowIfNull(scores);
        List<string> Over(string[] labels, float threshold) =>
            [.. labels.Where(l => scores.TryGetValue(l, out var s) && s >= threshold)];

        if (Over(Explicit, Explicitness) is { Count: > 0 } exposed)
        {
            return ("explicit", exposed);
        }

        if (Over(Topless, Explicitness) is { Count: > 0 } topless)
        {
            var context = Over(Context, Explicitness);
            return context.Count > 0 && Over(["BELLY_EXPOSED"], Explicitness).Count > 0
                ? ("nude_beach", [.. topless, "BELLY_EXPOSED", .. context])
                : ("topless", topless);
        }

        return Over(Suggestive, Suggestiveness) is { Count: > 0 } hints ? ("suggestive", hints) : ("safe", []);
    }

    public static IReadOnlyList<string> Keywords(string scene, IReadOnlyList<string> labels)
    {
        ArgumentNullException.ThrowIfNull(labels);
        if (scene == "safe")
        {
            return [];
        }

        var name = scene == "nude_beach" ? "NudeBeach" : CultureInfo.InvariantCulture.TextInfo.ToTitleCase(scene);
        var keywords = new List<string> { "NSFW", "NSFW:" + name, "pipeline:ai-nsfw" };
        if (labels.Any(l => l.StartsWith("MALE_", StringComparison.Ordinal) || l == "FACE_MALE"))
        {
            keywords.Add("NSFW:Male");
        }

        if (labels.Any(l => l.Contains("FEMALE", StringComparison.Ordinal)))
        {
            keywords.Add("NSFW:Female");
        }

        return keywords;
    }
}
