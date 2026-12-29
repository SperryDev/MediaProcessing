namespace MediaProcessing.Core.Models;

/// <summary>The score a finding needs before it is written, from 0 to 1.</summary>
public sealed record AiThresholds
{
    public double Explicit { get; init; } = 0.5;
    public double Topless { get; init; } = 0.5;
    public double NudeBeach { get; init; } = 0.5;
    public double Suggestive { get; init; } = 0.65;
    public double Art { get; init; } = 0.6;

    /// <summary>From here up to <see cref="Art"/> a picture is only marked as borderline.</summary>
    public double ArtBorderline { get; init; } = 0.45;

    public double Outfit { get; init; } = 0.45;
}
