using System.Globalization;

namespace MediaProcessing.Core.Analysis;

public static class Scores
{
    public static float[] Softmax(IReadOnlyList<float> logits)
    {
        ArgumentNullException.ThrowIfNull(logits);
        var max = logits.Max();
        var raised = logits.Select(v => MathF.Exp(v - max)).ToArray();
        var sum = raised.Sum();
        return [.. raised.Select(v => v / sum)];
    }
}
