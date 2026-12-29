using System.Globalization;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Analysis;

public static class Faces
{
    public const int Size = 640;
    private static readonly int[] Strides = [8, 16, 32];

    /// <summary>Decodes YuNet's outputs for a picture placed at the top left of a square of <see cref="Size"/>.</summary>
    public static IReadOnlyList<Region> Decode(IReadOnlyList<Tensor> outputs, int width, int height, float threshold = 0.6f)
    {
        ArgumentNullException.ThrowIfNull(outputs);
        var scale = (double)Size / Math.Max(width, height);
        var (shownWidth, shownHeight) = (width * scale, height * scale);
        var found = new List<Region>();
        for (var level = 0; level < Strides.Length; level++)
        {
            var stride = Strides[level];
            var columns = Size / stride;
            var (classes, objects, boxes) = (outputs[level].Data, outputs[level + 3].Data, outputs[level + 6].Data);
            for (var i = 0; i < classes.Length; i++)
            {
                var score = MathF.Sqrt(Math.Clamp(classes[i], 0, 1) * Math.Clamp(objects[i], 0, 1));
                if (score < threshold)
                {
                    continue;
                }

                var x = ((i % columns) + boxes[4 * i]) * stride;
                var y = ((i / columns) + boxes[(4 * i) + 1]) * stride;
                var w = MathF.Exp(boxes[(4 * i) + 2]) * stride;
                var h = MathF.Exp(boxes[(4 * i) + 3]) * stride;
                found.Add(new Region(
                    Math.Clamp(x / shownWidth, 0, 1), Math.Clamp(y / shownHeight, 0, 1),
                    Math.Clamp(w / shownWidth, 0, 1), Math.Clamp(h / shownHeight, 0, 1), score));
            }
        }

        var kept = new List<Region>();
        foreach (var face in found.OrderByDescending(f => f.Score))
        {
            if (kept.All(k => Overlap(k, face) < 0.3))
            {
                kept.Add(face);
            }
        }

        return kept;
    }

    private static double Overlap(Region a, Region b)
    {
        var width = Math.Min(a.X + (a.Width / 2), b.X + (b.Width / 2)) - Math.Max(a.X - (a.Width / 2), b.X - (b.Width / 2));
        var height = Math.Min(a.Y + (a.Height / 2), b.Y + (b.Height / 2)) - Math.Max(a.Y - (a.Height / 2), b.Y - (b.Height / 2));
        var shared = Math.Max(0, width) * Math.Max(0, height);
        return shared / ((a.Width * a.Height) + (b.Width * b.Height) - shared);
    }

    /// <summary>The MWG region structure in exiftool's notation.</summary>
    public static string Metadata(IReadOnlyList<Region> faces, int width, int height)
    {
        ArgumentNullException.ThrowIfNull(faces);
        static string N(double value) => value.ToString("0.######", CultureInfo.InvariantCulture);
        var list = string.Join(",", faces.Select(f =>
            $"{{Area={{X={N(f.X)},Y={N(f.Y)},W={N(f.Width)},H={N(f.Height)},Unit=normalized}},Type=Face}}"));
        return $"{{AppliedToDimensions={{W={width},H={height},Unit=pixel}},RegionList=[{list}]}}";
    }
}
