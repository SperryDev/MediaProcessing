using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Core.Tests;

namespace MediaProcessing.Analysis.Tests;

// Rules a26, a28, a44, a45, a48 and a112 of docs/behaviour/ai-and-tools.md.
public sealed class ParityAnalysisRuleTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ProcessRunner _runner = new();
    private readonly List<string> _warnings = [];

    public void Dispose() => _temp.Dispose();

    private sealed class Fake(Func<float[], int[], IReadOnlyList<Tensor>> run) : IModel
    {
        public int Runs { get; private set; }

        public IReadOnlyList<Tensor> Run(float[] data, int[] shape)
        {
            Runs++;
            return run(data, shape);
        }

        public void Dispose()
        {
        }
    }

    private void Tool(string tool, params string[] arguments) =>
        Assert.Equal(0, _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult().ExitCode);

    private string Picture(string name, params string[] how)
    {
        var path = Path.Combine(_temp.Path, name);
        Tool("magick", [.. how, path]);
        return path;
    }

    private async Task Analyze(string path, Dictionary<string, Fake> models)
    {
        using var analyzer = new ImageAnalyzer(
            _runner, [.. models.Keys],
            (name, _) => models.TryGetValue(name, out var m)
                ? Task.FromResult<IModel>(m)
                : throw new ModelUnavailableException("No file."),
            _warnings.Add);
        await analyzer.AnalyzeAsync(
            path, false, new MediaTags(new Dictionary<string, string>()), new PendingMetadata(),
            Path.Combine(_temp.Path, "work"), CancellationToken.None);
    }

    private static Fake NudeNet(int label, float score) => new((_, _) =>
    {
        var data = new float[22 * 2];
        data[((4 + label) * 2) + 1] = score;
        return [new Tensor(data, [1, 22, 2])];
    });

    // The art model returns a CLIP image embedding; the first "art" prompt embedding scores as art.
    private static Fake ArtEmbedding() => new((_, _) => [new Tensor(ArtPrompts.Load().Art[0], [1, 512])]);

    // a26: generic ONNX input is scaled by 1/255 (values in [0, 1]), with no mean/std normalisation.
    [Fact]
    public async Task Generic_onnx_input_is_divided_by_255_into_zero_to_one()
    {
        float[] seen = [];
        var nsfw = new Fake((data, _) =>
        {
            seen = data;
            return [new Tensor(new float[22 * 2], [1, 22, 2])];
        });

        await Analyze(Picture("white.png", "-size", "64x64", "xc:white"), new() { ["nsfw"] = nsfw });

        Assert.Equal(3 * 320 * 320, seen.Length);
        Assert.All(seen, v => Assert.InRange(v, 0f, 1f));
        Assert.Equal(1f, seen[0]);
    }

    // a28: a wide picture fills the square input; a letterboxed one would leave black bars.
    [Fact]
    public async Task A_wide_picture_is_stretched_to_a_square_without_bars()
    {
        float[] seen = [];
        var scene = new Fake((data, _) =>
        {
            seen = data;
            return [new Tensor(new float[365], [1, 365])];
        });

        await Analyze(Picture("wide.png", "-size", "64x32", "xc:white"), new() { ["scene"] = scene });

        var red = seen[..(224 * 224)];
        Assert.All(red, v => Assert.Equal(seen[0], v));
    }

    // The scene model (koz-models Places365 ResNet-18) takes RGB 0-255 and normalises inside, so the input is not scaled.
    [Fact]
    public async Task The_scene_input_is_raw_rgb_from_0_to_255()
    {
        float[] seen = [];
        var scene = new Fake((data, _) =>
        {
            seen = data;
            return [new Tensor(new float[365], [1, 365])];
        });

        await Analyze(Picture("white.png", "-size", "64x64", "xc:white"), new() { ["scene"] = scene });

        Assert.Equal(255f, seen[0]);
    }

    // a44: the top-1 scene group is assigned whatever its score, so a barely-likeliest place still sets it.
    [Fact]
    public void The_top_scene_group_is_used_however_small_its_lead()
    {
        var logits = new float[Scenes.Categories.Count];
        logits[Scenes.Categories.ToList().IndexOf("beach")] = 0.01f;

        var (group, places) = Scenes.Classify(logits);

        Assert.Equal("outdoor-nature", group);
        Assert.Equal("beach", places[0]);
    }

    // a45: the outfit threshold defaults to 0.45.
    [Fact]
    public void The_outfit_threshold_defaults_to_0_45()
    {
        Assert.Equal(0.45, new AiThresholds().Outfit);
    }

    // a48: NSFW flags skip the outfit judgement.
    [Fact]
    public async Task An_outfit_is_not_judged_when_nsfw_flags_the_picture()
    {
        var clothes = new Fake((_, _) => [new Tensor(new float[18 * 16], [1, 18, 4, 4])]);

        await Analyze(Picture("a.jpg", "-size", "64x64", "plasma:fractal"), new()
        {
            ["nsfw"] = NudeNet(4, 0.9f),
            ["outfit"] = clothes,
        });

        Assert.True(clothes.Runs == 0, $"nsfw run; warnings: {string.Join(" | ", _warnings)}");
    }

    // a48: art status skips the outfit judgement.
    [Fact]
    public async Task An_outfit_is_not_judged_when_the_picture_is_art()
    {
        var clothes = new Fake((_, _) => [new Tensor(new float[18 * 16], [1, 18, 4, 4])]);

        await Analyze(Picture("a.jpg", "-size", "64x64", "plasma:fractal"), new()
        {
            ["art"] = ArtEmbedding(),
            ["outfit"] = clothes,
        });

        Assert.True(clothes.Runs == 0, $"art run; warnings: {string.Join(" | ", _warnings)}");
    }

    // a30: the outfit model takes a 512 x 512 input with values scaled to [0, 1].
    [Fact]
    public async Task Outfit_input_is_512_square_scaled_to_unit_range()
    {
        int[] shape = [];
        float[] data = [];
        var clothes = new Fake((d, s) =>
        {
            shape = s;
            data = d;
            return [new Tensor(new float[18 * 16], [1, 18, 4, 4])];
        });

        await Analyze(Picture("wide.png", "-size", "64x32", "xc:white"), new() { ["outfit"] = clothes });

        Assert.Equal([1, 3, 512, 512], shape);
        Assert.All(data, v => Assert.InRange(v, 0f, 1f));
        Assert.Equal(1f, data[0]);
    }

    // a46: the portrait, face-height and selfie-name boosts are added to the clothing score (base 0.5 here).
    [Fact]
    public void Outfit_boosts_are_added_to_the_clothing_score()
    {
        var output = ClothesCovering(pixels: 2);

        Assert.Equal(0.5, Outfits.Classify(output, false, null, "IMG_1.jpg").Score, 6);
        Assert.Equal(0.55, Outfits.Classify(output, true, null, "IMG_1.jpg").Score, 6);
        Assert.Equal(0.55, Outfits.Classify(output, false, 0.3, "IMG_1.jpg").Score, 6);
        Assert.Equal(0.58, Outfits.Classify(output, false, null, "selfie.jpg").Score, 6);
    }

    // Sixteen pixels; the first `pixels` of them are clothing (class 4), the rest background.
    private static Tensor ClothesCovering(int pixels)
    {
        var data = new float[18 * 16];
        for (var p = 0; p < pixels; p++)
        {
            data[(4 * 16) + p] = 1f;
        }

        return new Tensor(data, [1, 18, 4, 4]);
    }

    // a112: outfit is not among the default analyses; its threshold default is 0.45.
    [Fact]
    public void Outfit_is_off_by_default_at_a_threshold_of_0_45()
    {
        Assert.DoesNotContain("outfit", Settings.Default.Ai);
        Assert.Equal(0.45, Settings.Default.AiThresholds.Outfit);
    }
}

