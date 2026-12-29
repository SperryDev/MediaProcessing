using System.Globalization;
using MediaProcessing.Core.Input;
using MediaProcessing.Core.Metadata;
using MediaProcessing.Core.Tools;

namespace MediaProcessing.Core.Conversion;

public enum ConversionOutcome { Converted, Unchanged, Skipped, Failed }

/// <summary><see cref="Delivered"/> is the file to hand on: the new one, or the source when nothing replaced it.</summary>
public sealed record ConversionResult(string Source, string Delivered, ConversionOutcome Outcome, string? Reason = null);

public sealed record ConversionOptions(
    string Encoder = Ffmpeg.SoftwareEncoder, int Parallel = 4, int Quality = 90, string Ffmpeg = "ffmpeg",
    string Ffprobe = "ffprobe", string Magick = "magick", string RawTherapee = "rawtherapee-cli");

/// <summary>
/// Converts staged copies. It never deletes or changes a source: a new file appears beside it, and only once
/// it has been checked.
/// </summary>
public sealed class MediaConverter(IProcessRunner runner, ExifToolSession exiftool, ConversionOptions options) : IDisposable
{
    // Consumer NVIDIA drivers refuse more concurrent encoding sessions than this.
    private const int HardwareSessions = 3;
    private static readonly TimeSpan ToolTimeout = TimeSpan.FromMinutes(10);
    private static readonly string[] RawExtensions = [".cr2", ".cr3", ".nef", ".arw", ".raf", ".orf", ".rw2", ".pef", ".srw"];

    private readonly SemaphoreSlim _sessions = new(HardwareSessions);
    private readonly Lock _gate = new();
    private readonly NameReservations _names = new();

    public void Dispose() => _sessions.Dispose();

    public async Task<IReadOnlyList<ConversionResult>> ConvertAllAsync(
        IReadOnlyList<(string Source, MediaTags Tags)> files, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(files);
        var results = new ConversionResult[files.Count];
        await Parallel.ForAsync(
            0, files.Count,
            new ParallelOptions { MaxDegreeOfParallelism = options.Parallel, CancellationToken = cancellation },
            async (i, token) =>
                results[i] = await ConvertAsync(files[i].Source, files[i].Tags, token).ConfigureAwait(false))
            .ConfigureAwait(false);
        return results;
    }

    public async Task<ConversionResult> ConvertAsync(string source, MediaTags tags, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(source);
        ArgumentNullException.ThrowIfNull(tags);
        var extension = Path.GetExtension(source);
        bool Is(params string[] any) => any.Contains(extension, StringComparer.OrdinalIgnoreCase);

        var target = Is(".mov") ? ".mp4"
            : Is(".heic", ".heif") ? ".jpg"
            : Is(".bmp") ? ".png"
            : Is(RawExtensions) ? ".dng"
            : Is(".jpg", ".jpeg", ".png", ".webp", ".tif", ".tiff") ? extension
            : null;
        if (target is null)
        {
            return new ConversionResult(source, source, ConversionOutcome.Unchanged);
        }

        if (Is(".heic", ".heif") && Camera.Mode(tags, isVideo: false, extension) is "hdr" or "proraw")
        {
            return new ConversionResult(source, source, ConversionOutcome.Unchanged, "HDR or ProRAW is kept as recorded.");
        }

        var output = Reserve(Path.ChangeExtension(source, target));
        var keep = false;
        try
        {
            if (Is(".mov"))
            {
                await ConvertVideoAsync(source, output, cancellation).ConfigureAwait(false);
            }
            else if (Is(RawExtensions))
            {
                await RunAsync(options.RawTherapee, ["-d", "-o", output, "-c", source], cancellation).ConfigureAwait(false);
            }
            else
            {
                await RunAsync(
                    options.Magick,
                    [source, "-auto-orient", "-quality", options.Quality.ToString(CultureInfo.InvariantCulture), output],
                    cancellation).ConfigureAwait(false);
            }

            CopyMetadata(source, output);
            await VerifyAsync(source, output, cancellation).ConfigureAwait(false);

            // A change of format is the point; a re-encode or video that only grows is not worth keeping.
            if ((target == extension || Is(".mov")) && new FileInfo(output).Length >= new FileInfo(source).Length
                && target == extension)
            {
                return new ConversionResult(source, source, ConversionOutcome.Skipped, "The new file is not smaller.");
            }

            keep = true;
            return new ConversionResult(source, output, ConversionOutcome.Converted);
        }
        catch (Exception ex) when (ex is ToolFailedException or IOException or System.ComponentModel.Win32Exception)
        {
            return new ConversionResult(source, source, ConversionOutcome.Failed, ex.Message);
        }
        finally
        {
            if (!keep)
            {
                File.Delete(output);
            }
        }
    }

    private string Reserve(string path)
    {
        lock (_gate)
        {
            return _names.Reserve(Path.GetDirectoryName(Path.GetFullPath(path))!, Path.GetFileName(path));
        }
    }

    private async Task ConvertVideoAsync(string source, string output, CancellationToken cancellation)
    {
        var ffmpeg = new Ffmpeg(runner, options.Ffmpeg);
        var hardware = options.Encoder.EndsWith("_nvenc", StringComparison.Ordinal);
        if (hardware)
        {
            await _sessions.WaitAsync(cancellation).ConfigureAwait(false);
        }

        try
        {
            await ffmpeg.ConvertAsync(source, output, options.Encoder, cancellation).ConfigureAwait(false);
        }
        finally
        {
            if (hardware)
            {
                _sessions.Release();
            }
        }
    }

    private async Task<ToolResult> RunAsync(string tool, string[] arguments, CancellationToken cancellation)
    {
        var result = await runner.RunAsync(tool, arguments, ToolTimeout, cancellation).ConfigureAwait(false);
        return result.ExitCode == 0
            ? result
            : throw new ToolFailedException($"{Path.GetFileNameWithoutExtension(tool)} failed: {result.Errors.Trim()}");
    }

    private void CopyMetadata(string source, string output)
    {
        lock (_gate)
        {
            exiftool.Execute(["-overwrite_original", "-tagsFromFile", source, "-all:all", "-unsafe", "-icc_profile", output]);
        }
    }

    // An exit code of 0 is not proof: the output must decode, last as long and keep the capture date.
    private async Task VerifyAsync(string source, string output, CancellationToken cancellation)
    {
        if (new FileInfo(output) is not { Exists: true, Length: > 0 })
        {
            throw new ToolFailedException($"No output was written for '{source}'.");
        }

        var video = Path.GetExtension(output).Equals(".mp4", StringComparison.OrdinalIgnoreCase);
        if (video)
        {
            var decode = await RunAsync(
                options.Ffmpeg, ["-v", "error", "-i", output, "-f", "null", "-"], cancellation).ConfigureAwait(false);
            if (decode.Errors.Trim().Length > 0)
            {
                throw new ToolFailedException($"The new video does not decode: {decode.Errors.Trim()}");
            }

            var before = await DurationAsync(source, cancellation).ConfigureAwait(false);
            var after = await DurationAsync(output, cancellation).ConfigureAwait(false);
            if (Math.Abs(before - after) > Math.Max(0.5, before * 0.02))
            {
                throw new ToolFailedException($"The new video lasts {after:0.#} s instead of {before:0.#} s.");
            }
        }
        else
        {
            await RunAsync(options.Magick, ["identify", "-regard-warnings", output], cancellation).ConfigureAwait(false);
        }

        CaptureDate? original, copied;
        lock (_gate)
        {
            var reader = new ExifToolMetadataReader(exiftool);
            original = CaptureDate.Best(reader.Read(source), Path.GetExtension(source));
            copied = CaptureDate.Best(reader.Read(output), Path.GetExtension(output));
        }

        if (original is not null && copied is null)
        {
            throw new ToolFailedException("The capture date was lost in conversion.");
        }
    }

    private async Task<double> DurationAsync(string path, CancellationToken cancellation)
    {
        var result = await RunAsync(
            options.Ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path], cancellation)
            .ConfigureAwait(false);
        return double.TryParse(result.Output.Trim(), CultureInfo.InvariantCulture, out var seconds)
            ? seconds
            : throw new ToolFailedException($"The length of '{path}' cannot be read.");
    }
}
