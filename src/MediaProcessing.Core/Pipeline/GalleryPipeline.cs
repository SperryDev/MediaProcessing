using System.Globalization;
using MediaProcessing.Core.Analysis;
using MediaProcessing.Core.Conversion;
using MediaProcessing.Core.Dedup;
using MediaProcessing.Core.Diagnostics;
using MediaProcessing.Core.Enrich;
using MediaProcessing.Core.Exports;
using MediaProcessing.Core.Geo;
using MediaProcessing.Core.Input;
using MediaProcessing.Core.Metadata;
using MediaProcessing.Core.Output;
using MediaProcessing.Core.Rename;
using MediaProcessing.Core.Repair;
using MediaProcessing.Core.Storage;
using MediaProcessing.Core.Tools;

namespace MediaProcessing.Core.Pipeline;

/// <summary>What the pipeline needs from outside. <see cref="Scan"/> returns false when a threat is found.</summary>
public sealed record PipelineServices(
    IProcessRunner Runner, ExifToolSession ExifTool, Geocoder Geocoder,
    Func<string, CancellationToken, Task<bool>> Scan)
{
    public long ChunkBytes { get; init; } = 2L * 1024 * 1024 * 1024;

    /// <summary>Told the name of each step as it starts.</summary>
    /// <summary>Image analysis; null leaves it out.</summary>
    public ImageAnalyzer? Analyzer { get; init; }

    /// <summary>Caption writing; null leaves it out.</summary>
    public LlmEnricher? Captions { get; init; }

    public Action<string> OnStep { get; init; } = _ => { };

    /// <summary>How TikTok files are fetched. Redirects must not be followed by the handler.</summary>
    public HttpMessageHandler? Downloads { get; init; }

    public Func<TimeSpan, CancellationToken, Task> Wait { get; init; } = Task.Delay;
}

public sealed record RunSummary(
    int Delivered, int Duplicates, int Corrupt, int Removed, IReadOnlyCollection<ErrorEntry> Errors,
    IReadOnlyList<string> Planned);

/// <summary>
/// The pipelines. Exports are first turned into plain files with what the export says about them.
/// The gallery and sub-gallery pipelines share every step with them. Every tool works on a staged copy. A source is removed only at the
/// very end, and only when its delivered file has been verified.
/// </summary>
public sealed class GalleryPipeline(PipelineServices services, Settings settings)
{
    private static readonly string[] Videos = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv"];

    private sealed class Staged(string source, string path)
    {
        public string Source { get; } = source;
        public string Path { get; set; } = path;
        public MediaTags Tags { get; set; } = new(new Dictionary<string, string>());
        public PendingMetadata Pending { get; } = new();
        public CaptureDate? Date { get; set; }
        public Staged? Video { get; set; }
        public bool IsPairedVideo { get; set; }
        public string? NewName { get; set; }
        public string Folder { get; init; } = "";
        public List<string> Companions { get; } = [];
        public bool Failed { get; set; }
        public bool IsVideo => Videos.Contains(System.IO.Path.GetExtension(Path), StringComparer.OrdinalIgnoreCase);
    }

    private sealed class Run(RunOptions options, LibraryStore store)
    {
        public RunOptions Options { get; } = options;
        public LibraryStore Store { get; } = store;
        public ErrorReport Errors { get; } = new();
        public List<SourceOutcome> Outcomes { get; } = [];
        public NameReservations Names { get; } = new();
        public int Delivered { get; set; }
        public int Duplicates { get; set; }
        public int Corrupt { get; set; }
        public Dictionary<string, ImportInfo> Imports { get; } = new(StringComparer.OrdinalIgnoreCase);

        public string Marker => Options.Step is { } step ? $"delivered:{step}" : "delivered";
        public bool Does(StepKind step) => Options.Step is null || Options.Step == step;
    }

    public async Task<RunSummary> RunAsync(RunOptions options, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(options);
        var export = options.Pipeline is not (PipelineKind.Gallery or PipelineKind.SubGallery);
        if (export && options.DryRun)
        {
            throw new FatalRunException("--dry-run is only available for gallery pipelines.");
        }

        if (options.Step == StepKind.Nsfw && services.Analyzer is null)
        {
            throw new FatalRunException("The nsfw step needs \"nsfw\" in the \"ai\" setting.");
        }

        var source = System.IO.Path.GetFullPath(options.Source);
        var destination = System.IO.Path.GetFullPath(options.Destination);
        if (!Directory.Exists(source) && !(options.Pipeline == PipelineKind.TikTok && File.Exists(source)))
        {
            throw new FatalRunException($"The source folder '{source}' does not exist.");
        }

        var input = export ? new InputScan([], [], []) : InputScan.Scan(source);
        if (options.DryRun)
        {
            var items = input.Media.Select(p => new RenameItem(p, Read(p)));
            var planned = RenamePlanner.Plan(items)
                .Select(m => $"{System.IO.Path.GetFileName(m.From)} -> {System.IO.Path.GetFileName(m.To)}").ToList();
            return new RunSummary(0, 0, 0, 0, [], planned);
        }

        using var store = LibraryStore.Open(destination);
        store.RecoverMoves();
        var run = new Run(options, store);
        using var temp = TempSpace.Create(settings.TempRoot ?? System.IO.Path.GetTempPath(), source, destination);

        var galleryName = options.Pipeline == PipelineKind.SubGallery
            ? options.GalleryName ?? System.IO.Path.GetFileName(System.IO.Path.TrimEndingDirectorySeparator(source))
            : options.GalleryName;
        if (input.Media.Count > 0)
        {
            await ProcessAsync(run, source, input.Media, galleryName, temp.Path, cancellation).ConfigureAwait(false);
        }

        var archives = new List<(string Zip, ZipResult Result)>();
        var done = System.IO.Path.Combine(destination, ".mediaprocessing", "tiktok-done.txt");
        if (export)
        {
            services.OnStep("import");
            foreach (var plan in await ImportAsync(options, source, temp.Path, done, cancellation).ConfigureAwait(false))
            {
                foreach (var (item, problem) in plan.Problems)
                {
                    run.Errors.Add(item, "import", new InvalidDataException(problem));
                }

                foreach (var item in plan.Items)
                {
                    run.Imports[item.Path] = item.Info;
                }

                archives.AddRange(plan.Archives);
                await ProcessAsync(run, plan.Root, [.. plan.Items.Select(i => i.Path)], plan.Gallery, temp.Path, cancellation)
                    .ConfigureAwait(false);
            }
        }

        var galleries = InputScan.GalleryNames(input.Archives, galleryName);
        for (var i = 0; i < input.Archives.Count; i++)
        {
            var folder = System.IO.Path.Combine(temp.Path, "zip" + i.ToString(CultureInfo.InvariantCulture));
            var result = ZipExtractor.Extract(input.Archives[i], folder, long.MaxValue);
            foreach (var problem in result.Problems)
            {
                run.Errors.Add(input.Archives[i], "unzip", new InvalidDataException(problem));
            }

            archives.Add((input.Archives[i], result));
            var media = result.Files.Where(InputScan.IsMedia).ToList();
            await ProcessAsync(run, folder, media, galleries[i], temp.Path, cancellation).ConfigureAwait(false);
        }

        cancellation.ThrowIfCancellationRequested();
        if (options.Pipeline == PipelineKind.TikTok)
        {
            File.AppendAllLines(done, run.Outcomes.Select(o => System.IO.Path.GetFileNameWithoutExtension(o.Source)));
        }

        services.OnStep("remove");
        // A step run changes only part of a file, so it keeps originals unless told otherwise.
        var policy = options.Originals ?? (options.Step is null ? settings.Originals : OriginalsPolicy.Keep);
        var aside = System.IO.Path.Combine(destination, "originals");
        var removed = SourceRemoval.Apply(run.Outcomes, policy, aside, source).ToList();
        if (policy != OriginalsPolicy.Keep)
        {
            var accounted = run.Outcomes.Where(o => o.AllStepsSucceeded && o.Committed).Select(o => o.Source).ToList();
            foreach (var (zip, result) in archives.Where(a => a.Result.CanRemoveArchive(accounted)))
            {
                if (policy == OriginalsPolicy.MoveAside)
                {
                    SafeFile.Move(zip, run.Names.Reserve(aside, System.IO.Path.GetFileName(zip)));
                }
                else
                {
                    File.Delete(zip);
                }

                removed.Add(zip);
            }
        }

        if (run.Errors.Entries.Count > 0)
        {
            var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
            run.Errors.Write(System.IO.Path.Combine(destination, ".mediaprocessing", $"errors-{stamp}.json"));
        }

        return new RunSummary(run.Delivered, run.Duplicates, run.Corrupt, removed.Count, run.Errors.Entries, []);
    }

    private async Task<IReadOnlyList<ImportPlan>> ImportAsync(
        RunOptions options, string source, string temp, string done, CancellationToken cancellation)
    {
        switch (options.Pipeline)
        {
            case PipelineKind.Snapchat:
                return SnapchatImport.Prepare(source, options.GalleryPath, temp);
            case PipelineKind.Instagram:
                return InstagramImport.Prepare(source, temp);
            default:
                var handler = services.Downloads
                    ?? throw new FatalRunException("No download handler was provided for TikTok.");
                var cache = System.IO.Path.Combine(options.Destination, ".mediaprocessing", "tiktok");
                var known = File.Exists(done) ? File.ReadAllLines(done).ToHashSet(StringComparer.Ordinal) : [];
                return [await new TikTokImport(handler, services.Wait)
                    .PrepareAsync(source, cache, known, cancellation).ConfigureAwait(false)];
        }
    }

    private MediaTags Read(string path) => new ExifToolMetadataReader(services.ExifTool).Read(path);

    private async Task ProcessAsync(
        Run run, string root, IReadOnlyList<string> files, string? gallery, string temp, CancellationToken cancellation)
    {
        var pending = new List<MediaItem>();
        foreach (var file in files)
        {
            var info = new FileInfo(file);
            run.Store.Track(file, info.Length, info.LastWriteTimeUtc);
            if (run.Store.IsStepDone(file, run.Marker))
            {
                continue;
            }

            var tags = info.Length > 0 ? Read(file) : new MediaTags(new Dictionary<string, string>());
            pending.Add(new MediaItem(
                file, info.Length, tags.Find("ContentIdentifier"),
                CaptureDate.Best(tags, info.Extension)?.Local, tags.Find("StillImageTime") is not null));
        }

        var number = 0;
        foreach (var chunk in Chunker.Split(LivePhotoPairing.Group(pending), services.ChunkBytes))
        {
            cancellation.ThrowIfCancellationRequested();
            // Kept short: ImageMagick cannot open paths past 260 characters.
            var work = System.IO.Path.Combine(temp, $"c{number++}-{Guid.NewGuid().ToString("N")[..6]}");
            await ChunkAsync(run, root, chunk, gallery, work, cancellation).ConfigureAwait(false);
            Directory.Delete(work, recursive: true);
        }
    }

    private async Task ChunkAsync(
        Run run, string root, IReadOnlyList<MediaGroup> chunk, string? gallery, string work, CancellationToken cancellation)
    {
        services.OnStep("copy");
        Directory.CreateDirectory(work);
        var files = new List<Staged>();
        var hasher = new FileHashFingerprinter();
        foreach (var group in chunk)
        {
            Staged Copy(MediaItem item)
            {
                var target = System.IO.Path.Combine(work, System.IO.Path.GetRelativePath(root, item.Path));
                Directory.CreateDirectory(System.IO.Path.GetDirectoryName(target)!);
                File.Copy(item.Path, target);
                File.SetAttributes(target, FileAttributes.Normal);
                if (hasher.Fingerprint(item.Path).ContentHash != hasher.Fingerprint(target).ContentHash)
                {
                    throw new IOException($"The copy of '{item.Path}' does not match it.");
                }

                var staged = new Staged(item.Path, target) { Folder = System.IO.Path.GetDirectoryName(System.IO.Path.GetRelativePath(root, item.Path)) ?? "" };
                // Companion files travel with their media; the originals of these stay where they are.
                var stem = System.IO.Path.ChangeExtension(item.Path, null);
                foreach (var companion in new[] { stem + ".aae", stem + ".xmp", item.Path + ".xmp", item.Path + ".json" }
                    .Where(File.Exists))
                {
                    var copy = System.IO.Path.Combine(System.IO.Path.GetDirectoryName(target)!, System.IO.Path.GetFileName(companion));
                    if (!File.Exists(copy))
                    {
                        File.Copy(companion, copy);
                        staged.Companions.Add(copy);
                    }
                }

                files.Add(staged);
                return staged;
            }

            var primary = Copy(group.Primary);
            if (group.Video is not null)
            {
                primary.Video = Copy(group.Video);
                primary.Video.IsPairedVideo = true;
            }
        }

        services.OnStep("scan");
        if (!await services.Scan(work, cancellation).ConfigureAwait(false))
        {
            throw new FatalRunException($"A threat was reported in files from '{root}'. Nothing was delivered or removed.");
        }

        var target = gallery is null
            ? System.IO.Path.Combine(run.Options.Destination, "library")
            : System.IO.Path.Combine(run.Options.Destination, "galleries", gallery);

        if (run.Does(StepKind.Repair))
        {
            services.OnStep("extensions");
            var moves = ExtensionRepair.Apply(files.Select(f => f.Path).ToList());
            foreach (var move in moves)
            {
                if (files.Find(f => f.Path.Equals(move.From, StringComparison.OrdinalIgnoreCase)) is { } file)
                {
                    file.Path = move.To;
                }
            }
        }

        if (run.Does(StepKind.Integrity))
        {
            await QuarantineAsync(run, files, work, cancellation).ConfigureAwait(false);
        }

        // Before duplicates are compared, so that a keeper is chosen knowing the export's dates.
        Supply(run, files, cancellation);

        if (run.Does(StepKind.Integrity))
        {
            Deduplicate(run, files, work, target, gallery is not null);
        }

        foreach (var file in files)
        {
            file.Tags = Read(file.Path);
            file.Date = DatePlan.For(file.Tags, System.IO.Path.GetFileName(file.Path)).Date;
        }

        if (run.Does(StepKind.Repair))
        {
            services.OnStep("repair");
            ForEach(run, files, "repair", Repair, cancellation);
        }

        if (run.Does(StepKind.Rename) || run.Options.Step == StepKind.Screenshots)
        {
            services.OnStep("rename");
            Name(run, files, f => FolderFor(f, target));
        }

        if (services.Analyzer is { } analyzer && run.Does(StepKind.Nsfw))
        {
            services.OnStep("analysis");
            var frames = work + "-ai";
            foreach (var file in files.Where(f => !f.Failed && !f.IsPairedVideo))
            {
                cancellation.ThrowIfCancellationRequested();
                try
                {
                    await analyzer.AnalyzeAsync(file.Path, file.IsVideo, file.Tags, file.Pending, frames, cancellation)
                        .ConfigureAwait(false);
                }
                catch (Exception ex) when (ex is ToolFailedException or Microsoft.ML.OnnxRuntime.OnnxRuntimeException or FormatException)
                {
                    // Analysis only adds keywords, so the file is still delivered.
                    run.Errors.Add(file.Source, "analysis", ex);
                }
            }

            if (Directory.Exists(frames))
            {
                Directory.Delete(frames, recursive: true);
            }
        }

        if (run.Does(StepKind.Enrich))
        {
            services.OnStep("enrich");
            foreach (var file in files.Where(f => !f.Failed))
            {
                cancellation.ThrowIfCancellationRequested();
                await EnrichAsync(run, file, cancellation).ConfigureAwait(false);
            }
        }

        if (run.Does(StepKind.Enrich))
        {
            services.OnStep("backfill");
            SessionBackfill.Apply(files.Where(f => !f.Failed && !f.IsPairedVideo).Select(f => new SessionItem(
                f.Folder, System.IO.Path.GetFileName(f.Source), f.Tags,
                f.Date?.Local == DatePlan.Sentinel ? null : f.Date?.Local, f.Pending)).ToList());
        }

        if (services.Captions is { } captions && run.Does(StepKind.Enrich))
        {
            services.OnStep("captions");
            foreach (var file in files.Where(f => !f.Failed && !f.IsPairedVideo))
            {
                await captions.EnrichAsync(file.Tags, file.Pending, cancellation).ConfigureAwait(false);
            }
        }

        services.OnStep("write");
        var writer = new MetadataWriter(services.ExifTool);
        ForEach(run, files, "write", f =>
        {
            if (f.Pending.Values.Count + f.Pending.Keywords.Count + f.Pending.PeopleInImage.Count > 0)
            {
                writer.Write(f.Path, f.Pending, f.IsVideo);
            }
        }, cancellation);

        var thumbnails = new Thumbnailer(services.Runner, services.ExifTool);
        if (run.Does(StepKind.Thumbnail))
        {
            services.OnStep("thumbnail");
            foreach (var file in files.Where(f => !f.Failed && !f.IsVideo))
            {
                await thumbnails.EmbedAsync(file.Path, cancellation).ConfigureAwait(false);
            }
        }

        if (run.Does(StepKind.Convert))
        {
            services.OnStep("convert");
            await ConvertAsync(run, files, thumbnails, cancellation).ConfigureAwait(false);
        }

        Deliver(run, files, target, cancellation);
    }

    private string FolderFor(Staged file, string target) =>
        settings.OutputLayout == OutputLayout.ByMode ? System.IO.Path.Combine(target, file.Folder) : target;

    private static void ForEach(
        Run run, List<Staged> files, string step, Action<Staged> action, CancellationToken cancellation)
    {
        foreach (var file in files.Where(f => !f.Failed))
        {
            cancellation.ThrowIfCancellationRequested();
            try
            {
                action(file);
            }
            catch (Exception ex) when (ex is not (FatalRunException or OperationCanceledException or OutOfMemoryException))
            {
                file.Failed = true;
                run.Errors.Add(file.Source, step, ex);
            }
        }
    }

    private void Supply(Run run, List<Staged> files, CancellationToken cancellation)
    {
        var writer = new MetadataWriter(services.ExifTool);
        ForEach(run, files, "import", file =>
        {
            if (!run.Imports.TryGetValue(file.Source, out var info))
            {
                return;
            }

            var pending = new PendingMetadata();
            info.Apply(Read(file.Path), pending, settings.HomeTimeZone);
            writer.Write(file.Path, pending, file.IsVideo);
            if (info.Cover is { } cover && file.IsVideo)
            {
                services.ExifTool.Execute(["-overwrite_original", "-ItemList:CoverArt<=" + cover, file.Path]);
            }
        }, cancellation);
    }

    // Broken and duplicate sources are delivered to their own folders and left where they were.
    private async Task QuarantineAsync(Run run, List<Staged> files, string work, CancellationToken cancellation)
    {
        services.OnStep("integrity");
        var checker = new IntegrityChecker(services.Runner);
        // Each check starts its own process, so they run side by side; files are set aside one at a time after.
        var broken = new System.Collections.Concurrent.ConcurrentDictionary<string, bool>();
        await Parallel.ForEachAsync(
            files.Select(f => f.Path).ToList(), cancellation,
            async (path, token) =>
            {
                if (!await checker.IsIntactAsync(path, token).ConfigureAwait(false))
                {
                    broken[path] = true;
                }
            }).ConfigureAwait(false);
        foreach (var file in files.Where(f => !f.IsPairedVideo).ToList())
        {
            List<Staged> group = file.Video is null ? [file] : [file, file.Video];
            if (!group.Any(member => broken.ContainsKey(member.Path)))
            {
                continue;
            }

            foreach (var member in group)
            {
                SetAside(run, member.Path, work, IntegrityChecker.FolderName);
                files.Remove(member);
                run.Corrupt++;
            }
        }
    }

    private void Deduplicate(Run run, List<Staged> files, string work, string target, bool subGallery)
    {
        services.OnStep("dedup");
        var result = new Deduplicator(
            run.Store, run.Options.Destination, new MediaFingerprinter(services.Runner),
            new ExifToolMetadataReader(services.ExifTool), services.ExifTool)
            .Run(
                [.. files.Where(f => !f.IsPairedVideo).Select(f => f.Path)], work, subGallery,
                path => files.Exists(f => f.Path == path && f.Video is not null));
        foreach (var move in result.Moved)
        {
            if (files.Find(f => f.Path == move.From) is not { } file)
            {
                continue;
            }

            // The video of a duplicate Live Photo goes with its still.
            SetDuplicate(run, files, file, move.To, work, target);
            if (file.Video is { } video)
            {
                SetDuplicate(run, files, video, video.Path, work, target);
            }
        }
    }

    private static void SetDuplicate(
        Run run, List<Staged> files, Staged file, string from, string work, string target)
    {
        var relative = System.IO.Path.GetRelativePath(work, file.Path);
        var folder = System.IO.Path.Combine(run.Options.Destination, Deduplicator.FolderName,
            System.IO.Path.GetDirectoryName(relative) ?? "");
        var delivered = run.Names.Reserve(folder, System.IO.Path.GetFileName(relative));
        SafeFile.Move(from, delivered);
        // Restoring puts the file into the library, where it would have gone.
        File.AppendAllText(
            System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", "duplicates.jsonl"),
            System.Text.Json.JsonSerializer.Serialize(
                new PlannedMove(System.IO.Path.Combine(target, relative), delivered)) + "\n");
        run.Store.CompleteStep(file.Source, run.Marker);
        files.Remove(file);
        run.Duplicates++;
    }

    private static void SetAside(Run run, string path, string work, string name)
    {
        var relative = System.IO.Path.GetRelativePath(work, path);
        var folder = System.IO.Path.Combine(run.Options.Destination, name, System.IO.Path.GetDirectoryName(relative) ?? "");
        SafeFile.Move(path, run.Names.Reserve(folder, System.IO.Path.GetFileName(relative)));
    }

    private void Repair(Staged file)
    {
        var name = System.IO.Path.GetFileName(file.Path);
        var plan = DatePlan.For(file.Tags, name);
        var stamp = plan.Date.Local.ToString("yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture);
        if (CaptureDate.Parse(file.Tags.Find("DateTimeOriginal")) is null)
        {
            file.Pending.Set("AllDates", stamp);
            if (plan.Origin == DateOrigin.FileName)
            {
                file.Pending.AddKeyword("pipeline:date-estimated:filename");
            }
            else if (plan.Origin == DateOrigin.Unknown)
            {
                file.Pending.AddKeyword("pipeline:date-estimated:none");
            }
        }

        if (!file.IsVideo && plan.Origin != DateOrigin.Unknown
            && OffsetPlan.Missing(file.Tags, plan.Date.Local, MediaSource.Detect(file.Tags, name), [], settings.HomeTimeZone)
                is { } offset)
        {
            file.Pending.Set("OffsetTimeOriginal", offset);
            file.Pending.Set("OffsetTime", offset);
            file.Pending.Set("OffsetTimeDigitized", offset);
            file.Date = plan.Date with { Offset = CaptureDate.ParseOffset(offset) };
        }
    }

    private static void Name(Run run, List<Staged> files, Func<Staged, string> target)
    {
        var onlyScreenshots = run.Options.Step == StepKind.Screenshots;
        var items = files.Where(f => !f.Failed && !f.IsPairedVideo)
            .Where(f => !onlyScreenshots || f.Tags.Find("UserComment") == "Screenshot")
            .Select(f => run.Imports.TryGetValue(f.Source, out var info)
                ? new RenameItem(f.Path, f.Tags, f.Video?.Path, info.Suffix, info.Batch)
                : new RenameItem(f.Path, f.Tags, f.Video?.Path))
            .ToList();
        // Names already used in the target folder are not free, though the staging folder does not show them.
        var folders = files.ToDictionary(f => f.Path, target, StringComparer.OrdinalIgnoreCase);
        var moves = RenamePlanner.Plan(items, path => folders.Values.Distinct()
            .Any(folder => File.Exists(System.IO.Path.Combine(folder, System.IO.Path.GetFileName(path)))));
        foreach (var move in moves)
        {
            if (files.Find(f => f.Path.Equals(move.From, StringComparison.OrdinalIgnoreCase)) is { } file)
            {
                file.NewName = System.IO.Path.GetFileName(move.To);
            }
        }
    }

    private async Task EnrichAsync(Run run, Staged file, CancellationToken cancellation)
    {
        try
        {
            Place? place = null;
            if (OffsetPlan.Coordinate(file.Tags, "GPSLatitude", 'S') is { } latitude
                && OffsetPlan.Coordinate(file.Tags, "GPSLongitude", 'W') is { } longitude)
            {
                place = await services.Geocoder.LookupAsync(latitude, longitude, cancellation).ConfigureAwait(false);
            }

            var date = file.Date?.Local == DatePlan.Sentinel ? null : file.Date;
            Enricher.Apply(
                new EnrichInput(file.Tags, System.IO.Path.GetFileName(file.Path), file.IsVideo, place, date), file.Pending);
        }
        catch (Exception ex) when (ex is HttpRequestException or System.Text.Json.JsonException or ArgumentException)
        {
            file.Failed = true;
            run.Errors.Add(file.Source, "enrich", ex);
        }
    }

    private async Task ConvertAsync(Run run, List<Staged> files, Thumbnailer thumbnails, CancellationToken cancellation)
    {
        using var converter = new MediaConverter(services.Runner, services.ExifTool, new ConversionOptions());
        // The video of a Live Photo stays a MOV, or the pair stops working.
        var candidates = files.Where(f => !f.Failed && !f.IsPairedVideo).ToList();
        var results = await converter
            .ConvertAllAsync([.. candidates.Select(f => (f.Path, f.Tags))], cancellation).ConfigureAwait(false);
        for (var i = 0; i < results.Count; i++)
        {
            var (file, result) = (candidates[i], results[i]);
            if (result.Outcome == ConversionOutcome.Failed)
            {
                // The source file itself is delivered; the failure is still reported.
                run.Errors.Add(file.Source, "convert", new ToolFailedException(result.Reason ?? "Conversion failed."));
                continue;
            }

            if (result.Outcome != ConversionOutcome.Converted)
            {
                continue;
            }

            file.Path = result.Delivered;
            if (file.NewName is { } name)
            {
                file.NewName = System.IO.Path.ChangeExtension(name, System.IO.Path.GetExtension(result.Delivered).ToUpperInvariant());
            }

            if (file.IsVideo)
            {
                await thumbnails.EmbedAsync(file.Path, cancellation).ConfigureAwait(false);
            }
        }
    }

    private void Deliver(Run run, List<Staged> files, string target, CancellationToken cancellation)
    {
        services.OnStep("deliver");
        var hasher = new FileHashFingerprinter();
        var fingerprinter = new MediaFingerprinter(services.Runner);
        var journal = new RenameJournal(System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", "renames.jsonl"));
        var sidecars = new SidecarWriter(services.ExifTool);
        ForEach(run, files, "deliver", file =>
        {
            var size = new FileInfo(file.Path).Length;
            var hash = hasher.Fingerprint(file.Path).ContentHash;
            var fingerprint = fingerprinter.Fingerprint(file.Path);
            var folder = FolderFor(file, target);
            var delivered = run.Names.Reserve(folder, System.IO.Path.GetFileName(file.Path));
            SafeFile.Move(file.Path, delivered);
            if (file.NewName is { } newName)
            {
                var renamed = run.Names.Reserve(folder, newName);
                journal.Apply([new PlannedMove(delivered, renamed)]);
                delivered = renamed;
            }

            if (run.Does(StepKind.Sync) && file.Date is { } date)
            {
                services.OnStep("dates");
                DateSync.Apply(delivered, date);
            }

            foreach (var companion in file.Companions)
            {
                // The companion keeps what follows the media name: ".aae", or ".jpg.json".
                var full = System.IO.Path.GetFileName(companion);
                var whole = System.IO.Path.GetFileName(file.Source);
                var (name, suffix) = full.StartsWith(whole + ".", StringComparison.OrdinalIgnoreCase)
                    ? (System.IO.Path.GetFileName(delivered), full[whole.Length..])
                    : (System.IO.Path.GetFileNameWithoutExtension(delivered), System.IO.Path.GetExtension(full));
                SafeFile.Move(companion, run.Names.Reserve(folder, name + suffix));
            }

            // A paired video shares its still's sidecar.
            if (!file.IsPairedVideo)
            {
                services.OnStep("layout");
                sidecars.Write(delivered, settings.OutputLayout);
            }

            run.Store.Add(System.IO.Path.GetRelativePath(run.Options.Destination, delivered).Replace('\\', '/'), fingerprint);
            run.Store.CompleteStep(file.Source, run.Marker);
            run.Outcomes.Add(new SourceOutcome(file.Source, delivered, size, hash, AllStepsSucceeded: true, Committed: true));
            run.Delivered++;
        }, cancellation);
    }
}
