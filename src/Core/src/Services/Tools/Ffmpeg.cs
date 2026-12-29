using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Tools;

/// <summary>Video conversion with a choice of encoder and progressively safer retries.</summary>
public sealed class Ffmpeg(IProcessRunner runner, string fileName)
{
    public const string SoftwareEncoder = "libx264";
    /// <summary>Every known encoder, hardware first. AV1 only encodes on newer NVIDIA cards.</summary>
    public static IReadOnlyList<string> Encoders { get; } =
        ["av1_nvenc", "h264_nvenc", "hevc_nvenc", "h264_amf", "hevc_amf", "h264_qsv", "hevc_qsv", SoftwareEncoder];

    private static readonly TimeSpan ProbeTimeout = TimeSpan.FromSeconds(30);
    private static readonly TimeSpan ConvertTimeout = TimeSpan.FromHours(2);

    private static string[] EncoderArguments(string encoder) => encoder switch
    {
        "h264_nvenc" or "hevc_nvenc" => ["-c:v", encoder, "-preset", "p7", "-cq", "19", "-b:v", "0"],
        "av1_nvenc" => ["-c:v", encoder, "-preset", "p7", "-cq", "28", "-b:v", "0"],
        "h264_amf" => ["-c:v", encoder, "-quality", "quality", "-rc", "cqp", "-qp_i", "18", "-qp_p", "20"],
        "hevc_amf" => ["-c:v", encoder, "-quality", "quality", "-rc", "cqp", "-qp_i", "20", "-qp_p", "22"],
        "h264_qsv" or "hevc_qsv" => ["-c:v", encoder, "-preset", "p1", "-b:v", "4M"],
        SoftwareEncoder => ["-c:v", encoder, "-preset", "slow", "-crf", "18"],
        _ => throw new ArgumentException($"Unknown encoder '{encoder}'.", nameof(encoder)),
    };

    public static IReadOnlyList<string> ConvertArguments(string input, string output, string encoder) =>
        Arguments(input, output, EncoderArguments(encoder), ["-c:a", "aac"]);

    /// <summary>A listed encoder may still lack its hardware, so each candidate encodes one test frame.</summary>
    public async Task<string> SelectEncoderAsync(IReadOnlyList<string> preference, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(preference);
        foreach (var encoder in preference.Where(e => e != SoftwareEncoder))
        {
            string[] probe =
            [
                "-hide_banner", "-loglevel", "error", "-f", "lavfi", "-i", "color=black:s=256x256:d=0.1",
                "-frames:v", "1", .. EncoderArguments(encoder), "-f", "null", "-",
            ];
            var result = await runner.RunAsync(fileName, probe, ProbeTimeout, cancellation).ConfigureAwait(false);
            if (result.ExitCode == 0)
            {
                return encoder;
            }
        }

        return SoftwareEncoder;
    }

    public async Task ConvertAsync(string input, string output, string encoder, CancellationToken cancellation)
    {
        string[] fast = ["-c:v", SoftwareEncoder, "-preset", "superfast", "-crf", "23"];
        IReadOnlyList<string>[] attempts =
        [
            ConvertArguments(input, output, encoder),
            Arguments(input, output, fast, ["-c:a", "aac"]),
            Arguments(input, output, fast, ["-an"]),
            ["-fflags", "+genpts", .. Arguments(input, output, fast, ["-an"])],
        ];

        var errors = "";
        foreach (var attempt in attempts)
        {
            var succeeded = false;
            try
            {
                var result = await runner.RunAsync(fileName, attempt, ConvertTimeout, cancellation).ConfigureAwait(false);
                errors = result.Errors;
                succeeded = result.ExitCode == 0 && new FileInfo(output) is { Exists: true, Length: > 0 };
            }
            finally
            {
                if (!succeeded)
                {
                    File.Delete(output);
                }
            }

            if (succeeded)
            {
                return;
            }
        }

        throw new ToolFailedException($"ffmpeg could not convert '{input}': {errors.Trim()}");
    }

    private static string[] Arguments(string input, string output, string[] video, string[] audio) =>
    [
        "-hide_banner", "-loglevel", "error", "-i", input, .. video, .. audio,
        "-map_metadata", "0", "-movflags", "+faststart", "-y", output,
    ];
}
