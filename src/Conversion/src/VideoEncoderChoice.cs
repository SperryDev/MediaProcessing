using System.Globalization;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Conversion;

/// <summary>
/// Picks the video encoder once, when the first video needs it. Shared by the converters of a run.
/// Order: the settings override, then the GPU vendor's list (or the preference when the GPU is unknown), then libx264.
/// </summary>
public sealed class VideoEncoderChoice(IProcessRunner runner, ConversionOptions options, VideoEncoderChoice.IGpuProbe? gpu = null)
{
    private const string Av1 = "av1_nvenc";
    /// <summary>AV1 encoding needs NVIDIA compute capability 8.9 (Ada) or newer.</summary>
    private const double AdaCapability = 8.9;

    private static readonly Dictionary<GpuVendor, string[]> VendorLists = new()
    {
        [GpuVendor.Nvidia] = ["h264_nvenc", "hevc_nvenc", "h264_qsv", "hevc_qsv"],
        [GpuVendor.Amd] = ["h264_amf", "hevc_amf"],
        [GpuVendor.Intel] = ["h264_qsv", "hevc_qsv"],
    };

    private readonly Lock _gate = new();
    private readonly IGpuProbe _gpu = gpu ?? new RunnerGpuProbe(runner);
    private Task<string>? _chosen;

    public Task<string> GetAsync(CancellationToken cancellation)
    {
        lock (_gate)
        {
            return _chosen ??= ChooseAsync(cancellation);
        }
    }

    private async Task<string> ChooseAsync(CancellationToken cancellation)
    {
        var info = await _gpu.DetectAsync(cancellation).ConfigureAwait(false);
        return await new Ffmpeg(runner, options.Ffmpeg)
            .SelectEncoderAsync(Candidates(info), cancellation).ConfigureAwait(false);
    }

    private IReadOnlyList<string> Candidates(GpuInfo info)
    {
        var ada = info.Vendor == GpuVendor.Nvidia && info.ComputeCapability >= AdaCapability;
        IReadOnlyList<string> vendorOrder = info.Vendor is null
            ? options.Encoders ?? Array.Empty<string>()
            : VendorLists.GetValueOrDefault(info.Vendor.Value) ?? Array.Empty<string>();

        var ordered = new List<string>();
        if (options.VideoEncoder is { } chosen)
        {
            ordered.Add(chosen);
        }

        if (ada)
        {
            ordered.Add(Av1);
        }

        ordered.AddRange(vendorOrder);
        return [.. ordered.Where(encoder => encoder != Av1 || ada)];
    }

    /// <summary>The GPU maker that has an encoder list.</summary>
    public enum GpuVendor
    {
        Nvidia,
        Amd,
        Intel,
        /// <summary>A GPU with no encoder list: libx264 is used.</summary>
        Other,
    }

    /// <summary>What the GPU is. A null vendor means it could not be found, so the preference order is used.</summary>
    public sealed record GpuInfo(GpuVendor? Vendor, double? ComputeCapability);

    public interface IGpuProbe
    {
        Task<GpuInfo> DetectAsync(CancellationToken cancellation);
    }

    /// <summary>Reads the GPU through the process runner: nvidia-smi first, then the Windows video controller names.</summary>
    public sealed class RunnerGpuProbe(IProcessRunner runner) : IGpuProbe
    {
        private static readonly TimeSpan ProbeTimeout = TimeSpan.FromSeconds(30);

        public async Task<GpuInfo> DetectAsync(CancellationToken cancellation)
        {
            var smi = await runner.RunAsync(
                "nvidia-smi", ["--query-gpu=name,compute_cap", "--format=csv,noheader"], ProbeTimeout, cancellation)
                .ConfigureAwait(false);
            var first = smi.Output.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)
                .FirstOrDefault();
            if (smi.ExitCode == 0 && first is not null)
            {
                var capability = double.TryParse(first.Split(',')[^1].Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out var value)
                    ? value
                    : (double?)null;
                return new GpuInfo(GpuVendor.Nvidia, capability);
            }

            var controllers = await runner.RunAsync(
                "powershell", ["-NoProfile", "-Command", "(Get-CimInstance Win32_VideoController).Name"], ProbeTimeout, cancellation)
                .ConfigureAwait(false);
            if (controllers.ExitCode != 0 || string.IsNullOrWhiteSpace(controllers.Output))
            {
                return new GpuInfo(null, null);
            }

            var text = controllers.Output;
            var vendor = text.Contains("NVIDIA", StringComparison.OrdinalIgnoreCase) ? GpuVendor.Nvidia
                : text.Contains("AMD", StringComparison.OrdinalIgnoreCase) || text.Contains("Radeon", StringComparison.OrdinalIgnoreCase) ? GpuVendor.Amd
                : text.Contains("Intel", StringComparison.OrdinalIgnoreCase) ? GpuVendor.Intel
                : GpuVendor.Other;
            return new GpuInfo(vendor, null);
        }
    }
}
