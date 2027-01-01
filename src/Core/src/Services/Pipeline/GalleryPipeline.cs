using System.Globalization;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;
using MediaProcessing.Core.Services.Diagnostics;
using MediaProcessing.Core.Services.Enrich;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Output;
using MediaProcessing.Core.Services.Rename;
using MediaProcessing.Core.Services.Repair;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Services.Pipeline;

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
        /// <summary>"-original" or "-edit" for a picture kept beside an edit of it.</summary>
        public string RoleSuffix { get; set; } = "";
        /// <summary>Hopelessly blurred, so it is delivered to the Rejects folder.</summary>
        public bool Rejected => Pending.Keywords.Contains("pipeline:quality:unrecoverable-blur");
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
            var delivered = archives.Where(a => a.Result.CanRemoveArchive(accounted)).Select(a => a.Zip).ToList();
            // A zip is often the only copy of an export, so it goes only on a yes.
            if (delivered.Count > 0 && !(services.AskAboutZips(delivered, policy) ?? settings.RemoveZipsUnattended))
            {
                delivered.Clear();
            }

            foreach (var zip in delivered)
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

        WriteErrors(run);
        return new RunSummary(run.Delivered, run.Duplicates, run.Corrupt, removed.Count, run.Errors.Entries, []);
    }

    private static void WriteErrors(Run run)
    {
        if (run.Errors.Entries.Count > 0)
        {
            var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
            run.Errors.Write(System.IO.Path.Combine(
                run.Options.Destination, ".mediaprocessing", $"errors-{stamp}.json"));
        }
    }

    private async Task<IReadOnlyList<ImportPlan>> ImportAsync(
        RunOptions options, string source, string temp, string done, CancellationToken cancellation)
    {
        var importer = services.Importers.FirstOrDefault(i => i.Kind == options.Pipeline)
            ?? throw new FatalRunException($"No importer was provided for {options.Pipeline}.");
        var cache = System.IO.Path.Combine(
            options.Destination, ".mediaprocessing", options.Pipeline.ToString().ToLowerInvariant());
        var known = File.Exists(done) ? File.ReadAllLines(done).ToHashSet(StringComparer.Ordinal) : [];
        var request = new ImportRequest(
            source, options.GalleryPath, temp, cache, known, services.Downloads, services.Wait);
        return await importer.ImportAsync(request, cancellation).ConfigureAwait(false);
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
                if (hasher.Fingerprint(item.Path, cancellation).ContentHash != hasher.Fingerprint(target, cancellation).ContentHash)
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
            Deduplicate(run, files, work, target, gallery is not null, cancellation);
        }

        foreach (var file in files)
        {
            file.Tags = Read(file.Path);
            file.Date = DatePlan.For(file.Tags, System.IO.Path.GetFileName(file.Path), DatePlan.FileTime(file.Path)).Date;
        }

        // Places are looked up while the other steps run, because the services allow about one request a second.
        var places = run.Does(StepKind.Enrich)
            ? services.Geocoder.WarmAsync(
                files.Select(f => Position(f.Tags)).OfType<(double, double)>().ToList(), cancellation)
            : Task.CompletedTask;

        if (run.Does(StepKind.Repair))
        {
            services.OnStep("repair");
            var neighbours = OffsetPlan.Neighbours(files.Select(f => (f.Source, f.Tags)));
            ForEach(run, files, "repair", f => Repair(f, neighbours.GetValueOrDefault(f.Source)), cancellation);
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
                catch (Exception ex) when (ex is ToolFailedException or AnalysisFailedException or FormatException)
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
            try
            {
                await places.ConfigureAwait(false);
            }
            catch (Exception ex) when (ex is HttpRequestException or System.Text.Json.JsonException)
            {
                // Each file looks its own place up again and reports what goes wrong.
            }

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

        var thumbnails = services.CreateThumbnailer();
        if (run.Does(StepKind.Thumbnail))
        {
            services.OnStep("thumbnail");
            foreach (var file in files.Where(f => !f.Failed && !f.IsVideo))
            {
                await EmbedAsync(run, file, thumbnails, cancellation).ConfigureAwait(false);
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

    private void Deduplicate(
        Run run, List<Staged> files, string work, string target, bool subGallery, CancellationToken cancellation)
    {
        services.OnStep("dedup");
        var pairedStills = files.Where(f => f.Video is not null).Select(f => f.Path).ToHashSet(StringComparer.Ordinal);
        DedupResult result;
        try
        {
            result = new Deduplicator(
                run.Store, run.Options.Destination,
                services.CreateFingerprinter?.Invoke(services.Runner) ?? new MediaFingerprinter(services.Runner),
                new ExifToolMetadataReader(services.ExifTool), services.ExifTool)
                .Run(
                    [.. files.Where(f => !f.IsPairedVideo).Select(f => f.Path)], work, subGallery,
                    pairedStills.Contains, cancellation);
        }
        catch (OperationCanceledException)
        {
            throw;
        }
        catch (Exception ex)
        {
            // Log and continue: the files are kept as they are and the run goes on (documented difference from PowerShell).
            run.Errors.Add(run.Options.Source, "dedup", ex);
            WriteErrors(run);
            return;
        }

        var byPath = files.ToDictionary(f => f.Path, StringComparer.Ordinal);
        foreach (var failure in result.Failed)
        {
            var source = byPath.GetValueOrDefault(failure.Path)?.Source ?? failure.Path;
            run.Errors.Add(source, "dedup", failure.Error);
        }

        Relate(run, files, result.Related);

        foreach (var move in result.Moved)
        {
            if (!byPath.TryGetValue(move.From, out var file))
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

    // Edits and originals say so in their names. Turned and cropped copies have no order, so they are listed.
    private static void Relate(Run run, List<Staged> files, IReadOnlyList<RelatedFile> related)
    {
        Staged? Find(string path) => files.Find(f => f.Path == path);
        foreach (var edits in related.Where(r => r.Role == "edit").GroupBy(r => r.Other, StringComparer.OrdinalIgnoreCase))
        {
            if (Find(edits.Key) is { } original)
            {
                original.RoleSuffix = "-original";
            }

            var number = 0;
            foreach (var file in edits.Select(e => Find(e.Path)).OfType<Staged>())
            {
                file.RoleSuffix = edits.Count() > 1
                    ? string.Create(CultureInfo.InvariantCulture, $"-edit-{++number}")
                    : "-edit";
            }
        }

        var others = related.Where(r => r.Role != "edit").ToList();
        if (others.Count == 0)
        {
            return;
        }

        var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
        var report = System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", $"related-{stamp}.md");
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(report)!);
        string Name(string path) => System.IO.Path.GetFileName(Find(path)?.Source ?? path);
        File.AppendAllLines(report, others.Select(r => $"- {r.Role}: {Name(r.Path)} and {Name(r.Other)}"));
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

    private void Repair(Staged file, string? neighbour)
    {
        ExifRepair.Apply(file.Tags, file.Pending);
        var name = System.IO.Path.GetFileName(file.Path);
        var plan = DatePlan.For(file.Tags, name, DatePlan.FileTime(file.Path));
        var stamp = plan.Date.Local.ToString("yyyy:MM:dd HH:mm:ss", CultureInfo.InvariantCulture);
        if (CaptureDate.Parse(file.Tags.Find("DateTimeOriginal")) is null)
        {
            file.Pending.Set("AllDates", stamp);
            if (plan.Origin == DateOrigin.FileName)
            {
                file.Pending.AddKeyword("pipeline:date-estimated:filename");
            }
            else if (plan.Origin == DateOrigin.FileTime)
            {
                file.Pending.AddKeyword("pipeline:date-estimated:filetime");
            }
            else if (plan.Origin == DateOrigin.Unknown)
            {
                file.Pending.AddKeyword("pipeline:date-estimated:none");
            }
        }

        if (!file.IsVideo && plan.Origin != DateOrigin.Unknown
            && OffsetPlan.Missing(file.Tags, plan.Date.Local, MediaSource.Detect(file.Tags, name), neighbour, settings.HomeTimeZone)
                is { } offset)
        {
            file.Pending.Set("OffsetTimeOriginal", offset);
            file.Pending.Set("OffsetTime", offset);
            file.Pending.Set("OffsetTimeDigitized", offset);
            file.Date = plan.Date with { Offset = CaptureDate.ParseOffset(offset) };
            if (OffsetPlan.IsGuess(file.Tags, neighbour))
            {
                file.Pending.AddKeyword("pipeline:tz-uncertain");
            }
        }

        if (!file.IsVideo)
        {
            References(file);
        }

        if (plan.Origin != DateOrigin.Unknown)
        {
            Baseline(file);
        }

        if (file.Pending.Values.Count > 0)
        {
            Enricher.Rights(file.Tags, file.Pending);
        }
    }

    // XMP copies of the capture date, for readers that do not look at EXIF or QuickTime.
    private static void Baseline(Staged file)
    {
        if (file.Date is not { } date)
        {
            return;
        }

        var iso = date.Local.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture)
            + (date.Offset is { } o
                ? (o < TimeSpan.Zero ? "-" : "+") + o.ToString(@"hh\:mm", CultureInfo.InvariantCulture)
                : "");
        foreach (var field in new[] { "CreateDate", "DateCreated" })
        {
            if (!file.Tags.All.Keys.Any(k => k.StartsWith("XMP", StringComparison.Ordinal)
                && k.EndsWith(":" + field, StringComparison.Ordinal)))
            {
                file.Pending.Set("XMP:" + field, iso);
            }
        }
    }

    // Coordinates held only as signed values (XMP) are copied to EXIF as absolute values with N/S or E/W.
    private static void References(Staged file)
    {
        foreach (var (name, positive, negative) in new[] { ("GPSLatitude", "N", "S"), ("GPSLongitude", "E", "W") })
        {
            if (!file.Tags.All.ContainsKey("GPS:" + name)
                && double.TryParse(file.Tags.Find(name), CultureInfo.InvariantCulture, out var value))
            {
                file.Pending.Set("GPS:" + name, Math.Abs(value).ToString(CultureInfo.InvariantCulture));
                file.Pending.Set("GPS:" + name + "Ref", value < 0 ? negative : positive);
            }
        }
    }

    private static void Name(Run run, List<Staged> files, Func<Staged, string> target)
    {
        var onlyScreenshots = run.Options.Step == StepKind.Screenshots;
        var items = files.Where(f => !f.Failed && !f.IsPairedVideo)
            .Where(f => !onlyScreenshots || f.Tags.Find("UserComment") == "Screenshot")
            .Select(f => run.Imports.TryGetValue(f.Source, out var info)
                ? new RenameItem(f.Path, f.Tags, f.Video?.Path, info.Suffix + f.RoleSuffix, info.Batch)
                : new RenameItem(f.Path, f.Tags, f.Video?.Path, f.RoleSuffix))
            .ToList();
        // Names already used in the target folder are not free, though the staging folder does not show them.
        var folders = files.ToDictionary(f => f.Path, target, StringComparer.OrdinalIgnoreCase);
        var targetFolders = folders.Values.Distinct().ToList();
        var moves = RenamePlanner.Plan(items, path => targetFolders
            .Any(folder => File.Exists(System.IO.Path.Combine(folder, System.IO.Path.GetFileName(path)))));
        var byPath = files.ToDictionary(f => f.Path, StringComparer.OrdinalIgnoreCase);
        foreach (var move in moves)
        {
            if (byPath.TryGetValue(move.From, out var file))
            {
                file.NewName = System.IO.Path.GetFileName(move.To);
            }
        }
    }

    private static (double Latitude, double Longitude)? Position(MediaTags tags) =>
        OffsetPlan.Coordinate(tags, "GPSLatitude", 'S') is { } latitude
            && OffsetPlan.Coordinate(tags, "GPSLongitude", 'W') is { } longitude
            ? (latitude, longitude)
            : null;

    private async Task EnrichAsync(Run run, Staged file, CancellationToken cancellation)
    {
        try
        {
            Place? place = null;
            if (Position(file.Tags) is var (latitude, longitude))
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

    private async Task ConvertAsync(Run run, List<Staged> files, IThumbnailer thumbnails, CancellationToken cancellation)
    {
        using var converter = services.CreateConverter();
        // The video of a Live Photo is converted too; it keeps the still's name, so the pair stays together.
        var candidates = files.Where(f => !f.Failed).ToList();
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
                await EmbedAsync(run, file, thumbnails, cancellation).ConfigureAwait(false);
            }
        }
    }

    // A file without a preview is still delivered.
    private static async Task EmbedAsync(Run run, Staged file, IThumbnailer thumbnails, CancellationToken cancellation)
    {
        try
        {
            if (!await thumbnails.EmbedAsync(file.Path, cancellation).ConfigureAwait(false))
            {
                run.Errors.Add(file.Source, "thumbnail", new ToolFailedException("No preview could be embedded."));
            }
        }
        catch (Exception ex) when (ex is ToolFailedException or IOException or System.ComponentModel.Win32Exception)
        {
            run.Errors.Add(file.Source, "thumbnail", ex);
        }
    }

    private void Deliver(Run run, List<Staged> files, string target, CancellationToken cancellation)
    {
        services.OnStep("deliver");
        var hasher = new FileHashFingerprinter();
        var fingerprinter = new MediaFingerprinter(services.Runner);
        var journal = new RenameJournal(System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", "renames.jsonl"));
        var sidecars = new SidecarWriter(services.ExifTool);
        var rejects = new List<string>();
        ForEach(run, files, "deliver", file =>
        {
            var size = new FileInfo(file.Path).Length;
            var hash = hasher.Fingerprint(file.Path).ContentHash;
            var fingerprint = fingerprinter.Fingerprint(file.Path);
            var folder = FolderFor(file, target);
            if (file.Rejected)
            {
                folder = System.IO.Path.Combine(folder, "Rejects");
            }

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
            if (file.Rejected)
            {
                rejects.Add(delivered);
            }
        }, cancellation);
        ReportRejects(run, rejects);
    }

    private static void ReportRejects(Run run, List<string> rejects)
    {
        if (rejects.Count == 0)
        {
            return;
        }

        var stamp = DateTime.UtcNow.ToString("yyyyMMdd-HHmmss", CultureInfo.InvariantCulture);
        var path = System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", $"blur-rejects-{stamp}.md");
        // Appended, because an export run delivers once per gallery.
        File.AppendAllLines(path, rejects.Select(r =>
            "- " + System.IO.Path.GetRelativePath(run.Options.Destination, r).Replace('\\', '/')));
    }
}
