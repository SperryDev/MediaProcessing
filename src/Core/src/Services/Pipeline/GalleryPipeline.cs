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
public sealed partial class GalleryPipeline(PipelineServices services, Settings settings)
{
    /// <summary>Runs the pipeline. Finished is always the last event, whether the run succeeds or throws.</summary>
    public async Task<RunSummary> RunAsync(RunOptions options, CancellationToken cancellation)
    {
        try
        {
            using var scope = services.ExifTool.CancelWith(cancellation);
            return await RunCore(options, cancellation).ConfigureAwait(false);
        }
        catch (FatalRunException ex)
        {
            services.Events?.Report(new PipelineEvent(PipelineEventKind.Error, "run", ex.Message));
            throw;
        }
        finally
        {
            services.Events?.Report(new PipelineEvent(PipelineEventKind.Finished, "run"));
        }
    }

    private async Task<RunSummary> RunCore(RunOptions options, CancellationToken cancellation)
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
        var run = new Run(options, store);
        // A crash left these. They are reported, never finished here: the user checks both files.
        foreach (var move in store.InterruptedMoves())
        {
            run.Errors.Add(move.To, "recover", new InvalidOperationException(
                $"An interrupted move from '{move.From}' was not finished. Check both files."));
        }

        var record = store.BeginRun(RunIdentity.Of(options), options.Force);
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

        foreach (var evt in PipelineEvents.ForRun(run.Outcomes, run.Errors.Entries))
        {
            services.Events?.Report(evt);
        }

        WriteErrors(run);
        store.FinishRun(record.Id);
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

}
