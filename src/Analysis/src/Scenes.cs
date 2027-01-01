using System.Globalization;

namespace MediaProcessing.Analysis;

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
        ("outdoor-urban", ["street", "downtown", "shopping_mall/indoor", "parking_lot", "plaza", "alley", "bridge", "tower", "construction_site", "stadium/football", "stadium/baseball"]),
        ("food-object", ["restaurant", "food_court", "bakery/shop", "coffee_shop", "bar", "cafeteria"]),
        ("vehicle", ["airport_terminal", "train_station/platform", "gas_station", "garage/indoor", "highway", "cockpit"]),
    }.SelectMany(g => g.Places.Select(p => (p, g.Group))).ToDictionary(p => p.p, p => p.Group);

    public static IReadOnlyList<string> Categories => Names.Value;

    /// <summary>The three likeliest places and the group of the first. Takes the model's per-place scores (probabilities).</summary>
    public static (string Group, IReadOnlyList<string> Places) Classify(IReadOnlyList<float> scores)
    {
        var top = scores.Select((p, i) => (p, i)).OrderByDescending(t => t.p).Take(3)
            .Select(t => Names.Value[t.i]).ToList();
        return (Groups.GetValueOrDefault(top[0], "general"), [.. top.Select(n => n.Replace('_', '-').Replace('/', '-'))]);
    }

    public static bool AllowsArt(string group) => group is "indoor-cultural" or "indoor-domestic" or "general";
}
