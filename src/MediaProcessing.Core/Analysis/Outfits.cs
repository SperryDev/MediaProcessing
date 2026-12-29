using System.Globalization;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Analysis;

public static class Outfits
{
    private static readonly int[] Clothing = [4, 5, 6, 7, 8, 17];

    /// <summary>Scores a [1, 18, height, width] segmentation.</summary>
    public static (double Score, IReadOnlyList<string> Flags) Classify(
        Tensor output, bool portrait, double? faceHeight, string fileName)
    {
        ArgumentNullException.ThrowIfNull(output);
        ArgumentNullException.ThrowIfNull(fileName);
        var (classes, pixels) = (output.Shape[1], output.Shape[2] * output.Shape[3]);
        var counts = new int[classes];
        for (var pixel = 0; pixel < pixels; pixel++)
        {
            var best = 0;
            for (var c = 1; c < classes; c++)
            {
                if (output.Data[(c * pixels) + pixel] > output.Data[(best * pixels) + pixel])
                {
                    best = c;
                }
            }

            counts[best]++;
        }

        var fraction = (double)Clothing.Sum(c => counts[c]) / pixels;
        var flags = new List<string>();
        var score = Math.Min(1, fraction * 4);
        // Without visible clothing a file name or shape says nothing about an outfit.
        if (fraction <= 0.05)
        {
            return (score, flags);
        }

        if (counts[12] + counts[13] > 0 || faceHeight < 0.4)
        {
            flags.Add("full-body");
        }

        if (counts[8] + counts[17] > 0)
        {
            flags.Add("dressed-up");
        }

        score += (portrait ? 0.05 : 0) + (faceHeight < 0.4 ? 0.05 : 0);
        if (fileName.Contains("mirror", StringComparison.OrdinalIgnoreCase) || fileName.Contains("selfie", StringComparison.OrdinalIgnoreCase))
        {
            score += 0.08;
            flags.Add("mirror-selfie");
        }

        return (Math.Min(1, score), flags);
    }
}
