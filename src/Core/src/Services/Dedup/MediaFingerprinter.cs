using System.Security.Cryptography;
using System.Text;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Services.Dedup;

/// <summary>
/// Hashes pixels or streams, so that two copies differing only in metadata match. Stills also get a perceptual
/// hash and a brightness histogram. A file that cannot be decoded is hashed whole.
/// </summary>
public sealed class MediaFingerprinter(IProcessRunner runner) : IFileFingerprinter
{
    private const int Side = 32;
    private static readonly TimeSpan ToolTimeout = TimeSpan.FromMinutes(10);
    private static readonly string[] Videos = [".mov", ".mp4", ".m4v", ".avi", ".3gp", ".mkv", ".wmv"];

    public Fingerprint Fingerprint(string path) => Fingerprint(path, CancellationToken.None);

    public Fingerprint Fingerprint(string path, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(path);
        if (!InputScan.IsMedia(path))
        {
            return Whole(path, cancellation);
        }

        if (Videos.Contains(Path.GetExtension(path), StringComparer.OrdinalIgnoreCase))
        {
            var streams = Run("ffmpeg", ["-v", "error", "-i", path, "-map", "0:v", "-map", "0:a?", "-c", "copy",
                "-f", "streamhash", "-hash", "sha256", "-"], cancellation);
            return streams is null
                ? Whole(path, cancellation)
                : new Fingerprint("v:" + System.Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(streams))));
        }

        var signature = Run("magick", ["identify", "-quiet", "-format", "%wx%h:%#\n", path], cancellation);
        if (signature is null)
        {
            return Whole(path, cancellation);
        }

        var hash = "i:" + signature.Split('\n')[0].Trim();
        var raw = Path.Combine(Path.GetTempPath(), $"mp-gray-{Guid.NewGuid():N}");
        try
        {
            if (Run("magick", ["-quiet", path + "[0]", "-auto-orient", "-resize", $"{Side}x{Side}!", "-colorspace", "Gray",
                "-depth", "8", "gray:" + raw], cancellation) is null || new FileInfo(raw) is not { Exists: true, Length: Side * Side })
            {
                return new Fingerprint(hash);
            }

            var pixels = File.ReadAllBytes(raw);
            var quarter = Turn(pixels);
            var half = Turn(quarter);
            return new Fingerprint(hash, Perceptual(pixels), Histogram(pixels))
            {
                Turned = [Perceptual(quarter), Perceptual(half), Perceptual(Turn(half))],
            };
        }
        finally
        {
            File.Delete(raw);
        }
    }

    public static double Correlation(float[] a, float[] b)
    {
        ArgumentNullException.ThrowIfNull(a);
        ArgumentNullException.ThrowIfNull(b);
        var meanA = a.Average();
        var meanB = b.Average();
        double product = 0, squareA = 0, squareB = 0;
        for (var i = 0; i < a.Length; i++)
        {
            product += (a[i] - meanA) * (b[i] - meanB);
            squareA += (a[i] - meanA) * (a[i] - meanA);
            squareB += (b[i] - meanB) * (b[i] - meanB);
        }

        return squareA == 0 || squareB == 0 ? (squareA == squareB ? 1 : 0) : product / Math.Sqrt(squareA * squareB);
    }

    // The lowest 8x8 frequencies of a cosine transform, one bit each: above or below their median.
    private static ulong Perceptual(byte[] pixels)
    {
        var values = new double[64];
        for (var v = 0; v < 8; v++)
        {
            for (var u = 0; u < 8; u++)
            {
                double sum = 0;
                for (var y = 0; y < Side; y++)
                {
                    for (var x = 0; x < Side; x++)
                    {
                        sum += pixels[(y * Side) + x]
                            * Math.Cos((2 * x + 1) * u * Math.PI / (2 * Side))
                            * Math.Cos((2 * y + 1) * v * Math.PI / (2 * Side));
                    }
                }

                values[(v * 8) + u] = sum;
            }
        }

        var median = values.Skip(1).Order().ElementAt(31);
        ulong bits = 0;
        for (var i = 0; i < 64; i++)
        {
            if (values[i] > median)
            {
                bits |= 1UL << i;
            }
        }

        return bits;
    }

    // A quarter turn clockwise.
    private static byte[] Turn(byte[] pixels)
    {
        var turned = new byte[pixels.Length];
        for (var y = 0; y < Side; y++)
        {
            for (var x = 0; x < Side; x++)
            {
                turned[(x * Side) + (Side - 1 - y)] = pixels[(y * Side) + x];
            }
        }

        return turned;
    }

    private static float[] Histogram(byte[] pixels)
    {
        var bins = new float[64];
        foreach (var pixel in pixels)
        {
            bins[pixel / 4] += 1f / pixels.Length;
        }

        return bins;
    }

    private static Fingerprint Whole(string path, CancellationToken cancellation) => new FileHashFingerprinter().Fingerprint(path, cancellation);

    private string? Run(string tool, string[] arguments, CancellationToken cancellation)
    {
        var result = runner.RunAsync(tool, arguments, ToolTimeout, cancellation).GetAwaiter().GetResult();
        return result.ExitCode == 0 ? result.Output : null;
    }
}
