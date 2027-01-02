using MediaProcessing.Controller;
using System.Net;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Rename;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class PipelineTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();
    private readonly List<string> _steps = [];

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private string Source => Path.Combine(_temp.Path, "source");
    private string Dest => Path.Combine(_temp.Path, "dest");

    [Fact]
    public async Task A_cancelled_run_writes_no_errors_file()
    {
        Picture("IMG_1.jpg", "2021:06:16 10:00:00");
        using var cancel = new CancellationTokenSource();
        var pipeline = Pipeline(scan: (_, _) =>
        {
            cancel.Cancel();
            return Task.FromResult(true);
        });

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => pipeline.RunAsync(Options(), cancel.Token));

        var folder = Path.Combine(Dest, ".mediaprocessing");
        Assert.True(!Directory.Exists(folder) || Directory.GetFiles(folder, "errors-*.json").Length == 0);
    }

    // A fault after a file is moved into the library and before its step is marked done must not deliver it twice.
    [Fact]
    public async Task A_fault_after_a_move_does_not_deliver_the_file_twice_on_rerun()
    {
        Picture("IMG_2.jpg", "2021:06:16 10:00:00");
        var faulted = false;
        var crashing = Pipeline(onStep: step =>
        {
            if (step == "layout" && !faulted)
            {
                faulted = true;
                throw new IOException("simulated crash after the move");
            }
        });
        await crashing.RunAsync(Options(), CancellationToken.None);
        Assert.True(faulted);

        await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Single(Delivered());
    }

    private GalleryPipeline Pipeline(
        Func<string, CancellationToken, Task<bool>>? scan = null, Action<string>? onStep = null,
        OutputLayout layout = OutputLayout.None, MediaProcessing.Core.Contracts.IImageAnalyzer? analyzer = null,
        bool? answer = null, bool removeZipsUnattended = false, Settings? settings = null) =>
        new(new PipelineServices(
            _runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), scan ?? ((_, _) => Task.FromResult(true)))
        {
            AskAboutZips = (_, _) => answer,
            Analyzer = analyzer,
            Importers = ExportImporters.All(),
            CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
            CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
            OnStep = step =>
            {
                _steps.Add(step);
                onStep?.Invoke(step);
            },
        }, (settings ?? Settings.Default) with
        {
            TempRoot = settings is null ? Path.Combine(_temp.Path, "tmp") : settings.TempRoot,
            OutputLayout = layout,
            RemoveZipsUnattended = removeZipsUnattended,
        });

    private RunOptions Options(StepKind? step = null, OriginalsPolicy? originals = null, bool dryRun = false) =>
        new(Source, Dest, PipelineKind.Gallery, step, null, null, originals, Perf: false, dryRun);

    private void Tool(string tool, params string[] arguments) =>
        Assert.Equal(0, _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult().ExitCode);

    private string Picture(string name, string date = "2021:06:15 10:00:00")
    {
        var path = Path.Combine(Source, name);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Tool("magick", "-size", "96x96", "plasma:fractal", path);
        if (date.Length > 0)
        {
            _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=" + date, path]);
        }

        return path;
    }

    private string Clip(string name, string pattern = "testsrc")
    {
        var path = Path.Combine(Source, name);
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", pattern + "=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", path);
        return path;
    }

    private string[] Delivered(string folder = "library")
    {
        var path = Path.Combine(Dest, folder);
        return Directory.Exists(path)
            ? [.. Directory.GetFiles(path).Select(f => Path.GetFileName(f)!).Order(StringComparer.Ordinal)]
            : [];
    }

    private Dictionary<string, (string Content, DateTime Written)> SourceState() =>
        Directory.GetFiles(Source, "*", SearchOption.AllDirectories).ToDictionary(
            f => f, f => (System.Convert.ToHexString(File.ReadAllBytes(f)), File.GetLastWriteTimeUtc(f)));

    [Fact]
    public async Task A_gallery_run_delivers_renames_dates_and_removes_originals()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        Picture("a.jpg");
        Picture("IMG_1.jpg", "2021:06:16 10:00:00");
        Clip("IMG_1.mov");
        Clip("clip.mov", "testsrc2");
        _temp.File(@"source\notes.txt", "keep");
        _temp.File(@"source\broken.jpg", "not a picture");

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Equal("", string.Join(" | ", summary.Errors.Select(e => $"{e.Step} {Path.GetFileName(e.Item)}: {e.Message}")));
        Assert.Equal((4, 1), (summary.Delivered, summary.Corrupt));
        var names = Delivered();
        Assert.Contains("IMG_2021-06-15_001.JXL", names);
        Assert.Equal(2, names.Count(n => n.StartsWith("LIVE_2021-06-16_01.", StringComparison.Ordinal)));
        Assert.Contains(names, n => n.StartsWith("VID_", StringComparison.Ordinal) && n.EndsWith(".MP4", StringComparison.Ordinal));
        Assert.Equal(["broken.jpg"], Delivered("Corrupt"));
        Assert.Equal(["broken.jpg", "notes.txt"], Directory.GetFiles(Source).Select(Path.GetFileName).Order());
        Assert.Equal(2021, File.GetLastWriteTime(Path.Combine(Dest, "library", "IMG_2021-06-15_001.JXL")).Year);
        Assert.Empty(Directory.GetFileSystemEntries(Path.Combine(_temp.Path, "tmp")));
    }

    [Fact]
    public async Task A_live_photo_video_is_converted_and_keeps_its_still_name()
    {
        if (Environment.GetEnvironmentVariable("CI") == "true") Assert.Skip("Needs ffmpeg and ImageMagick from an install; skipped on CI.");
        Picture("IMG_1.jpg", "2021:06:16 10:00:00");
        Clip("IMG_1.mov");

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Equal("", string.Join(" | ", summary.Errors.Select(e => $"{e.Step} {Path.GetFileName(e.Item)}: {e.Message}")));
        Assert.Equal(["LIVE_2021-06-16_01.JXL", "LIVE_2021-06-16_01.MP4"],
            Delivered().Where(n => n.StartsWith("LIVE_", StringComparison.Ordinal)).Order());
    }

    [Fact]
    public async Task Steps_run_in_order_and_no_source_is_written()
    {
        Picture("a.jpg");
        Clip("clip.mov", "testsrc2");
        var before = SourceState();

        await Pipeline().RunAsync(Options(originals: OriginalsPolicy.Keep), CancellationToken.None);

        Assert.Equal(before, SourceState());
        string[] expected =
            ["copy", "scan", "extensions", "integrity", "dedup", "repair", "rename", "enrich", "backfill", "write", "thumbnail",
                "convert", "deliver", "dates", "layout", "remove"];
        Assert.Equal(expected, _steps.Distinct());
    }

    [Fact]
    public async Task Repair_writes_baseline_dates_rights_and_signed_coordinates_as_references()
    {
        var source = Picture("a.jpg");
        _exiftool.Execute(["-overwrite_original", "-XMP:GPSLatitude=-33.5", "-XMP:GPSLongitude=-70.5", source]);

        await Pipeline().RunAsync(Options(StepKind.Repair), CancellationToken.None);

        var tags = new MediaProcessing.Core.Services.Metadata.ExifToolMetadataReader(_exiftool).Read(Path.Combine(Dest, "library", Delivered().Single()));
        Assert.StartsWith("2021:06:15 10:00:00", tags.All.GetValueOrDefault("XMP-xmp:CreateDate"));
        Assert.Equal(("S", "W"), (tags.All.GetValueOrDefault("GPS:GPSLatitudeRef"), tags.All.GetValueOrDefault("GPS:GPSLongitudeRef")));
        Assert.Equal("Private - All rights reserved", tags.Find("UsageTerms"));
    }

    [Fact]
    public async Task The_xmp_sidecar_takes_the_first_description()
    {
        var source = Picture("a.jpg");
        _exiftool.Execute(["-overwrite_original", "-EXIF:ImageDescription=A day out", source]);

        await Pipeline(layout: OutputLayout.Flat).RunAsync(Options(), CancellationToken.None);

        var sidecar = Directory.GetFiles(Path.Combine(Dest, "library"), "*.xmp").Single();
        Assert.Contains("<dc:description>", File.ReadAllText(sidecar));
    }

    private sealed class Condemns : MediaProcessing.Core.Contracts.IImageAnalyzer
    {
        public Task AnalyzeAsync(
            string path, bool isVideo, MediaProcessing.Core.Services.Metadata.MediaTags tags,
            MediaProcessing.Core.Services.Metadata.PendingMetadata pending, string workFolder,
            CancellationToken cancellation)
        {
            pending.AddKeyword("pipeline:quality:unrecoverable-blur");
            return Task.CompletedTask;
        }
    }

    [Fact]
    public async Task A_hopelessly_blurred_picture_is_delivered_to_rejects_and_reported()
    {
        Picture("a.jpg");

        await Pipeline(analyzer: new Condemns()).RunAsync(Options(), CancellationToken.None);

        Assert.Empty(Delivered());
        Assert.Single(Delivered(Path.Combine("library", "Rejects")));
        var report = Directory.GetFiles(Path.Combine(Dest, ".mediaprocessing"), "blur-rejects-*.md").Single();
        Assert.Contains("Rejects", File.ReadAllText(report));
    }

    [Theory]
    [InlineData(StepKind.Repair)]
    [InlineData(StepKind.Rename)]
    [InlineData(StepKind.Convert)]
    [InlineData(StepKind.Enrich)]
    [InlineData(StepKind.Sync)]
    [InlineData(StepKind.Thumbnail)]
    [InlineData(StepKind.Integrity)]
    [InlineData(StepKind.Screenshots)]
    public async Task Each_single_step_delivers_and_keeps_the_original(StepKind step)
    {
        var source = Picture("a.jpg");

        var summary = await Pipeline().RunAsync(Options(step), CancellationToken.None);

        Assert.Empty(summary.Errors);
        Assert.Equal(1, summary.Delivered);
        Assert.True(File.Exists(source));
    }

    [Fact]
    public async Task A_second_run_changes_nothing_and_a_cancelled_run_resumes()
    {
        Picture("a.jpg");
        Picture("b.jpg", "2021:06:17 10:00:00");
        using var cancel = new CancellationTokenSource();
        var keep = Options(originals: OriginalsPolicy.Keep);

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => Pipeline(onStep: step =>
        {
            if (step == "write") { cancel.Cancel(); }
        }).RunAsync(keep, cancel.Token));
        Assert.Empty(Delivered());

        var resumed = await Pipeline().RunAsync(keep, CancellationToken.None);
        var again = await Pipeline().RunAsync(keep, CancellationToken.None);

        Assert.Equal((2, 0, 0), (resumed.Delivered, again.Delivered, again.Duplicates));
        Assert.Equal(2, Delivered().Length);
    }

    [Fact]
    public async Task A_threat_stops_the_run_with_nothing_delivered_or_removed()
    {
        var source = Picture("a.jpg");

        await Assert.ThrowsAsync<FatalRunException>(
            () => Pipeline(scan: (_, _) => Task.FromResult(false)).RunAsync(Options(), CancellationToken.None));

        Assert.True(File.Exists(source));
        Assert.Empty(Delivered());
    }

    [Fact]
    public async Task Duplicates_are_set_aside_and_their_sources_kept()
    {
        var first = Picture("a.jpg");
        var copy = Path.Combine(Source, "copy.jpg");
        File.Copy(first, copy);

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Equal((1, 1), (summary.Delivered, summary.Duplicates));
        Assert.Single(Directory.GetFiles(Source));
        Assert.Single(Delivered("Duplicates"));
    }

    [Fact]
    public async Task A_duplicate_is_recorded_in_duplicates_jsonl_so_it_can_be_restored()
    {
        var first = Picture("a.jpg");
        File.Copy(first, Path.Combine(Source, "copy.jpg"));

        await Pipeline().RunAsync(Options(), CancellationToken.None);

        var journal = Path.Combine(Dest, ".mediaprocessing", "duplicates.jsonl");
        // Characterises the current journal: every entry names the duplicates folder. The count is two today (see open-items).
        var lines = File.ReadAllLines(journal);
        Assert.NotEmpty(lines);
        Assert.All(lines, line => Assert.Contains("Duplicates", line, StringComparison.Ordinal));
    }

    [Fact]
    public async Task A_failed_run_removes_its_staging_folder()
    {
        Picture("a.jpg");

        await Assert.ThrowsAsync<FatalRunException>(
            () => Pipeline(scan: (_, _) => Task.FromResult(false)).RunAsync(Options(), CancellationToken.None));

        Assert.Empty(Directory.GetFileSystemEntries(Path.Combine(_temp.Path, "tmp")));
    }

    [Fact]
    public async Task A_rotated_copy_from_the_same_camera_is_delivered_and_listed_as_a_rotation()
    {
        Directory.CreateDirectory(Source);
        var original = Path.Combine(Source, "a.jpg");
        Tool("magick", "-size", "192x96", "plasma:fractal", original);
        _exiftool.Execute(["-overwrite_original", "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:00:00", original]);
        var turned = Path.Combine(Source, "turned.jpg");
        Tool("magick", original, "-rotate", "90", turned);
        _exiftool.Execute(["-overwrite_original", "-Make=Acme", "-Model=One", "-DateTimeOriginal=2021:06:15 10:05:00", turned]);

        var summary = await Pipeline().RunAsync(Options(originals: OriginalsPolicy.Keep), CancellationToken.None);

        Assert.Empty(summary.Errors);
        Assert.Equal((2, 0), (summary.Delivered, summary.Duplicates));
        var report = Assert.Single(Directory.GetFiles(Path.Combine(Dest, ".mediaprocessing"), "related-*.md"));
        Assert.Contains("- rotation:", File.ReadAllText(report), StringComparison.Ordinal);
    }

    [Fact]
    public async Task A_cropped_copy_is_delivered_and_listed_as_a_crop()
    {
        var original = Picture("a.jpg");
        var cropped = Path.Combine(Source, "cropped.jpg");
        Tool("magick", original, "-gravity", "center", "-crop", "92%x100%+0+0", "+repage", cropped);

        var summary = await Pipeline().RunAsync(Options(originals: OriginalsPolicy.Keep), CancellationToken.None);

        Assert.Empty(summary.Errors);
        Assert.Equal((2, 0), (summary.Delivered, summary.Duplicates));
        var report = Assert.Single(Directory.GetFiles(Path.Combine(Dest, ".mediaprocessing"), "related-*.md"));
        Assert.Contains("- crop:", File.ReadAllText(report), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Restore_puts_a_set_aside_duplicate_back_into_the_library()
    {
        var first = Picture("a.jpg");
        File.Copy(first, Path.Combine(Source, "copy.jpg"));
        await Pipeline().RunAsync(Options(), CancellationToken.None);
        Assert.Single(Delivered("Duplicates"));

        var result = new RenameJournal(Path.Combine(Dest, ".mediaprocessing", "duplicates.jsonl")).Undo();

        Assert.Empty(result.Refused);
        Assert.Equal(1, result.Restored);
        Assert.Empty(Delivered("Duplicates"));
        Assert.Equal(2, Delivered().Length);
    }

    [Fact]
    public async Task A_duplicate_live_photo_moves_its_video_with_its_still()
    {
        var keep = Options(originals: OriginalsPolicy.Keep);
        var still = Picture("IMG_1.jpg", "2021:06:16 10:00:00");
        Clip("IMG_1.mov");
        await Pipeline().RunAsync(keep, CancellationToken.None);

        File.Copy(still, Path.Combine(Source, "IMG_2.jpg"));
        Clip("IMG_2.mov", "testsrc2");
        var summary = await Pipeline().RunAsync(keep, CancellationToken.None);

        // The video counts as a duplicate too, because it is moved on its own.
        Assert.Equal(2, summary.Duplicates);
        Assert.Equal(2, Delivered("Duplicates").Length);
    }

    [Fact]
    public async Task A_step_run_repeated_delivers_nothing_the_second_time()
    {
        Picture("a.jpg");
        var keep = Options(StepKind.Repair, OriginalsPolicy.Keep);

        var first = await Pipeline().RunAsync(keep, CancellationToken.None);
        var again = await Pipeline().RunAsync(keep, CancellationToken.None);

        Assert.Equal((1, 0), (first.Delivered, again.Delivered));
    }

    [Fact]
    public async Task Zips_are_moved_aside_when_the_policy_is_move_aside()
    {
        var picture = Picture("a.jpg");
        using (var zip = System.IO.Compression.ZipFile.Open(Path.Combine(Source, "trip.zip"), System.IO.Compression.ZipArchiveMode.Create))
        {
            System.IO.Compression.ZipFileExtensions.CreateEntryFromFile(zip, picture, "trip.jpg");
        }

        File.Delete(picture);
        var summary = await Pipeline(answer: true).RunAsync(Options(originals: OriginalsPolicy.MoveAside), CancellationToken.None);

        Assert.Empty(summary.Errors);
        Assert.False(File.Exists(Path.Combine(Source, "trip.zip")));
        Assert.True(File.Exists(Path.Combine(Dest, "originals", "trip.zip")));
    }

    [Fact]
    public async Task A_run_with_a_broken_archive_writes_the_errors_file()
    {
        Picture("a.jpg");
        _temp.File(@"source\bad.zip", "not a zip");

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Contains(summary.Errors, e => e.Step == "unzip");
        var report = Assert.Single(Directory.GetFiles(Path.Combine(Dest, ".mediaprocessing"), "errors-*.json"));
        Assert.Contains("unzip", File.ReadAllText(report), StringComparison.Ordinal);
    }

    [Fact]
    public async Task Each_archive_becomes_a_gallery_and_is_removed_when_fully_delivered()
    {
        var picture = Picture("a.jpg");
        var zips = new[] { "trip", "work" };
        foreach (var name in zips)
        {
            using var zip = System.IO.Compression.ZipFile.Open(
                Path.Combine(Source, name + ".zip"), System.IO.Compression.ZipArchiveMode.Create);
            System.IO.Compression.ZipFileExtensions.CreateEntryFromFile(zip, picture, name + ".jpg");
        }

        File.Delete(picture);

        var summary = await Pipeline(answer: true).RunAsync(Options(), CancellationToken.None);

        Assert.Empty(summary.Errors);
        Assert.Single(Delivered(@"galleries\trip"));
        // The same picture in the second archive is a duplicate, so that archive is not fully delivered and stays.
        Assert.Equal((1, 1), (summary.Delivered, summary.Duplicates));
        Assert.Equal(["work.zip"], Directory.GetFiles(Source).Select(Path.GetFileName));
    }

    [Fact]
    public async Task An_edit_and_its_original_are_named_as_such()
    {
        var original = Picture("a.jpg");
        var edit = Path.Combine(Source, "b.jpg");
        var made = await _runner.RunAsync(
            "magick", [original, "-modulate", "103", edit], TimeSpan.FromMinutes(1), CancellationToken.None);
        Assert.Equal(0, made.ExitCode);
        _exiftool.Execute(["-overwrite_original", "-Software=Adobe Photoshop", edit]);

        await Pipeline().RunAsync(Options(), CancellationToken.None);

        var names = Delivered().Select(f => Path.GetFileNameWithoutExtension(f)).Order().ToList();
        Assert.Equal(2, names.Count);
        Assert.Single(names, n => n.EndsWith("-original", StringComparison.Ordinal));
        Assert.Single(names, n => n.EndsWith("-edit", StringComparison.Ordinal));
    }

    [Fact]
    public async Task A_broken_archive_is_reported_and_the_next_one_is_still_processed()
    {
        var picture = Picture("a.jpg");
        using (var zip = System.IO.Compression.ZipFile.Open(
            Path.Combine(Source, "b.zip"), System.IO.Compression.ZipArchiveMode.Create))
        {
            System.IO.Compression.ZipFileExtensions.CreateEntryFromFile(zip, picture, "a.jpg");
        }

        File.Delete(picture);
        File.WriteAllText(Path.Combine(Source, "a.zip"), "not a zip");

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.NotEmpty(summary.Errors);
        Assert.Equal(1, summary.Delivered);
    }

    [Fact]
    public async Task An_empty_source_counts_nothing()
    {
        Directory.CreateDirectory(Source);

        var summary = await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Equal((0, 0, 0), (summary.Delivered, summary.Duplicates, summary.Corrupt));
        Assert.Empty(summary.Errors);
    }

    [Fact]
    public async Task A_corrupt_file_gets_no_sidecar()
    {
        Picture("a.jpg");
        File.WriteAllText(Path.Combine(Source, "broken.jpg"), "junk");

        await Pipeline(layout: OutputLayout.Flat).RunAsync(Options(), CancellationToken.None);

        Assert.Single(Directory.GetFiles(Dest, "*.xmp", SearchOption.AllDirectories));
    }

    [Fact]
    public async Task Sync_dates_covers_every_picture_under_the_folder()
    {
        var picture = Picture("a.jpg");
        var deep = Path.Combine(Dest, "library", "old", "b.jpg");
        Directory.CreateDirectory(Path.GetDirectoryName(deep)!);
        File.Move(picture, deep);
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=2019:03:02 08:00:00", "-OffsetTimeOriginal=+00:00", deep]);

        await new PipelineHandler(new StringWriter(), new StringWriter(), CancellationToken.None).SyncDates(Dest);

        Assert.Equal(new DateTime(2019, 3, 2, 8, 0, 0, DateTimeKind.Utc), File.GetLastWriteTimeUtc(deep));
    }

    [Theory]
    [InlineData(null, false, true)]
    [InlineData(null, true, false)]
    [InlineData(false, true, true)]
    [InlineData(true, false, false)]
    public async Task A_delivered_zip_is_removed_only_when_allowed(bool? answer, bool unattended, bool kept)
    {
        var picture = Picture("a.jpg");
        var zip = Path.Combine(Source, "trip.zip");
        using (var archive = System.IO.Compression.ZipFile.Open(zip, System.IO.Compression.ZipArchiveMode.Create))
        {
            System.IO.Compression.ZipFileExtensions.CreateEntryFromFile(archive, picture, "a.jpg");
        }

        File.Delete(picture);

        await Pipeline(answer: answer, removeZipsUnattended: unattended).RunAsync(Options(), CancellationToken.None);

        Assert.Equal(kept, File.Exists(zip));
    }

    [Theory]
    [InlineData("y", true)]
    [InlineData("Yes", true)]
    [InlineData("", false)]
    [InlineData(null, false)]
    public void Only_a_yes_removes_zips(string? reply, bool expected)
    {
        var output = new StringWriter();

        var answer = PipelineHandler.Confirm(
            new StringReader(reply is null ? "" : reply + "\n"), output, ["trip.zip"], OriginalsPolicy.DeleteAfterVerify);

        Assert.Equal(expected, answer);
        Assert.Contains("trip.zip", output.ToString(), StringComparison.Ordinal);
    }

    [Theory]
    [InlineData(OutputLayout.PhotoPrism, true, false)]
    [InlineData(OutputLayout.Flat, true, false)]
    [InlineData(OutputLayout.Lightroom, true, true)]
    [InlineData(OutputLayout.GooglePhotos, false, true)]
    [InlineData(OutputLayout.MicrosoftPhotos, false, false)]
    [InlineData(OutputLayout.ByMode, false, false)]
    [InlineData(OutputLayout.None, false, false)]
    public async Task Each_layout_writes_its_own_sidecars(OutputLayout layout, bool xmp, bool json)
    {
        Picture(@"trip\a.jpg");

        var summary = await Pipeline(layout: layout).RunAsync(Options(), CancellationToken.None);

        Assert.Empty(summary.Errors);
        var folder = layout == OutputLayout.ByMode ? @"library\trip" : "library";
        var names = Delivered(folder);
        Assert.Contains("IMG_2021-06-15_001.JXL", names);
        Assert.Equal(xmp, names.Contains("IMG_2021-06-15_001.xmp"));
        Assert.Equal(json, names.Contains("IMG_2021-06-15_001.JXL.json"));
        if (xmp)
        {
            Assert.StartsWith("<?xpacket", File.ReadAllText(Path.Combine(Dest, folder, "IMG_2021-06-15_001.xmp")), StringComparison.Ordinal);
        }
    }

    [Fact]
    public async Task Companion_files_follow_their_media()
    {
        Picture("a.jpg");
        _temp.File(@"source\a.aae", "edits");
        _temp.File(@"source\a.jpg.json", "{}");

        await Pipeline().RunAsync(Options(), CancellationToken.None);

        Assert.Equal(
            ["IMG_2021-06-15_001.JXL", "IMG_2021-06-15_001.JXL.json", "IMG_2021-06-15_001.aae"], Delivered());
    }

    [Fact]
    public async Task Runs_with_the_same_dates_never_overwrite_and_foreign_files_stay()
    {
        var keep = _temp.File(@"tmp\mine.txt", "x");
        var theirs = _temp.File(@"dest\library\IMG_2021-06-15_001.JXL", "theirs");
        Picture("a.jpg");
        await Pipeline(layout: OutputLayout.PhotoPrism).RunAsync(Options(), CancellationToken.None);
        Picture("b.jpg");
        await Pipeline(layout: OutputLayout.PhotoPrism).RunAsync(Options(), CancellationToken.None);

        Assert.Equal("theirs", File.ReadAllText(theirs));
        Assert.True(File.Exists(keep));
        Assert.Equal(3, Delivered().Count(n => n.EndsWith(".JXL", StringComparison.Ordinal)));
    }

    private string PictureIn(string folder, string name, string date = "2021:06:15 10:00:00")
    {
        Directory.CreateDirectory(folder);
        var path = Path.Combine(folder, name);
        Tool("magick", "-size", "96x96", "plasma:fractal", path);
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=" + date, path]);
        return path;
    }

    [Fact]
    public async Task A_sub_gallery_without_a_name_is_named_after_the_source_leaf()
    {
        var folder = Path.Combine(_temp.Path, "Trips", "Holiday 2021");
        PictureIn(folder, "a.jpg");

        await Pipeline().RunAsync(new RunOptions(folder, Dest, PipelineKind.SubGallery, null, null, null, null, Perf: false, DryRun: false), CancellationToken.None);

        Assert.NotEmpty(Directory.GetFiles(Path.Combine(Dest, "galleries", "Holiday 2021"), "*", SearchOption.AllDirectories));
    }

    [Fact]
    public async Task A_named_gallery_runs_through_the_gallery_orchestrator()
    {
        PictureIn(Source, "a.jpg");

        await Pipeline().RunAsync(new RunOptions(Source, Dest, PipelineKind.Gallery, null, "Weddings", null, null, Perf: false, DryRun: false), CancellationToken.None);

        Assert.NotEmpty(Directory.GetFiles(Path.Combine(Dest, "galleries", "Weddings"), "*", SearchOption.AllDirectories));
    }

    [Fact]
    public async Task Without_a_temp_root_the_run_stages_under_the_system_temp_path()
    {
        var systemTemp = Path.GetFullPath(Path.GetTempPath());
        static HashSet<string> RunFolders(string root) =>
            Directory.Exists(root)
                ? [.. Directory.GetDirectories(root, "mp-*").Where(d => File.Exists(Path.Combine(d, ".mediaprocessing-run")))]
                : [];
        PictureIn(Source, "a.jpg");
        var before = RunFolders(systemTemp);
        var seen = new HashSet<string>();

        await Pipeline(
            onStep: _ => seen.UnionWith(RunFolders(systemTemp).Except(before)),
            settings: Settings.Default with { TempRoot = null, OutputLayout = OutputLayout.None })
            .RunAsync(Options(), CancellationToken.None);

        Assert.NotEmpty(seen);
    }

    [Fact]
    public async Task A_dry_run_only_lists_names()
    {
        Picture("a.jpg");
        var before = SourceState();

        var summary = await Pipeline().RunAsync(Options(dryRun: true), CancellationToken.None);

        Assert.Equal(["a.jpg -> IMG_2021-06-15_001.JXL"], summary.Planned);
        Assert.False(Directory.Exists(Dest));
        Assert.Equal(before, SourceState());
    }
}
