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

/// <summary>The chunk stage: a chunk of files is staged, scanned, then run through each step in order.</summary>
public sealed partial class GalleryPipeline
{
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
            // Indexed once by the path each file had before the moves, so a large folder is not searched per move.
            var byPath = new Dictionary<string, Staged>(StringComparer.OrdinalIgnoreCase);
            foreach (var file in files)
            {
                byPath.TryAdd(file.Path, file);
            }

            foreach (var move in moves)
            {
                if (byPath.TryGetValue(move.From, out var file))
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
}
