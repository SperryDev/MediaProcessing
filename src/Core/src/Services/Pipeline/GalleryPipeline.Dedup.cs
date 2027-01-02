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

/// <summary>The integrity and duplicate stage: broken and duplicate files are set aside; related files are reported.</summary>
public sealed partial class GalleryPipeline
{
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
        var byPath = new Dictionary<string, Staged>(StringComparer.Ordinal);
        foreach (var file in files)
        {
            byPath.TryAdd(file.Path, file);
        }

        Staged? Find(string path) => byPath.GetValueOrDefault(path);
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
}
