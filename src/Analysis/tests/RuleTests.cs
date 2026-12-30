using MediaProcessing.Core.Models;

namespace MediaProcessing.Analysis.Tests;

/// <summary>Rules that are decided from numbers alone: no models and no files.</summary>
public sealed class RuleTests
{
    private static Dictionary<string, float> Scores(params (string Label, float Score)[] scores) =>
        scores.ToDictionary(s => s.Label, s => s.Score);

    private static float[] Peak(string place)
    {
        var logits = new float[Scenes.Categories.Count];
        logits[Scenes.Categories.ToList().IndexOf(place)] = 9;
        return logits;
    }

    [Fact]
    public void Outfit_score_is_four_times_the_clothing_share_up_to_one()
    {
        // Ten pixels, one of them clothing: a share of 0.1 scores 0.4.
        var data = new float[18 * 10];
        for (var pixel = 1; pixel < 10; pixel++)
        {
            data[pixel] = 1;
        }

        data[(4 * 10) + 0] = 1;

        var (score, _) = Outfits.Classify(new Tensor(data, [1, 18, 1, 10]), portrait: false, faceHeight: null, "x.jpg");

        Assert.Equal(0.4, score, precision: 6);
    }

    [Theory]
    [InlineData("FEMALE_GENITALIA_EXPOSED", "explicit")]
    [InlineData("FEMALE_BREAST_EXPOSED", "topless")]
    [InlineData("BELLY_EXPOSED", "suggestive")]
    [InlineData("FEMALE_BREAST_COVERED", "safe")]
    public void The_most_explicit_scene_wins(string high, string expected)
    {
        var scores = Scores((high, 0.9f));

        Assert.Equal(expected, Nsfw.Classify(scores).Scene);
    }

    [Fact]
    public void A_belly_with_breast_and_feet_is_a_nude_beach()
    {
        var scores = Scores(("FEMALE_BREAST_EXPOSED", 0.9f), ("BELLY_EXPOSED", 0.9f), ("FEET_EXPOSED", 0.9f));

        Assert.Equal("nude_beach", Nsfw.Classify(scores).Scene);
    }

    [Fact]
    public void A_belly_without_context_is_topless_not_a_beach()
    {
        var scores = Scores(("FEMALE_BREAST_EXPOSED", 0.9f), ("BELLY_EXPOSED", 0.9f));

        Assert.Equal("topless", Nsfw.Classify(scores).Scene);
    }

    [Fact]
    public void Nothing_high_is_safe()
    {
        Assert.Equal("safe", Nsfw.Classify(Scores(("FACE_FEMALE", 0.99f))).Scene);
    }

    [Fact]
    public void Nsfw_keywords_name_the_scene_and_sex_of_the_labels()
    {
        Assert.Equal(
            ["NSFW", "NSFW:Explicit", "pipeline:ai-nsfw", "NSFW:Female"],
            Nsfw.Keywords("explicit", ["FEMALE_GENITALIA_EXPOSED"]));
        Assert.Equal(
            ["NSFW", "NSFW:NudeBeach", "pipeline:ai-nsfw", "NSFW:Male", "NSFW:Female"],
            Nsfw.Keywords("nude_beach", ["MALE_BREAST_EXPOSED", "FEMALE_BREAST_EXPOSED"]));
        Assert.Empty(Nsfw.Keywords("safe", []));
    }

    [Theory]
    [InlineData("bedroom", "indoor-domestic")]
    [InlineData("museum/indoor", "indoor-cultural")]
    [InlineData("beach", "outdoor-nature")]
    [InlineData("stadium/football", "outdoor-urban")]
    [InlineData("restaurant", "food-object")]
    [InlineData("airport_terminal", "vehicle")]
    public void A_scene_belongs_to_its_group(string place, string group)
    {
        var (found, _) = Scenes.Classify(Peak(place));

        Assert.Equal(group, found);
    }

    [Fact]
    public void A_place_outside_the_groups_is_general_and_its_name_is_made_safe()
    {
        var (group, places) = Scenes.Classify(Peak("museum/indoor"));

        Assert.Equal("indoor-cultural", group);
        Assert.Equal("museum-indoor", places[0]);
        var ungrouped = Scenes.Categories.First(c => Scenes.Classify(Peak(c)).Group == "general");
        Assert.Equal("general", Scenes.Classify(Peak(ungrouped)).Group);
    }

    [Fact]
    public void The_three_likeliest_places_are_listed_in_order()
    {
        var logits = new float[Scenes.Categories.Count];
        logits[Scenes.Categories.ToList().IndexOf("bedroom")] = 9;
        logits[Scenes.Categories.ToList().IndexOf("kitchen")] = 8;
        logits[Scenes.Categories.ToList().IndexOf("beach")] = 7;

        var (_, places) = Scenes.Classify(logits);

        Assert.Equal(["bedroom", "kitchen", "beach"], places);
    }

    [Fact]
    public void Each_face_is_written_as_a_normalised_region()
    {
        var text = Faces.Metadata([new Region(0.25, 0.5, 0.1, 0.2, 0.9f)], 640, 480);

        Assert.Contains("AppliedToDimensions={W=640,H=480,Unit=pixel}", text, StringComparison.Ordinal);
        Assert.Contains("Area={X=0.25,Y=0.5,W=0.1,H=0.2,Unit=normalized},Type=Face", text, StringComparison.Ordinal);
    }
}
