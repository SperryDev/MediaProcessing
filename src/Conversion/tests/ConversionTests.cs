using MediaProcessing.Conversion;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class ConversionTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private MediaConverter Converter(IProcessRunner? runner = null) =>
        new(runner ?? _runner, _exiftool, new ConversionOptions());

    private string Make(string name, params string[] arguments)
    {
        var path = Path.Combine(_temp.Path, name);
        if (name.EndsWith(".heic", StringComparison.Ordinal))
        {
            // ImageMagick cannot write HEIC here. Tools go by content, so a JPEG under this name stands in.
            File.Move(Make(name + ".jpg", arguments), path);
            return path;
        }

        var tool = name.EndsWith(".mov", StringComparison.Ordinal) ? "ffmpeg" : "magick";
        var result = _runner.RunAsync(tool, [.. arguments, path], TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult();
        Assert.Equal(0, result.ExitCode);
        return path;
    }

    private string Video(string name = "clip.mov") => Make(name,
        "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-c:v", "libx264", "-crf", "0",
        "-pix_fmt", "yuv420p");

    private static Task<ConversionResult> Convert(MediaConverter converter, string source) =>
        converter.ConvertAsync(source, MediaTagsOf.Empty, CancellationToken.None);

    private static class MediaTagsOf
    {
        public static MediaTags Empty { get; } = new(new Dictionary<string, string>());
    }

    [Fact]
    public async Task A_video_becomes_mp4_with_its_date()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        var source = Video();
        _exiftool.Execute(["-overwrite_original", "-CreateDate=2021:06:15 10:20:30", source]);

        var result = await Convert(Converter(), source);

        Assert.Equal((ConversionOutcome.Converted, "clip.mp4"), (result.Outcome, Path.GetFileName(result.Delivered)));
        Assert.True(File.Exists(source));
        Assert.Contains("2021:06:15 10:20:30", new ExifToolMetadataReader(_exiftool).Read(result.Delivered).Find("CreateDate"));
    }

    [Theory]
    [InlineData("a.heic", "a.jpg")]
    [InlineData("a.bmp", "a.png")]
    public async Task Stills_change_format(string from, string to)
    {
        var source = Make(from, "-size", "32x32", "xc:red");

        var result = await Convert(Converter(), source);

        Assert.Equal((ConversionOutcome.Converted, to), (result.Outcome, Path.GetFileName(result.Delivered)));
    }

    [Fact]
    public async Task An_hdr_heic_is_not_re_encoded()
    {
        var source = Make("a.heic", "-size", "32x32", "xc:red");

        var result = await Converter().ConvertAsync(
            source, new MediaTags(new Dictionary<string, string> { ["X:HDRHeadroom"] = "1.5" }), CancellationToken.None);

        Assert.Equal((ConversionOutcome.Unchanged, source), (result.Outcome, result.Delivered));
    }

    [Fact]
    public async Task A_larger_re_encode_delivers_the_source()
    {
        // JPEG and PNG stills change format to JPEG XL, which is kept even when larger; WebP stays WebP.
        var source = Make("a.webp", "-size", "64x64", "plasma:", "-quality", "20");

        var result = await Convert(Converter(), source);

        Assert.Equal((ConversionOutcome.Skipped, source), (result.Outcome, result.Delivered));
        Assert.Single(Directory.GetFiles(_temp.Path));
    }

    /// <summary>Claims success and writes a bad file.</summary>
    private sealed class BrokenRunner(byte[] output) : IProcessRunner
    {
        private readonly ProcessRunner _real = new();

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            if (fileName == "ffmpeg" && arguments.Contains("-movflags"))
            {
                File.WriteAllBytes(arguments[^1], output);
                return Task.FromResult(new ToolResult(0, "", ""));
            }

            return _real.RunAsync(fileName, arguments, timeout, cancellation);
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(64)]
    public async Task Empty_or_truncated_output_is_rejected_and_the_source_delivered(int length)
    {
        var source = Video();
        var head = File.ReadAllBytes(source)[..length];

        var result = await Convert(Converter(new BrokenRunner(head)), source);

        Assert.Equal((ConversionOutcome.Failed, source), (result.Outcome, result.Delivered));
        Assert.Equal([source], Directory.GetFiles(_temp.Path));
    }

    [Fact]
    public async Task A_shorter_output_is_rejected()
    {
        var shortClip = Make("short.mov", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=0.2:r=10",
            "-pix_fmt", "yuv420p");
        var bytes = File.ReadAllBytes(shortClip);
        File.Delete(shortClip);
        var source = Make("long.mov", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=3:r=10", "-crf", "0",
            "-pix_fmt", "yuv420p");

        var result = await Convert(Converter(new BrokenRunner(bytes)), source);

        Assert.Equal(ConversionOutcome.Failed, result.Outcome);
    }

    [Fact]
    public async Task An_existing_output_name_is_not_overwritten()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        var source = Video();
        _temp.File("clip.mp4", "someone else");

        var result = await Convert(Converter(), source);

        Assert.Equal("clip_001.mp4", Path.GetFileName(result.Delivered));
        Assert.Equal("someone else", File.ReadAllText(Path.Combine(_temp.Path, "clip.mp4")));
    }

    private sealed class CountingRunner : IProcessRunner
    {
        private int _running;
        public int Most { get; private set; }

        public async Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            var encode = arguments.Contains("-movflags");
            if (encode)
            {
                var now = Interlocked.Increment(ref _running);
                lock (this) { Most = Math.Max(Most, now); }
                await Task.Delay(50, cancellation);
                Interlocked.Decrement(ref _running);
            }

            // Test encodes succeed, so the encoder under test is chosen; real conversions fail.
            return new ToolResult(arguments.Contains("lavfi") ? 0 : 1, "", "no");
        }
    }

    [Theory]
    [InlineData("h264_nvenc", 3)]
    [InlineData("libx264", 6)]
    public async Task Hardware_encoding_sessions_are_capped(string encoder, int most)
    {
        var runner = new CountingRunner();
        var converter = new MediaConverter(runner, _exiftool, new ConversionOptions(Encoders: [encoder], Parallel: 6));
        var sources = Enumerable.Range(0, 8).Select(i => _temp.File($"v{i}.mov")).ToList();

        var results = await converter.ConvertAllAsync(
            [.. sources.Select(s => (s, MediaTagsOf.Empty))], CancellationToken.None);

        Assert.Equal(most, runner.Most);
        Assert.All(results, r => Assert.Equal((ConversionOutcome.Failed, r.Source), (r.Outcome, r.Delivered)));
    }

    [Theory]
    [InlineData("a.jpg", "ThumbnailImage")]
    [InlineData("a.mov", "CoverArt")]
    public async Task A_thumbnail_is_embedded(string name, string tag)
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        var source = name.EndsWith(".mov", StringComparison.Ordinal) ? Video("a.mov") : Make(name, "-size", "800x600", "xc:blue");
        if (name.EndsWith(".mov", StringComparison.Ordinal))
        {
            source = (await Convert(Converter(), source)).Delivered;
        }

        Assert.True(await new Thumbnailer(_runner, _exiftool).EmbedAsync(source, CancellationToken.None));

        Assert.NotNull(new ExifToolMetadataReader(_exiftool).Read(source).Find(tag));
    }

    /// <summary>Records every command and fails it.</summary>
    private sealed class Refusing : IProcessRunner
    {
        private readonly Lock _gate = new();

        public List<(string Tool, List<string> Arguments)> Calls { get; } = [];

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            lock (_gate) { Calls.Add((fileName, [.. arguments])); }
            return Task.FromResult(new ToolResult(1, "", "refused"));
        }
    }

    [Theory]
    [InlineData("Display P3", true)]
    [InlineData("sRGB IEC61966-2.1", false)]
    public async Task A_Display_P3_picture_is_turned_into_sRGB(string profile, bool transformed)
    {
        var runner = new Refusing();
        var tags = new MediaTags(new Dictionary<string, string> { ["ProfileDescription"] = profile });

        await new MediaConverter(runner, _exiftool, new ConversionOptions { SrgbProfile = "srgb.icc" })
            .ConvertAsync(_temp.File("a.jpg", "x"), tags, CancellationToken.None);

        if (transformed)
        {
            var arguments = runner.Calls.Single(c => c.Tool == "magick").Arguments;
            Assert.Contains("srgb.icc", arguments);
        }
        else
        {
            // An sRGB JPEG needs no profile change, so it goes to cjxl rather than magick.
            Assert.DoesNotContain(runner.Calls, c => c.Tool == "magick");
            Assert.Single(runner.Calls, c => c.Tool == "cjxl");
        }
    }

    [Fact]
    public async Task A_camera_with_three_raw_files_gets_its_own_profile_and_an_edited_one_is_kept()
    {
        var folder = Path.Combine(_temp.Path, "profiles");
        Directory.CreateDirectory(folder);
        File.WriteAllText(Path.Combine(folder, "_generic.pp3"), "mine");
        var runner = new Refusing();
        var acme = new MediaTags(new Dictionary<string, string> { ["Make"] = "Acme", ["Model"] = "One X" });
        var other = new MediaTags(new Dictionary<string, string> { ["Make"] = "Other", ["Model"] = "Two" });

        using var converter = new MediaConverter(
            runner, _exiftool, new ConversionOptions { ProfileFolder = folder, RawTherapee = "rt" });
        await converter.ConvertAllAsync(
            [(_temp.File("1.nef", "x"), acme), (_temp.File("2.nef", "x"), acme), (_temp.File("3.nef", "x"), acme),
                (_temp.File("4.nef", "x"), other)],
            CancellationToken.None);

        var used = runner.Calls.Where(c => c.Tool == "rt")
            .ToDictionary(c => Path.GetFileName(c.Arguments[^1]), c => c.Arguments[c.Arguments.IndexOf("-p") + 1]);
        Assert.Equal(Path.Combine(folder, "Acme-One_X.pp3"), used["1.nef"]);
        Assert.Equal(Path.Combine(folder, "_generic.pp3"), used["4.nef"]);
        Assert.Contains("[RAW Bayer]", File.ReadAllText(used["1.nef"]), StringComparison.Ordinal);
        Assert.Equal("mine", File.ReadAllText(used["4.nef"]));
    }

    [Fact]
    public async Task Cameras_whose_names_normalise_alike_share_one_profile()
    {
        var folder = Path.Combine(_temp.Path, "profiles");
        var runner = new Refusing();
        var raw = new MediaTags(new Dictionary<string, string> { ["Make"] = "NIKON CORPORATION", ["Model"] = "NIKON CORPORATION Z6" });
        var tidy = new MediaTags(new Dictionary<string, string> { ["Make"] = "Nikon", ["Model"] = "Z6" });

        using var converter = new MediaConverter(
            runner, _exiftool, new ConversionOptions { ProfileFolder = folder, RawTherapee = "rt" });
        await converter.ConvertAllAsync(
            [(_temp.File("1.nef", "x"), raw), (_temp.File("2.nef", "x"), tidy), (_temp.File("3.nef", "x"), tidy)],
            CancellationToken.None);

        var used = runner.Calls.Where(c => c.Tool == "rt")
            .Select(c => c.Arguments[c.Arguments.IndexOf("-p") + 1]).Distinct().ToList();
        Assert.Equal([Path.Combine(folder, "Nikon-Z6.pp3")], used);
    }

    [Theory]
    [InlineData("cr2")]
    [InlineData("cr3")]
    [InlineData("nef")]
    [InlineData("arw")]
    [InlineData("raf")]
    [InlineData("orf")]
    [InlineData("rw2")]
    [InlineData("pef")]
    [InlineData("srw")]
    public async Task A_proprietary_raw_file_is_developed_into_a_dng_beside_it(string extension)
    {
        var runner = new Refusing();
        var source = _temp.File("shot." + extension, "x");

        await new MediaConverter(
            runner, _exiftool, new ConversionOptions { ProfileFolder = Path.Combine(_temp.Path, "profiles") })
            .ConvertAsync(source, MediaTagsOf.Empty, CancellationToken.None);

        var arguments = Assert.Single(runner.Calls).Arguments;
        Assert.Equal(Path.ChangeExtension(source, ".dng"), arguments[arguments.IndexOf("-o") + 1]);
    }

    [Fact]
    public async Task A_native_dng_is_left_alone()
    {
        var runner = new Refusing();

        var result = await new MediaConverter(runner, _exiftool, new ConversionOptions())
            .ConvertAsync(_temp.File("shot.dng", "x"), MediaTagsOf.Empty, CancellationToken.None);

        Assert.Equal(ConversionOutcome.Unchanged, result.Outcome);
        Assert.Empty(runner.Calls);
    }

    [Theory]
    [InlineData("a.jpg")]
    [InlineData("a.png")]
    public async Task Cjxl_encodes_jpeg_and_png_stills_at_quality_90_effort_7(string name)
    {
        var runner = new Refusing();

        await new MediaConverter(runner, _exiftool, new ConversionOptions())
            .ConvertAsync(_temp.File(name, "x"), MediaTagsOf.Empty, CancellationToken.None);

        var call = Assert.Single(runner.Calls, c => c.Tool == "cjxl");
        Assert.Contains("--quality 90 --effort 7", string.Join(' ', call.Arguments), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("a.heic")]
    [InlineData("a.bmp")]
    public async Task Cjxl_is_not_used_for_other_formats(string name)
    {
        var runner = new Refusing();

        await new MediaConverter(runner, _exiftool, new ConversionOptions())
            .ConvertAsync(_temp.File(name, "x"), MediaTagsOf.Empty, CancellationToken.None);

        Assert.DoesNotContain(runner.Calls, c => c.Tool == "cjxl");
        Assert.Contains(runner.Calls, c => c.Tool == "magick");
    }

    [Theory]
    [InlineData("a.png")]
    [InlineData("a.dng")]
    [InlineData("a.bmp")]
    public async Task A_type_without_previews_is_not_touched(string name)
    {
        var runner = new Refusing();

        Assert.True(await new Thumbnailer(runner, _exiftool).EmbedAsync(_temp.File(name, "x"), CancellationToken.None));

        Assert.Empty(runner.Calls);
    }

    [Fact]
    public async Task A_still_preview_is_only_ever_shrunk_and_is_in_sRGB()
    {
        var runner = new Refusing();

        await new Thumbnailer(runner, _exiftool, maxSize: 300, quality: 70)
            .EmbedAsync(_temp.File("a.jpg", "x"), CancellationToken.None);

        var arguments = string.Join(' ', Assert.Single(runner.Calls).Arguments);
        Assert.Contains("-thumbnail 300x300> -quality 70 -colorspace sRGB", arguments, StringComparison.Ordinal);
    }

    /// <summary>Writes the frame, then reports failure.</summary>
    private sealed class FailsAfterWriting(string frame) : IProcessRunner
    {
        public int Grabs { get; private set; }

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            if (fileName != "ffmpeg")
            {
                return Task.FromResult(new ToolResult(0, "10", ""));
            }

            Grabs++;
            File.Copy(frame, arguments[^1], overwrite: true);
            return Task.FromResult(new ToolResult(1, "", "complaint"));
        }
    }

    [Fact]
    public async Task A_frame_is_used_even_when_ffmpeg_reports_failure()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        var runner = new FailsAfterWriting(Make("frame.jpg", "-size", "64x64", "xc:green"));
        var source = (await Convert(Converter(), Video("a.mov"))).Delivered;

        Assert.True(await new Thumbnailer(runner, _exiftool).EmbedAsync(source, CancellationToken.None));

        Assert.Equal(1, runner.Grabs);
    }

    [Fact]
    public async Task A_video_keeps_its_artwork()
    {
        var source = Video();
        var art = Make("art.jpg", "-size", "32x32", "xc:red");
        _exiftool.Execute(["-overwrite_original", $"-ItemList:CoverArt<={art}", source]);
        Assert.NotNull(new ExifToolMetadataReader(_exiftool).Read(source).Find("CoverArt"));

        var result = await Convert(Converter(), source);

        Assert.NotNull(new ExifToolMetadataReader(_exiftool).Read(result.Delivered).Find("CoverArt"));
    }

    /// <summary>Probes a ten second clip and never writes a frame.</summary>
    private sealed class NoFrames : IProcessRunner
    {
        public List<string> Grabs { get; } = [];

        public Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            if (fileName == "ffmpeg")
            {
                Grabs.Add(string.Join(' ', arguments));
            }

            return Task.FromResult(new ToolResult(0, "10", ""));
        }
    }

    [Fact]
    public async Task A_frame_that_cannot_be_reached_is_tried_in_other_ways()
    {
        var runner = new NoFrames();

        Assert.False(await new Thumbnailer(runner, _exiftool).EmbedAsync(_temp.File("a.mp4", "x"), CancellationToken.None));

        // Seeking before the input, then after it, then with rebuilt timestamps, then the first frame.
        Assert.Contains(runner.Grabs, g => g.IndexOf("-ss", StringComparison.Ordinal) < g.IndexOf("-i ", StringComparison.Ordinal));
        Assert.Contains(runner.Grabs, g => g.IndexOf("-ss", StringComparison.Ordinal) > g.IndexOf("-i ", StringComparison.Ordinal));
        Assert.Contains(runner.Grabs, g => g.Contains("+genpts", StringComparison.Ordinal));
    }

    [Fact]
    public async Task The_frame_retry_order_is_fast_seek_then_post_input_seek_then_genpts()
    {
        var runner = new NoFrames();

        await new Thumbnailer(runner, _exiftool).EmbedAsync(_temp.File("a.mp4", "x"), CancellationToken.None);

        var first = runner.Grabs.Take(3).ToList();
        Assert.Equal(3, first.Count);
        Assert.True(first[0].IndexOf("-ss", StringComparison.Ordinal) < first[0].IndexOf("-i ", StringComparison.Ordinal));
        Assert.True(first[1].IndexOf("-i ", StringComparison.Ordinal) < first[1].IndexOf("-ss", StringComparison.Ordinal));
        Assert.DoesNotContain("+genpts", first[1], StringComparison.Ordinal);
        Assert.Contains("+genpts", first[2], StringComparison.Ordinal);
    }

    [Fact]
    public async Task A_broken_file_gets_no_thumbnail()
    {
        var empty = _temp.File("a.jpg", "");

        Assert.False(await new Thumbnailer(_runner, _exiftool).EmbedAsync(empty, CancellationToken.None));
    }
}
