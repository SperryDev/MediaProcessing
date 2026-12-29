using System.Globalization;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Conversion;

/// <summary>Embeds a small preview in a staged JPEG, WebP, HEIC or MP4.</summary>
public sealed class Thumbnailer(IProcessRunner runner, ExifToolSession exiftool, int maxSize = 500, int quality = 80) : IThumbnailer
{
    private static readonly string[] Stills = [".jpg", ".jpeg", ".webp", ".heic"];
    private static readonly TimeSpan ToolTimeout = TimeSpan.FromMinutes(2);

    public async Task<bool> EmbedAsync(string path, CancellationToken cancellation)
    {
        var extension = Path.GetExtension(path);
        var video = extension.Equals(".mp4", StringComparison.OrdinalIgnoreCase);
        if (!video && !Stills.Contains(extension, StringComparer.OrdinalIgnoreCase))
        {
            return true;
        }

        if (new FileInfo(path) is not { Exists: true, Length: > 0 })
        {
            return false;
        }

        var preview = Path.Combine(Path.GetDirectoryName(Path.GetFullPath(path))!, $"thumb-{Guid.NewGuid():N}.jpg");
        try
        {
            var size = maxSize.ToString(CultureInfo.InvariantCulture);
            if (video)
            {
                await FrameAsync(path, preview, size, cancellation).ConfigureAwait(false);
            }
            else
            {
                await runner.RunAsync(
                    "magick",
                    [path, "-auto-orient", "-thumbnail", $"{size}x{size}>", "-quality",
                        quality.ToString(CultureInfo.InvariantCulture), "-colorspace", "sRGB", preview],
                    ToolTimeout, cancellation).ConfigureAwait(false);
            }

            if (new FileInfo(preview) is not { Exists: true, Length: > 0 })
            {
                return false;
            }

            var reply = exiftool.Execute(
                ["-overwrite_original", $"-{(video ? "CoverArt" : "ThumbnailImage")}<={preview}", path]);
            return reply.Output.Contains("1 image files updated", StringComparison.Ordinal);
        }
        finally
        {
            File.Delete(preview);
        }
    }

    // The middle of the clip when it can be reached, else the first frame.
    private async Task FrameAsync(string path, string preview, string size, CancellationToken cancellation)
    {
        var probe = await runner.RunAsync(
            "ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path],
            ToolTimeout, cancellation).ConfigureAwait(false);
        _ = double.TryParse(probe.Output.Trim(), CultureInfo.InvariantCulture, out var duration);
        var seek = duration > 2 ? duration / 2 : duration * 0.4;
        foreach (var at in new[] { seek, 0 })
        {
            var from = at.ToString("0.###", CultureInfo.InvariantCulture);
            // A fast seek first, then a slow one, then one with the timestamps rebuilt.
            string[][] inputs =
            [
                ["-ss", from, "-i", path],
                ["-i", path, "-ss", from],
                ["-fflags", "+genpts", "-i", path, "-ss", from],
            ];
            foreach (var input in inputs)
            {
                await runner.RunAsync(
                    "ffmpeg",
                    ["-v", "error", .. input, "-vf", $"scale={size}:{size}:force_original_aspect_ratio=decrease",
                        "-frames:v", "1", "-an", "-q:v", "2", "-y", preview],
                    ToolTimeout, cancellation).ConfigureAwait(false);
                if (new FileInfo(preview) is { Exists: true, Length: > 0 })
                {
                    return;
                }
            }
        }
    }
}
