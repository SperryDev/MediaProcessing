using System.Text.Json;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Models;

/// <summary>User settings. Unknown names and wrong types are errors, not silently ignored.</summary>
public sealed record Settings(OriginalsPolicy Originals, string? TempRoot, bool NetworkLookups, string? HomeTimeZone = null)
{
    public OutputLayout OutputLayout { get; init; } = OutputLayout.PhotoPrism;

    /// <summary>The analyses to run. Art and scene also need their model path.</summary>
    public IReadOnlyList<string> Ai { get; init; } = ["nsfw", "art", "blur", "llm"];

    public IReadOnlyDictionary<string, string> ModelPaths { get; init; } = new Dictionary<string, string>();

    public string? ModelFolder { get; init; }

    /// <summary>Video encoders in the order to try. The first that can encode on this machine is used.</summary>
    public IReadOnlyList<string> VideoEncoderPreference { get; init; } = Ffmpeg.Encoders;

    /// <summary>A video encoder tried before the rest, when it works on this machine.</summary>
    public string? VideoEncoder { get; init; }

    public AiThresholds AiThresholds { get; init; } = new();

    /// <summary>Whether delivered zips are removed when there is nobody to ask.</summary>
    public bool RemoveZipsUnattended { get; init; }

    /// <summary>Whether the service removes originals after delivery when it runs unattended. Off by default.</summary>
    public bool UnattendedRemoveOriginals { get; init; }

    /// <summary>Quality of converted pictures, 1 to 100.</summary>
    public int JpegQuality { get; init; } = 90;

    /// <summary>The NSFW detector: on/off, the confidence it needs, and the execution provider.</summary>
    public NsfwDetectorSettings NsfwDetector { get; init; } = new();

    public static Settings Default { get; } = new(OriginalsPolicy.DeleteAfterVerify, TempRoot: null, NetworkLookups: true);

    public static Settings Parse(string json)
    {
        using var document = JsonDocument.Parse(json);
        if (document.RootElement.ValueKind != JsonValueKind.Object)
        {
            throw new FormatException("Settings must be a JSON object.");
        }

        var settings = Default;
        foreach (var property in document.RootElement.EnumerateObject())
        {
            settings = property.Name switch
            {
                "originals" => settings with { Originals = ReadPolicy(property) },
                "unattendedRemoveOriginals" => settings with { UnattendedRemoveOriginals = ReadBool(property) },
                "tempRoot" => settings with { TempRoot = ReadString(property) },
                "networkLookups" => settings with { NetworkLookups = ReadBool(property) },
                "homeTimeZone" => settings with { HomeTimeZone = ReadString(property) },
                "outputLayout" => settings with { OutputLayout = ReadLayout(property) },
                "ai" => settings with { Ai = ReadAi(property) },
                "modelPaths" => settings with { ModelPaths = ReadPaths(property) },
                "modelFolder" => settings with { ModelFolder = ReadString(property) },
                "videoEncoder" => settings with { VideoEncoder = ReadEncoder(property) },
                "videoEncoderPreference" => settings with { VideoEncoderPreference = ReadEncoders(property) },
                "aiThresholds" => settings with { AiThresholds = ReadThresholds(property) },
                "removeZipsUnattended" => settings with { RemoveZipsUnattended = ReadBool(property) },
                "jpegQuality" => settings with { JpegQuality = ReadQuality(property) },
                "nsfwDetector" => settings with { NsfwDetector = ReadNsfwDetector(property) },
                _ => throw new FormatException($"Unknown setting '{property.Name}'."),
            };
        }

        return settings;
    }

    private static OriginalsPolicy ReadPolicy(JsonProperty property) => ReadString(property) switch
    {
        "delete" => OriginalsPolicy.DeleteAfterVerify,
        "keep" => OriginalsPolicy.Keep,
        "move-aside" => OriginalsPolicy.MoveAside,
        var other => throw Invalid(property, $"'{other}' is not delete, keep or move-aside"),
    };

    private static OutputLayout ReadLayout(JsonProperty property)
    {
        var text = ReadString(property);
        return Enum.GetNames<OutputLayout>().Contains(text, StringComparer.OrdinalIgnoreCase)
            ? Enum.Parse<OutputLayout>(text, ignoreCase: true)
            : throw Invalid(property, $"'{text}' is not one of {string.Join(", ", Enum.GetNames<OutputLayout>())}");
    }

    private static readonly string[] Analyses = ["nsfw", "face", "scene", "art", "outfit", "blur", "llm"];

    private static List<string> ReadAi(JsonProperty property) => ReadChoices(property, Analyses);

    private static List<string> ReadEncoders(JsonProperty property) => ReadChoices(property, Ffmpeg.Encoders);

    private static string ReadEncoder(JsonProperty property)
    {
        var name = ReadString(property);
        return Ffmpeg.Encoders.Contains(name)
            ? name
            : throw Invalid(property, $"the choices are {string.Join(", ", Ffmpeg.Encoders)}");
    }

    private static List<string> ReadChoices(JsonProperty property, IReadOnlyList<string> choices)
    {
        if (property.Value.ValueKind != JsonValueKind.Array)
        {
            throw Invalid(property, "a list expected");
        }

        return [.. property.Value.EnumerateArray().Select(v =>
            v.ValueKind == JsonValueKind.String && choices.Contains(v.GetString())
                ? v.GetString()!
                : throw Invalid(property, $"the choices are {string.Join(", ", choices)}"))];
    }

    private static Dictionary<string, string> ReadPaths(JsonProperty property) =>
        property.Value.ValueKind == JsonValueKind.Object
            ? property.Value.EnumerateObject().ToDictionary(p => p.Name, p => ReadString(p))
            : throw Invalid(property, "an object expected");

    private static AiThresholds ReadThresholds(JsonProperty property)
    {
        if (property.Value.ValueKind != JsonValueKind.Object)
        {
            throw Invalid(property, "an object expected");
        }

        var thresholds = new AiThresholds();
        foreach (var entry in property.Value.EnumerateObject())
        {
            var value = entry.Value.ValueKind == JsonValueKind.Number && entry.Value.GetDouble() is >= 0 and <= 1
                ? entry.Value.GetDouble()
                : throw Invalid(entry, "a number from 0 to 1 expected");
            thresholds = entry.Name switch
            {
                "explicit" => thresholds with { Explicit = value },
                "topless" => thresholds with { Topless = value },
                "nudeBeach" => thresholds with { NudeBeach = value },
                "suggestive" => thresholds with { Suggestive = value },
                "art" => thresholds with { Art = value },
                "artBorderline" => thresholds with { ArtBorderline = value },
                "outfit" => thresholds with { Outfit = value },
                _ => throw new FormatException($"Unknown threshold '{entry.Name}'."),
            };
        }

        return thresholds;
    }

    private static NsfwDetectorSettings ReadNsfwDetector(JsonProperty property)
    {
        if (property.Value.ValueKind != JsonValueKind.Object)
        {
            throw Invalid(property, "an object expected");
        }

        var detector = new NsfwDetectorSettings();
        foreach (var entry in property.Value.EnumerateObject())
        {
            detector = entry.Name switch
            {
                "enabled" => detector with { Enabled = ReadBool(entry) },
                "confidence" => detector with
                {
                    Confidence = entry.Value.ValueKind == JsonValueKind.Number && entry.Value.GetDouble() is >= 0 and <= 1
                        ? entry.Value.GetDouble()
                        : throw Invalid(entry, "a number from 0 to 1 expected"),
                },
                "provider" => detector with { Provider = ReadString(entry) },
                _ => throw new FormatException($"Unknown nsfwDetector setting '{entry.Name}'."),
            };
        }

        return detector;
    }

    private static int ReadQuality(JsonProperty property) =>
        property.Value.ValueKind == JsonValueKind.Number && property.Value.TryGetInt32(out var value) && value is >= 1 and <= 100
            ? value
            : throw Invalid(property, "a whole number from 1 to 100 expected");

    private static string ReadString(JsonProperty property) =>
        property.Value.ValueKind == JsonValueKind.String ? property.Value.GetString()! : throw Invalid(property, "text expected");

    private static bool ReadBool(JsonProperty property) => property.Value.ValueKind switch
    {
        JsonValueKind.True => true,
        JsonValueKind.False => false,
        _ => throw Invalid(property, "true or false expected"),
    };

    private static FormatException Invalid(JsonProperty property, string why) =>
        new($"Invalid setting '{property.Name}': {why}.");

    /// <summary>NSFW detector settings. Defaults follow docs/behaviour/ai-and-tools.md.</summary>
    public sealed record NsfwDetectorSettings
    {
        public bool Enabled { get; init; } = true;

        /// <summary>Confidence from 0 to 1 that a picture must reach to be flagged.</summary>
        public double Confidence { get; init; } = 0.5;

        /// <summary>Execution provider: auto, cpu, gpu or directml.</summary>
        public string Provider { get; init; } = "auto";
    }
}
