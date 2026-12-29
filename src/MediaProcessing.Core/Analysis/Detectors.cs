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

/// <summary>A box in fractions of the picture, centre first, as image metadata stores regions.</summary>
public sealed record Region(double X, double Y, double Width, double Height, float Score);

public static class Faces
{
    public const int Size = 640;
    private static readonly int[] Strides = [8, 16, 32];

    /// <summary>Decodes YuNet's outputs for a picture placed at the top left of a square of <see cref="Size"/>.</summary>
    public static IReadOnlyList<Region> Decode(IReadOnlyList<Tensor> outputs, int width, int height, float threshold = 0.6f)
    {
        ArgumentNullException.ThrowIfNull(outputs);
        var scale = (double)Size / Math.Max(width, height);
        var (shownWidth, shownHeight) = (width * scale, height * scale);
        var found = new List<Region>();
        for (var level = 0; level < Strides.Length; level++)
        {
            var stride = Strides[level];
            var columns = Size / stride;
            var (classes, objects, boxes) = (outputs[level].Data, outputs[level + 3].Data, outputs[level + 6].Data);
            for (var i = 0; i < classes.Length; i++)
            {
                var score = MathF.Sqrt(Math.Clamp(classes[i], 0, 1) * Math.Clamp(objects[i], 0, 1));
                if (score < threshold)
                {
                    continue;
                }

                var x = ((i % columns) + boxes[4 * i]) * stride;
                var y = ((i / columns) + boxes[(4 * i) + 1]) * stride;
                var w = MathF.Exp(boxes[(4 * i) + 2]) * stride;
                var h = MathF.Exp(boxes[(4 * i) + 3]) * stride;
                found.Add(new Region(
                    Math.Clamp(x / shownWidth, 0, 1), Math.Clamp(y / shownHeight, 0, 1),
                    Math.Clamp(w / shownWidth, 0, 1), Math.Clamp(h / shownHeight, 0, 1), score));
            }
        }

        var kept = new List<Region>();
        foreach (var face in found.OrderByDescending(f => f.Score))
        {
            if (kept.All(k => Overlap(k, face) < 0.3))
            {
                kept.Add(face);
            }
        }

        return kept;
    }

    private static double Overlap(Region a, Region b)
    {
        var width = Math.Min(a.X + (a.Width / 2), b.X + (b.Width / 2)) - Math.Max(a.X - (a.Width / 2), b.X - (b.Width / 2));
        var height = Math.Min(a.Y + (a.Height / 2), b.Y + (b.Height / 2)) - Math.Max(a.Y - (a.Height / 2), b.Y - (b.Height / 2));
        var shared = Math.Max(0, width) * Math.Max(0, height);
        return shared / ((a.Width * a.Height) + (b.Width * b.Height) - shared);
    }

    /// <summary>The MWG region structure in exiftool's notation.</summary>
    public static string Metadata(IReadOnlyList<Region> faces, int width, int height)
    {
        ArgumentNullException.ThrowIfNull(faces);
        static string N(double value) => value.ToString("0.######", CultureInfo.InvariantCulture);
        var list = string.Join(",", faces.Select(f =>
            $"{{Area={{X={N(f.X)},Y={N(f.Y)},W={N(f.Width)},H={N(f.Height)},Unit=normalized}},Type=Face}}"));
        return $"{{AppliedToDimensions={{W={width},H={height},Unit=pixel}},RegionList=[{list}]}}";
    }
}

public static class Scores
{
    public static float[] Softmax(IReadOnlyList<float> logits)
    {
        ArgumentNullException.ThrowIfNull(logits);
        var max = logits.Max();
        var raised = logits.Select(v => MathF.Exp(v - max)).ToArray();
        var sum = raised.Sum();
        return [.. raised.Select(v => v / sum)];
    }
}

public static class Scenes
{
    private static readonly Lazy<string[]> Names = new(() =>
    {
        using var stream = typeof(Scenes).Assembly.GetManifestResourceStream("places365.txt")!;
        using var reader = new StreamReader(stream);
        return [.. reader.ReadToEnd().Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
            // "/a/apartment_building/outdoor 7" is the category apartment_building/outdoor.
            .Select(line => line.Split(' ')[0][3..])];
    });

    private static readonly Dictionary<string, string> Groups = new (string Group, string[] Places)[]
    {
        ("indoor-cultural", ["art_gallery", "art_studio", "museum/indoor", "library/indoor", "archive"]),
        ("indoor-domestic", ["bedroom", "bathroom", "living_room", "kitchen", "dining_room", "childs_room", "dorm_room", "home_office", "closet"]),
        ("indoor-work", ["office", "conference_room", "classroom", "hospital_room", "locker_room"]),
        ("outdoor-nature", ["beach", "mountain", "forest_path", "field/cultivated", "desert/sand", "lake/natural", "waterfall", "canyon", "sky", "snowfield", "swamp", "rainforest"]),
        ("outdoor-urban", ["street", "downtown", "shopping_mall/indoor", "parking_lot", "plaza", "alley", "bridge", "tower", "construction_site", "stadium/outdoor"]),
        ("food-object", ["restaurant", "food_court", "bakery/shop", "coffee_shop", "bar", "cafeteria"]),
        ("vehicle", ["airport_terminal", "train_station/platform", "gas_station", "garage/indoor", "highway", "cockpit"]),
    }.SelectMany(g => g.Places.Select(p => (p, g.Group))).ToDictionary(p => p.p, p => p.Group);

    public static IReadOnlyList<string> Categories => Names.Value;

    /// <summary>The three likeliest places and the group of the first.</summary>
    public static (string Group, IReadOnlyList<string> Places) Classify(IReadOnlyList<float> logits)
    {
        var top = Scores.Softmax(logits).Select((p, i) => (p, i)).OrderByDescending(t => t.p).Take(3)
            .Select(t => Names.Value[t.i]).ToList();
        return (Groups.GetValueOrDefault(top[0], "general"), [.. top.Select(n => n.Replace('_', '-').Replace('/', '-'))]);
    }

    public static bool AllowsArt(string group) => group is "indoor-cultural" or "indoor-domestic" or "general";
}

public static class Outfits
{
    private static readonly int[] Clothing = [4, 5, 6, 7, 8, 17];

    /// <summary>Scores a [1, 18, height, width] segmentation.</summary>
    public static (double Score, IReadOnlyList<string> Flags) Classify(
        Tensor output, bool portrait, double? faceHeight, string fileName)
    {
        ArgumentNullException.ThrowIfNull(output);
        ArgumentNullException.ThrowIfNull(fileName);
        var (classes, pixels) = (output.Shape[1], output.Shape[2] * output.Shape[3]);
        var counts = new int[classes];
        for (var pixel = 0; pixel < pixels; pixel++)
        {
            var best = 0;
            for (var c = 1; c < classes; c++)
            {
                if (output.Data[(c * pixels) + pixel] > output.Data[(best * pixels) + pixel])
                {
                    best = c;
                }
            }

            counts[best]++;
        }

        var fraction = (double)Clothing.Sum(c => counts[c]) / pixels;
        var flags = new List<string>();
        var score = Math.Min(1, fraction * 4);
        // Without visible clothing a file name or shape says nothing about an outfit.
        if (fraction <= 0.05)
        {
            return (score, flags);
        }

        if (counts[12] + counts[13] > 0 || faceHeight < 0.4)
        {
            flags.Add("full-body");
        }

        if (counts[8] + counts[17] > 0)
        {
            flags.Add("dressed-up");
        }

        score += (portrait ? 0.05 : 0) + (faceHeight < 0.4 ? 0.05 : 0);
        if (fileName.Contains("mirror", StringComparison.OrdinalIgnoreCase) || fileName.Contains("selfie", StringComparison.OrdinalIgnoreCase))
        {
            score += 0.08;
            flags.Add("mirror-selfie");
        }

        return (Math.Min(1, score), flags);
    }
}
