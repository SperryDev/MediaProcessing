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

/// <summary>The delivery stage: files move to the library (or Rejects), and are recorded as delivered.</summary>
public sealed partial class GalleryPipeline
{
    private void Deliver(Run run, List<Staged> files, string target, CancellationToken cancellation)
    {
        services.OnStep("deliver");
        var hasher = new FileHashFingerprinter();
        var fingerprinter = new MediaFingerprinter(services.Runner);
        var journal = new RenameJournal(System.IO.Path.Combine(run.Options.Destination, ".mediaprocessing", "renames.jsonl"));
        var sidecars = new SidecarWriter(services.ExifTool);
        var rejects = new List<string>();
        var pendingByHash = run.Store.PendingByContent();
        ForEach(run, files, "deliver", file =>
        {
            var size = new FileInfo(file.Path).Length;
            var hash = hasher.Fingerprint(file.Path).ContentHash;
            var fingerprint = fingerprinter.Fingerprint(file.Path);
            // A library entry with these bytes is this file from a run that stopped after the move, before its step was
            // marked done. Dedup has already removed any other copy of the bytes, so it is not delivered a second time.
            if (run.Store.FindByContentHash(hash) is { } delivered0)
            {
                var earlier = System.IO.Path.Combine(run.Options.Destination, delivered0);
                run.Store.CompleteStep(file.Source, run.Marker);
                run.Outcomes.Add(new SourceOutcome(file.Source, earlier, size, hash, AllStepsSucceeded: true, Committed: true));
                run.Delivered++;
                return;
            }

            // A planned move whose target holds these bytes: the file arrived before a crash, and is recorded now.
            if (pendingByHash.Remove(hash, out var pending))
            {
                var adopted = pending.To;
                run.Store.AdoptPendingMove(pending, System.IO.Path.GetRelativePath(run.Options.Destination, adopted).Replace('\\', '/'), fingerprint);
                run.Store.CompleteStep(file.Source, run.Marker);
                run.Outcomes.Add(new SourceOutcome(file.Source, adopted, size, hash, AllStepsSucceeded: true, Committed: true));
                run.Delivered++;
                return;
            }

            var folder = FolderFor(file, target);
            if (file.Rejected)
            {
                folder = System.IO.Path.Combine(folder, "Rejects");
            }

            var delivered = run.Names.Reserve(folder, System.IO.Path.GetFileName(file.Path));
            // Planned before the move, so a crash after it leaves a record for the next run.
            run.Store.PlanMove(file.Path, delivered);
            SafeFile.Move(file.Path, delivered);
            var planned = delivered;
            if (file.NewName is { } newName)
            {
                var renamed = run.Names.Reserve(folder, newName);
                journal.Apply([new PlannedMove(delivered, renamed)]);
                delivered = renamed;
            }

            // Recorded as soon as the media is in place, so a later fault (in the steps below) leaves the row for a rerun.
            run.Store.Add(System.IO.Path.GetRelativePath(run.Options.Destination, delivered).Replace('\\', '/'), fingerprint);
            run.Store.FinishMove(file.Path, planned);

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
