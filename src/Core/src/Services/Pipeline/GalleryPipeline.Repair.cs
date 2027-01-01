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

/// <summary>The repair and naming stage: dates, offsets, signed coordinates and baselines are written as references, then files are named.</summary>
public sealed partial class GalleryPipeline
{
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
}
