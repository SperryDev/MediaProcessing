using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Analysis;

/// <summary>
/// Runs the chosen analyses on one file. An analysis whose model is missing is reported once and left out; it
/// never produces a made-up result.
/// </summary>
/// <param name="load">Loads a model by name; throws <see cref="ModelUnavailableException"/> when it cannot.</param>
public sealed class ImageAnalyzer(
    IProcessRunner runner, IReadOnlyList<string> enabled,
    Func<string, CancellationToken, Task<IModel>> load, Action<string> warn, AiThresholds? thresholds = null)
    : IImageAnalyzer, IDisposable
{
    private readonly AiThresholds _needed = thresholds ?? new();
    private const double SharpEnough = 60;
    private const double Hopeless = 15;
    private static readonly TimeSpan Limit = TimeSpan.FromMinutes(2);
    private static readonly string[] Previews = ["PreviewJXL", "PreviewImage", "JpgFromRaw"];
    private static readonly double[] FramePoints = [0.1, 0.5, 0.9];
    private static readonly string[] IntendedBlur =
        ["pipeline:quality:filter-effects", "pipeline:quality:intentional-blur"];
    private static readonly float[] Mean = [0.485f, 0.456f, 0.406f];
    private static readonly float[] Deviation = [0.229f, 0.224f, 0.225f];
    private static readonly float[] ClipMean = [0.48145466f, 0.4578275f, 0.40821073f];
    private static readonly float[] ClipDeviation = [0.26862954f, 0.26130258f, 0.27577711f];
    private static readonly Lazy<ArtPrompts> Prompts = new(ArtPrompts.Load);
    private readonly Dictionary<string, IModel?> _models = [];

    public async Task AnalyzeAsync(
        string path, bool isVideo, MediaTags tags, PendingMetadata pending, string workFolder,
        CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(tags);
        ArgumentNullException.ThrowIfNull(pending);
        try
        {
            await RunModelsAsync(path, isVideo, tags, pending, workFolder, cancellation).ConfigureAwait(false);
        }
        catch (Microsoft.ML.OnnxRuntime.OnnxRuntimeException ex)
        {
            throw new AnalysisFailedException(ex.Message, ex);
        }
    }

    private async Task RunModelsAsync(
        string path, bool isVideo, MediaTags tags, PendingMetadata pending, string workFolder,
        CancellationToken cancellation)
    {
        Directory.CreateDirectory(workFolder);
        if (isVideo)
        {
            if (await ModelAsync("nsfw", cancellation).ConfigureAwait(false) is { } detector)
            {
                var frames = await FramesAsync(path, workFolder, cancellation).ConfigureAwait(false);
                await NsfwAsync(detector, frames, pending, workFolder, cancellation).ConfigureAwait(false);
            }

            return;
        }

        var picture = await DecodableAsync(path, workFolder, cancellation).ConfigureAwait(false);
        var (width, height) = await SizeAsync(picture, cancellation).ConfigureAwait(false);
        var flagged = false;
        if (await ModelAsync("nsfw", cancellation).ConfigureAwait(false) is { } nsfw)
        {
            flagged = await NsfwAsync(nsfw, [picture], pending, workFolder, cancellation).ConfigureAwait(false);
        }

        var group = await SceneAsync(picture, pending, workFolder, cancellation).ConfigureAwait(false);

        IReadOnlyList<Region>? faces = null;
        if (await ModelAsync("face", cancellation).ConfigureAwait(false) is { } finder)
        {
            var input = await PixelsAsync(picture, Faces.Size, letterbox: true, workFolder, cancellation).ConfigureAwait(false);
            // YuNet takes blue first and values from 0 to 255.
            var outputs = finder.Run(Planes(input, i => i, swap: true), [1, 3, Faces.Size, Faces.Size]);
            faces = Faces.Decode(outputs, width, height);
            if (faces.Count > 0 && tags.Find("RegionInfo") is null && tags.Find("RegionName") is null
                && tags.Find("RegionAreaX") is null)
            {
                pending.Set("XMP-mwg-rs:Regions", Faces.Metadata(faces, width, height));
            }
        }

        var art = await ArtAsync(picture, group, tags, pending, workFolder, cancellation).ConfigureAwait(false);

        if (!flagged && !art
            && await ModelAsync("outfit", cancellation).ConfigureAwait(false) is { } clothes)
        {
            var input = await PixelsAsync(picture, 512, letterbox: false, workFolder, cancellation).ConfigureAwait(false);
            var output = clothes.Run(Unit(input), [1, 3, 512, 512])[0];
            var (score, flags) = Outfits.Classify(
                output, height > width, faces is { Count: > 0 } ? faces[0].Y : null, System.IO.Path.GetFileName(path));
            if (score >= _needed.Outfit)
            {
                pending.AddKeyword("outfit");
                pending.AddKeyword("ootd");
                foreach (var flag in flags)
                {
                    pending.AddKeyword("outfit:" + flag);
                }
            }
        }

        var keywords = (tags.Find("Keywords") ?? tags.Find("Subject") ?? "").Split("; ");
        if (enabled.Contains("blur") && !keywords.Any(k => IntendedBlur.Contains(k)))
        {
            await BlurAsync(picture, pending, cancellation).ConfigureAwait(false);
        }
    }

    public void Dispose()
    {
        foreach (var model in _models.Values)
        {
            model?.Dispose();
        }
    }

    private async Task<IModel?> ModelAsync(string name, CancellationToken cancellation)
    {
        if (!enabled.Contains(name))
        {
            return null;
        }

        if (!_models.TryGetValue(name, out var model))
        {
            try
            {
                model = await load(name, cancellation).ConfigureAwait(false);
            }
            catch (ModelUnavailableException ex)
            {
                warn($"The {name} analysis is skipped. {ex.Message}");
            }

            _models[name] = model;
        }

        return model;
    }

    private async Task<bool> NsfwAsync(
        IModel model, IReadOnlyList<string> pictures, PendingMetadata pending, string work, CancellationToken cancellation)
    {
        var scores = new Dictionary<string, float>();
        foreach (var picture in pictures)
        {
            var input = await PixelsAsync(picture, 320, letterbox: true, work, cancellation).ConfigureAwait(false);
            var output = model.Run(Planes(input, v => v / 255f, swap: false), [1, 3, 320, 320])[0];
            foreach (var (label, score) in Nsfw.Scores(output))
            {
                scores[label] = Math.Max(score, scores.GetValueOrDefault(label));
            }
        }

        var (scene, labels) = Nsfw.Classify(scores, _needed);
        foreach (var keyword in Nsfw.Keywords(scene, labels))
        {
            pending.AddKeyword(keyword);
        }

        return scene != "safe";
    }

    private async Task<string?> SceneAsync(string path, PendingMetadata pending, string work, CancellationToken cancellation)
    {
        if (await ModelAsync("scene", cancellation).ConfigureAwait(false) is not { } model)
        {
            return null;
        }

        var input = await PixelsAsync(path, 224, letterbox: false, work, cancellation).ConfigureAwait(false);
        var (group, places) = Scenes.Classify(model.Run(Planes(input, v => v, swap: false), [1, 3, 224, 224])[0].Data);
        pending.AddKeyword("pipeline:place:" + group);
        foreach (var place in places)
        {
            pending.AddKeyword("scene:" + place);
        }

        return group;
    }

    private async Task<bool> ArtAsync(
        string path, string? group, MediaTags tags, PendingMetadata pending, string work, CancellationToken cancellation)
    {
        // A photograph taken outdoors is not looked at as art.
        if ((group is not null && !Scenes.AllowsArt(group))
            || await ModelAsync("art", cancellation).ConfigureAwait(false) is not { } model)
        {
            return false;
        }

        var input = await PixelsAsync(path, 224, letterbox: false, work, cancellation).ConfigureAwait(false);
        var score = Prompts.Value.ArtProbability(model.Run(ClipNormalized(input), [1, 3, 224, 224])[0].Data);
        if (score < (float)_needed.ArtBorderline)
        {
            return false;
        }

        if (score < (float)_needed.Art)
        {
            pending.AddKeyword("art:borderline");
            return false;
        }

        pending.AddKeyword("art");
        if (tags.Find("Description") is null)
        {
            var text = $"Classified as art (confidence: {score.ToString("0.00", CultureInfo.InvariantCulture)}).";
            pending.Set("XMP:Description", text);
            pending.Set("IPTC:Caption-Abstract", text);
        }

        return true;
    }

    private async Task BlurAsync(string path, PendingMetadata pending, CancellationToken cancellation)
    {
        var output = await RunAsync(
            "magick", [path + "[0]", "-colorspace", "Gray", "-define", "convolve:scale=1", "-morphology", "Convolve",
                "Laplacian:0", "-format", "%[fx:standard_deviation^2*255*255]", "info:"], cancellation).ConfigureAwait(false);
        var variance = double.Parse(output, CultureInfo.InvariantCulture);
        if (variance < SharpEnough)
        {
            // Between the two limits a picture may be soft on purpose, so it is not condemned.
            pending.AddKeyword(variance < Hopeless ? "pipeline:quality:unrecoverable-blur" : "pipeline:quality:uncertain-blur");
        }
    }

    // Three frames from the body of the video; the first one is often a black or title frame.
    private async Task<IReadOnlyList<string>> FramesAsync(string video, string work, CancellationToken cancellation)
    {
        var text = await RunAsync(
            "ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", video], cancellation)
            .ConfigureAwait(false);
        var seconds = double.TryParse(text, CultureInfo.InvariantCulture, out var d) ? d : 0;
        var frames = new List<string>();
        foreach (var (share, index) in FramePoints.Select((s, i) => (s, i)))
        {
            var frame = System.IO.Path.Combine(work, $"frame{index}.png");
            File.Delete(frame);
            await RunAsync(
                "ffmpeg", ["-v", "error", "-ss", (seconds * share).ToString("0.###", CultureInfo.InvariantCulture),
                    "-i", video, "-frames:v", "1", "-y", frame], cancellation).ConfigureAwait(false);
            if (File.Exists(frame))
            {
                frames.Add(frame);
            }
        }

        return frames.Count > 0 ? frames : throw new ToolFailedException($"No frame could be read from '{video}'.");
    }

    // A raw file ImageMagick cannot decode, such as DNG with JPEG XL, is looked at through its own JPEG preview.
    private async Task<string> DecodableAsync(string path, string work, CancellationToken cancellation)
    {
        if (!System.IO.Path.GetExtension(path).Equals(".dng", StringComparison.OrdinalIgnoreCase)
            || (await runner.RunAsync("magick", [path + "[0]", "null:"], Limit, cancellation).ConfigureAwait(false)).ExitCode == 0)
        {
            return path;
        }

        // ExifTool does not hand these blocks over as tags, so they are cut out by the offsets it reports.
        // Phones store a JPEG here even under the name PreviewJXL.
        var json = await RunAsync(
            "exiftool", ["-j", "-m", "-n", .. Previews.SelectMany(p => new[] { $"-{p}Start", $"-{p}Length" }), path],
            cancellation).ConfigureAwait(false);
        using var document = JsonDocument.Parse(json);
        var tags = document.RootElement[0];
        var length = new FileInfo(path).Length;
        long Number(string name) =>
            tags.TryGetProperty(name, out var value) && value.TryGetInt64(out var number) ? number : 0;
        var (start, size) = Previews.Select(p => (Start: Number(p + "Start"), Size: Number(p + "Length")))
            .Where(p => p.Start > 0 && p.Size > 0 && p.Size <= int.MaxValue && p.Start + p.Size <= length)
            .OrderByDescending(p => p.Size).FirstOrDefault();
        if (size == 0)
        {
            return path;
        }

        var bytes = new byte[size];
        using (var file = File.OpenRead(path))
        {
            file.Position = start;
            await file.ReadExactlyAsync(bytes, cancellation).ConfigureAwait(false);
        }

        var preview = System.IO.Path.Combine(work, "preview.jpg");
        await File.WriteAllBytesAsync(preview, bytes, cancellation).ConfigureAwait(false);
        return preview;
    }

    private async Task<(int Width, int Height)> SizeAsync(string path, CancellationToken cancellation)
    {
        var parts = (await RunAsync("magick", [path + "[0]", "-auto-orient", "-format", "%w %h", "info:"], cancellation)
            .ConfigureAwait(false)).Split(' ');
        return (int.Parse(parts[0], CultureInfo.InvariantCulture), int.Parse(parts[1], CultureInfo.InvariantCulture));
    }

    // Upright red, green and blue bytes of the picture at size x size: stretched, or fitted into the top left.
    private async Task<byte[]> PixelsAsync(string path, int size, bool letterbox, string work, CancellationToken cancellation)
    {
        var raw = System.IO.Path.Combine(work, "pixels.rgb");
        var box = $"{size}x{size}";
        string[] fit = letterbox
            ? ["-resize", box, "-background", "black", "-gravity", "northwest", "-extent", box]
            : ["-resize", box + "!"];
        await RunAsync(
            "magick", [path + "[0]", "-auto-orient", "-alpha", "remove", "-colorspace", "sRGB", .. fit, "-depth", "8", "rgb:" + raw],
            cancellation).ConfigureAwait(false);
        var bytes = await File.ReadAllBytesAsync(raw, cancellation).ConfigureAwait(false);
        return bytes.Length == size * size * 3 ? bytes : throw new ToolFailedException($"'{path}' could not be read as pixels.");
    }

    private static float[] Planes(byte[] rgb, Func<float, float> scale, bool swap)
    {
        var count = rgb.Length / 3;
        var data = new float[rgb.Length];
        for (var i = 0; i < count; i++)
        {
            for (var c = 0; c < 3; c++)
            {
                data[((swap ? 2 - c : c) * count) + i] = scale(rgb[(3 * i) + c]);
            }
        }

        return data;
    }

    private static float[] Normalized(byte[] rgb) => Normalized(rgb, Mean, Deviation);

    /// <summary>Plain 0-1 scaling, no mean or deviation (the outfit model, rule a30).</summary>
    private static float[] Unit(byte[] rgb) => Planes(rgb, v => v / 255f, swap: false);

    private static float[] ClipNormalized(byte[] rgb) => Normalized(rgb, ClipMean, ClipDeviation);

    private static float[] Normalized(byte[] rgb, float[] mean, float[] deviation)
    {
        var data = Planes(rgb, v => v / 255f, swap: false);
        var count = rgb.Length / 3;
        for (var i = 0; i < data.Length; i++)
        {
            data[i] = (data[i] - mean[i / count]) / deviation[i / count];
        }

        return data;
    }

    private async Task<string> RunAsync(string tool, string[] arguments, CancellationToken cancellation)
    {
        var result = await runner.RunAsync(tool, arguments, Limit, cancellation).ConfigureAwait(false);
        return result.ExitCode == 0
            ? result.Output.Trim()
            : throw new ToolFailedException($"{tool} failed: {result.Errors.Trim()}");
    }
}
