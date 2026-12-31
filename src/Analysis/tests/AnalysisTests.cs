using MediaProcessing.Analysis;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class AnalysisTests : IDisposable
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
        Tool("magick", [.. how.Length > 0 ? how : ["-size", "96x64", "plasma:fractal"], path]);
        return path;
    }

    private async Task<PendingMetadata> Analyze(
        string path, Dictionary<string, Fake> models, bool video = false, params string[] also)
    {
        using var analyzer = new ImageAnalyzer(
            _runner, [.. models.Keys, .. also],
            (name, _) => models.TryGetValue(name, out var m)
                ? Task.FromResult<IModel>(m)
                : throw new ModelUnavailableException("No file."),
            _warnings.Add);
        var pending = new PendingMetadata();
        await analyzer.AnalyzeAsync(
            path, video, new MediaTags(new Dictionary<string, string>()), pending, Path.Combine(_temp.Path, "work"),
            CancellationToken.None);
        return pending;
    }

    private static Fake NudeNet(int label, float score) => new((_, _) =>
    {
        var data = new float[22 * 2];
        data[((4 + label) * 2) + 1] = score;
        return [new Tensor(data, [1, 22, 2])];
    });

    private static Fake Embedding(float[] embedding) => new((_, _) => [new Tensor(embedding, [1, 512])]);

    // An embedding on the line from a "not art" prompt to an "art" prompt whose art score is the target.
    private static float[] EmbeddingWithArtScore(double target)
    {
        var prompts = ArtPrompts.Load();
        float[] Mix(double w) =>
            [.. Enumerable.Range(0, 512).Select(i => (float)((w * prompts.Art[0][i]) + ((1 - w) * prompts.NotArt[0][i])))];
        var (low, high) = (0.0, 1.0);
        for (var step = 0; step < 60; step++)
        {
            var middle = (low + high) / 2;
            if (prompts.ArtProbability(Mix(middle)) < target)
            {
                low = middle;
            }
            else
            {
                high = middle;
            }
        }

        return Mix((low + high) / 2);
    }

    [Theory]
    [InlineData("""{"explicit":0.9}""", "safe")]
    [InlineData("""{"explicit":0.3}""", "explicit")]
    [InlineData("{}", "explicit")]
    public void The_settings_decide_how_sure_a_finding_must_be(string thresholds, string scene)
    {
        var settings = Settings.Parse($$"""{"aiThresholds":{{thresholds}}}""");

        var (found, _) = Nsfw.Classify(
            new Dictionary<string, float> { ["ANUS_EXPOSED"] = 0.6f }, settings.AiThresholds);

        Assert.Equal(scene, found);
    }

    [Theory]
    [InlineData(4, 0.5f, "NSFW:Explicit", true)]
    [InlineData(3, 0.5f, "NSFW:Topless", true)]
    [InlineData(13, 0.65f, "NSFW:Suggestive", false)]
    [InlineData(16, 0.9f, null, true)]
    [InlineData(4, 0.49f, null, true)]
    [InlineData(16, 0.64f, null, true)]
    public async Task Nsfw_decisions_follow_the_thresholds(int label, float score, string? keyword, bool female)
    {
        var pending = await Analyze(Picture("a.jpg"), new() { ["nsfw"] = NudeNet(label, score) });

        if (keyword is null)
        {
            Assert.Empty(pending.Keywords);
        }
        else
        {
            Assert.Contains(keyword, pending.Keywords);
            Assert.Equal(female, pending.Keywords.Contains("NSFW:Female"));
        }
    }

    [Fact]
    public async Task Three_frames_of_a_video_are_looked_at()
    {
        var clip = Path.Combine(_temp.Path, "a.mp4");
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", clip);
        var model = NudeNet(0, 0);

        await Analyze(clip, new() { ["nsfw"] = model }, video: true);

        Assert.Equal(3, model.Runs);
    }

    [Fact]
    public async Task Exif_orientation_is_applied_before_the_model_sees_the_picture()
    {
        // Stored 64 wide and 32 high, shown upright: the letterbox must leave the right half black.
        var path = Picture("a.jpg", "-size", "64x32", "xc:white");
        Tool("exiftool", "-overwrite_original", "-n", "-Orientation=6", path);
        float[] seen = [];
        var model = new Fake((data, _) =>
        {
            seen = data;
            return [new Tensor(new float[22], [1, 22, 1])];
        });

        await Analyze(path, new() { ["nsfw"] = model });

        Assert.True(seen[(160 * 320) + 80] > 0.9f);
        Assert.True(seen[(160 * 320) + 240] < 0.1f);
    }

    [Fact]
    public void Faces_are_decoded_once_and_placed_as_fractions()
    {
        static Tensor Zeros(int cells, int each) => new(new float[cells * each], [1, cells, each]);
        var outputs = new[]
        {
            Zeros(6400, 1), Zeros(1600, 1), Zeros(400, 1), Zeros(6400, 1), Zeros(1600, 1), Zeros(400, 1),
            Zeros(6400, 4), Zeros(1600, 4), Zeros(400, 4),
        };
        // Two neighbouring cells report the same face, 160 pixels square around (320, 160).
        foreach (var (cell, shift) in new[] { ((10 * 40) + 20, 0f), ((10 * 40) + 21, -1f) })
        {
            outputs[1].Data[cell] = outputs[4].Data[cell] = 0.9f;
            outputs[7].Data[4 * cell] = shift;
            outputs[7].Data[(4 * cell) + 2] = outputs[7].Data[(4 * cell) + 3] = MathF.Log(10);
        }

        var face = Assert.Single(Faces.Decode(outputs, 1280, 640));

        Assert.Equal((0.5, 0.5, 0.25, 0.5), (face.X, face.Y, Math.Round(face.Width, 3), Math.Round(face.Height, 3)));
        Assert.Equal(
            "{AppliedToDimensions={W=1280,H=640,Unit=pixel},RegionList=[{Area={X=0.5,Y=0.5,W=0.25,H=0.5,Unit=normalized},Type=Face}]}",
            Faces.Metadata([face with { Width = 0.25, Height = 0.5 }], 1280, 640));
    }

    [Theory]
    [InlineData(0.55f, 1)]
    [InlineData(0.45f, 0)]
    public void A_face_needs_a_score_of_a_half(float score, int expected)
    {
        static Tensor Zeros(int cells, int each) => new(new float[cells * each], [1, cells, each]);
        var outputs = new[]
        {
            Zeros(6400, 1), Zeros(1600, 1), Zeros(400, 1), Zeros(6400, 1), Zeros(1600, 1), Zeros(400, 1),
            Zeros(6400, 4), Zeros(1600, 4), Zeros(400, 4),
        };
        outputs[1].Data[0] = outputs[4].Data[0] = score;

        Assert.Equal(expected, Faces.Decode(outputs, 640, 640).Count);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task An_outfit_is_judged_without_a_face(bool faceFinder)
    {
        var clothes = new Fake((_, _) =>
        {
            var data = new float[18 * 16];
            Array.Fill(data, 1, 4 * 16, 16);
            return [new Tensor(data, [1, 18, 4, 4])];
        });
        var models = new Dictionary<string, Fake> { ["outfit"] = clothes };
        if (faceFinder)
        {
            models["face"] = new((_, _) =>
                [.. Enumerable.Range(0, 9).Select(o => new Tensor(new float[o < 6 ? 1 : 4], [o < 6 ? 1 : 4]))]);
        }

        var pending = await Analyze(Picture("a.jpg"), models);

        Assert.Equal(1, clothes.Runs);
        Assert.Contains("outfit", pending.Keywords);
    }

    [Theory]
    [InlineData("pipeline:quality:intentional-blur")]
    [InlineData("pipeline:quality:filter-effects")]
    public async Task Blur_that_was_meant_is_not_judged(string keyword)
    {
        using var analyzer = new ImageAnalyzer(
            _runner, ["blur"], (_, _) => throw new ModelUnavailableException("No file."), _warnings.Add);
        var pending = new PendingMetadata();

        await analyzer.AnalyzeAsync(
            Picture("flat.png", "-size", "64x64", "xc:gray"), false,
            new MediaTags(new Dictionary<string, string> { ["XMP:Subject"] = "a; " + keyword }), pending,
            Path.Combine(_temp.Path, "work"), CancellationToken.None);

        Assert.Empty(pending.Keywords);
    }

    [Theory]
    [InlineData("beach", false)]
    [InlineData("art_gallery", true)]
    public async Task The_scene_decides_whether_art_is_looked_for(string place, bool looked)
    {
        var logits = new float[365];
        logits[Scenes.Categories.ToList().IndexOf(place)] = 10;
        var art = Embedding(ArtPrompts.Load().Art[0]);

        var pending = await Analyze(Picture("a.jpg"), new()
        {
            ["scene"] = new((_, _) => [new Tensor(logits, [1, 365])]),
            ["art"] = art,
        });

        Assert.Equal(looked ? 1 : 0, art.Runs);
        Assert.Contains("scene:" + place.Replace('_', '-'), pending.Keywords);
        Assert.Equal(looked, pending.Keywords.Contains("art"));
    }

    [Theory]
    [InlineData(0.5, "art:borderline")]
    [InlineData(0.0001, null)]
    [InlineData(0.99, "art")]
    public async Task An_unsure_art_score_is_marked_borderline(double target, string? keyword)
    {
        var pending = await Analyze(Picture("a.jpg"), new() { ["art"] = Embedding(EmbeddingWithArtScore(target)) });

        Assert.Equal(keyword is null ? [] : [keyword], pending.Keywords);
    }

    [Fact]
    public async Task A_flat_picture_is_blurred_and_a_detailed_one_is_not()
    {
        var flat = await Analyze(Picture("flat.png", "-size", "64x64", "xc:gray"), [], also: "blur");
        var sharp = await Analyze(Picture("sharp.png", "-size", "64x64", "pattern:checkerboard"), [], also: "blur");

        Assert.Equal(["pipeline:quality:unrecoverable-blur"], flat.Keywords);
        Assert.Empty(sharp.Keywords);
    }

    // As in a phone's raw file: a picture the decoder refuses, with a JPEG preview at a stated offset.
    [Fact]
    public async Task A_raw_file_the_decoder_refuses_is_analysed_from_its_preview()
    {
        var preview = File.ReadAllBytes(Picture("preview.jpg", "-size", "64x64", "xc:gray"));
        var picture = File.ReadAllBytes(Picture("a.tif"));
        var dng = Path.Combine(_temp.Path, "a.dng");
        File.WriteAllBytes(dng, [.. picture, .. preview]);
        using var analyzer = new ImageAnalyzer(
            new Offsets(_runner, picture.Length, preview.Length), ["blur"],
            (_, _) => throw new ModelUnavailableException("No file."), _warnings.Add);
        var pending = new PendingMetadata();

        await analyzer.AnalyzeAsync(
            dng, false, new MediaTags(new Dictionary<string, string>()), pending, _temp.Path, CancellationToken.None);

        Assert.Equal(["pipeline:quality:unrecoverable-blur"], pending.Keywords);
    }

    private sealed class Offsets(IProcessRunner real, int start, int length) : IProcessRunner
    {
        public Task<ToolResult> RunAsync(
            string tool, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation) =>
            tool == "exiftool"
                ? Task.FromResult(new ToolResult(0, $$"""[{"PreviewJXLStart":{{start}},"PreviewJXLLength":{{length}}}]""", ""))
                : real.RunAsync(tool, arguments, timeout, cancellation);
    }

    [Fact]
    public async Task A_missing_model_is_reported_once_and_writes_nothing()
    {
        var path = Picture("a.jpg");
        using var analyzer = new ImageAnalyzer(
            _runner, ["nsfw"], (_, _) => throw new ModelUnavailableException("No file."), _warnings.Add);
        var pending = new PendingMetadata();
        for (var i = 0; i < 2; i++)
        {
            await analyzer.AnalyzeAsync(
                path, false, new MediaTags(new Dictionary<string, string>()), pending, _temp.Path, CancellationToken.None);
        }

        Assert.Single(_warnings);
        Assert.Empty(pending.Keywords);
    }

    [Theory]
    [InlineData(4, "selfie.jpg", true)]
    [InlineData(0, "mirror_selfie.jpg", false)]
    public void An_outfit_needs_visible_clothing_whatever_the_file_is_called(int label, string name, bool outfit)
    {
        var data = new float[18 * 16];
        Array.Fill(data, 1, label * 16, 16);

        var (score, _) = Outfits.Classify(new Tensor(data, [1, 18, 4, 4]), portrait: true, faceHeight: null, name);

        Assert.Equal(outfit, score >= 0.45);
    }

    // MEDIAPROCESSING_TEST_OUTFITS names a folder of pictures that each show an outfit; they are never committed.
    [Fact]
    public async Task Real_outfit_pictures_are_tagged()
    {
        var folder = IntegrationFiles.RequireFolder(
            "MEDIAPROCESSING_TEST_MODELS", "face_detection_yunet_2023mar.onnx", "segformer_b2_clothes.onnx");
        var outfits = IntegrationFiles.RequireFolder("MEDIAPROCESSING_TEST_OUTFITS");

        var files = new Dictionary<string, string>
        {
            ["face"] = "face_detection_yunet_2023mar.onnx", ["outfit"] = "segformer_b2_clothes.onnx",
        };
        using var analyzer = new ImageAnalyzer(
            _runner, [.. files.Keys],
            (name, _) => Task.FromResult<IModel>(OnnxModel.Load(Path.Combine(folder, files[name]), OnnxModel.DirectMl, _warnings.Add)),
            _warnings.Add);
        var pictures = Directory.GetFiles(outfits);
        var tagged = 0;
        foreach (var picture in pictures)
        {
            var pending = new PendingMetadata();
            await analyzer.AnalyzeAsync(
                picture, false, new MediaTags(new Dictionary<string, string>()), pending, _temp.Path,
                CancellationToken.None);
            tagged += pending.Keywords.Contains("outfit") ? 1 : 0;
        }

        Assert.NotEmpty(pictures);
        Assert.True(tagged * 10 >= pictures.Length * 9, $"Only {tagged} of {pictures.Length} were tagged.");
    }

    // MEDIAPROCESSING_TEST_NSFW names a folder of pictures and videos that should each be flagged; never committed.
    [Fact]
    public async Task Real_nsfw_media_is_flagged()
    {
        var folder = IntegrationFiles.RequireFolder("MEDIAPROCESSING_TEST_MODELS", "320n.onnx");
        var samples = IntegrationFiles.RequireFolder("MEDIAPROCESSING_TEST_NSFW");

        using var analyzer = new ImageAnalyzer(
            _runner, ["nsfw"],
            (_, _) => Task.FromResult<IModel>(OnnxModel.Load(Path.Combine(folder, "320n.onnx"), OnnxModel.DirectMl, _warnings.Add)),
            _warnings.Add);
        var media = Directory.GetFiles(samples)
            .Where(f => !f.EndsWith(".json", StringComparison.OrdinalIgnoreCase)).ToArray();
        var flagged = 0;
        foreach (var file in media)
        {
            var pending = new PendingMetadata();
            await analyzer.AnalyzeAsync(
                file, file.EndsWith(".mov", StringComparison.OrdinalIgnoreCase),
                new MediaTags(new Dictionary<string, string>()), pending, _temp.Path, CancellationToken.None);
            flagged += pending.Keywords.Contains("pipeline:ai-nsfw") ? 1 : 0;
        }

        Assert.NotEmpty(media);
        Assert.True(flagged * 10 >= media.Length * 9, $"Only {flagged} of {media.Length} were flagged.");
    }

    // MEDIAPROCESSING_TEST_CLEAN names folders, separated by the path separator, of pictures that show no nudity;
    // they are never committed. MEDIAPROCESSING_TEST_CLEAN_MAX is how many may be flagged (default 0).
    [Fact]
    public async Task Known_clean_pictures_are_not_flagged_as_nsfw()
    {
        if (Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_MODELS") is not { } folder
            || Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_CLEAN") is not { } clean)
        {
            return;
        }

        var allowed = int.TryParse(Environment.GetEnvironmentVariable("MEDIAPROCESSING_TEST_CLEAN_MAX"), out var max) ? max : 0;
        using var analyzer = new ImageAnalyzer(
            _runner, ["nsfw"],
            (_, _) => Task.FromResult<IModel>(OnnxModel.Load(Path.Combine(folder, "nsfw.onnx"), OnnxModel.DirectMl, _warnings.Add)),
            _warnings.Add);
        var pictures = clean.Split(Path.PathSeparator)
            .SelectMany(d => Directory.GetFiles(d, "*", SearchOption.AllDirectories))
            .Where(f => Path.GetExtension(f) is ".jpg" or ".jpeg" or ".png" or ".heic" or ".JPG" or ".JPEG" or ".HEIC")
            .ToArray();
        var flagged = new List<string>();
        foreach (var picture in pictures)
        {
            var pending = new PendingMetadata();
            await analyzer.AnalyzeAsync(
                picture, false, new MediaTags(new Dictionary<string, string>()), pending, _temp.Path,
                CancellationToken.None);
            if (pending.Keywords.Contains("pipeline:ai-nsfw"))
            {
                flagged.Add($"{picture} [{string.Join(", ", pending.Keywords)}]");
            }
        }

        Assert.NotEmpty(pictures);
        Assert.True(
            flagged.Count <= allowed,
            $"{flagged.Count} of {pictures.Length} clean pictures were flagged (allowed {allowed}): {string.Join("; ", flagged)}");
    }

    // Runs the real models when MEDIAPROCESSING_TEST_MODELS names a folder holding them; CI has none.
    [Fact]
    public async Task Real_models_accept_the_inputs_and_give_readable_outputs()
    {
        var folder = IntegrationFiles.RequireFolder(
            "MEDIAPROCESSING_TEST_MODELS", "320n.onnx", "face_detection_yunet_2023mar.onnx", "segformer_b2_clothes.onnx",
            "places365-resnet50.onnx", "art-classifier.onnx");

        var files = new Dictionary<string, string>
        {
            ["nsfw"] = "320n.onnx", ["face"] = "face_detection_yunet_2023mar.onnx", ["outfit"] = "segformer_b2_clothes.onnx",
            ["scene"] = "places365-resnet50.onnx", ["art"] = "art-classifier.onnx",
        };
        using var analyzer = new ImageAnalyzer(
            _runner, [.. files.Keys, "blur"],
            (name, _) => Task.FromResult<IModel>(OnnxModel.Load(Path.Combine(folder, files[name]), OnnxModel.DirectMl, _warnings.Add)),
            _warnings.Add);
        var pending = new PendingMetadata();

        await analyzer.AnalyzeAsync(
            Picture("a.jpg", "-size", "640x480", "gradient:blue-white"), false,
            new MediaTags(new Dictionary<string, string>()), pending, _temp.Path, CancellationToken.None);

        Assert.Contains(pending.Keywords, k => k.StartsWith("pipeline:place:", StringComparison.Ordinal));
        Assert.DoesNotContain("NSFW", pending.Keywords);
        Assert.DoesNotContain(pending.Values.Keys, k => k.Contains("Regions", StringComparison.Ordinal));
    }
}
