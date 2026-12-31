using System.Text.Json;

namespace MediaProcessing.Analysis;

/// <summary>
/// The art prompt embeddings (art-prompts.json, from tools/build-art-prompts.py) and the scoring that the
/// zero-shot CLIP art classifier used to do inside its own ONNX graph: the image embedding is compared with each
/// prompt, scaled, combined per group with logsumexp, and the two group scores are softmaxed. The probability
/// returned is for the "art" group.
/// </summary>
public sealed class ArtPrompts
{
    private readonly float _scale;

    private ArtPrompts(float scale, float[][] notArt, float[][] art)
    {
        _scale = scale;
        NotArt = notArt;
        Art = art;
    }

    /// <summary>Embeddings of the "not art" prompts, unit length.</summary>
    public IReadOnlyList<float[]> NotArt { get; }

    /// <summary>Embeddings of the "art" prompts, unit length.</summary>
    public IReadOnlyList<float[]> Art { get; }

    public static ArtPrompts Load()
    {
        using var stream = typeof(ArtPrompts).Assembly.GetManifestResourceStream("art-prompts.json")
            ?? throw new InvalidOperationException("The art prompts are missing from the assembly.");
        using var document = JsonDocument.Parse(stream);
        var root = document.RootElement;
        return new(
            root.GetProperty("scale").GetSingle(),
            Rows(root.GetProperty("notArt")),
            Rows(root.GetProperty("art")));
    }

    /// <summary>The probability of the "art" group for one CLIP image embedding (any length, not normalised).</summary>
    public float ArtProbability(ReadOnlySpan<float> embedding)
    {
        var norm = MathF.Sqrt(embedding.ToArray().Sum(v => v * v));
        if (norm == 0)
        {
            throw new ArgumentException("The image embedding is all zeros.", nameof(embedding));
        }

        var unit = embedding.ToArray().Select(v => v / norm).ToArray();
        var notArt = LogSumExp(NotArt, unit);
        var art = LogSumExp(Art, unit);
        return (float)(1 / (1 + Math.Exp(notArt - art)));
    }

    private double LogSumExp(IReadOnlyList<float[]> group, float[] unit)
    {
        var scores = group.Select(row => (double)_scale * Dot(row, unit)).ToArray();
        var max = scores.Max();
        return max + Math.Log(scores.Sum(s => Math.Exp(s - max)));
    }

    private static double Dot(float[] a, float[] b)
    {
        var sum = 0.0;
        for (var i = 0; i < a.Length; i++)
        {
            sum += (double)a[i] * b[i];
        }

        return sum;
    }

    private static float[][] Rows(JsonElement array) =>
        [.. array.EnumerateArray().Select(row => row.EnumerateArray().Select(v => v.GetSingle()).ToArray())];
}
