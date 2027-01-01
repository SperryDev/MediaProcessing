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

/// <summary>The enrich and convert stage: places and descriptions are added, files are converted, and previews are embedded.</summary>
public sealed partial class GalleryPipeline
{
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
}
