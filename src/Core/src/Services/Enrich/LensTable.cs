using System.Globalization;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Services.Enrich;

/// <summary>The lens of an Apple camera that did not record one.</summary>
public static class LensTable
{
    public sealed record Lens(
        string Model, string Camera, double Megapixels, double? FocalLength, string Aperture, string Name)
    {
        public string? Info => FocalLength is { } f
            ? string.Create(CultureInfo.InvariantCulture, $"{f} {f} {Aperture} {Aperture}")
            : null;
    }

    private static readonly Lens[] Lenses =
    [
        new("iPhone 4", "back-wide", 5, 3.85, "2.8", "iPhone 4 back camera 3.85mm f/2.8"),
        new("iPhone 4", "front", 0.3, null, "2.8", "iPhone 4 front camera f/2.8"),
        new("iPhone 8", "back-wide", 12, 4.0, "1.8", "iPhone 8 back camera 4.0mm f/1.8"),
        new("iPhone 8", "front", 7, 2.87, "2.2", "iPhone 8 front camera 2.87mm f/2.2"),
        new("iPhone 8 Plus", "back-wide", 12, 3.99, "1.8", "iPhone 8 Plus back dual camera 3.99mm f/1.8"),
        new("iPhone 8 Plus", "back-tele", 12, 6.6, "2.8", "iPhone 8 Plus back dual camera 6.6mm f/2.8"),
        new("iPhone 8 Plus", "front", 7, 2.87, "2.2", "iPhone 8 Plus front camera 2.87mm f/2.2"),
        new("iPhone X", "back-wide", 12, 4.0, "1.8", "iPhone X back dual camera 4mm f/1.8"),
        new("iPhone X", "back-tele", 12, 6.0, "2.4", "iPhone X back dual camera 6mm f/2.4"),
        new("iPhone X", "front", 7, 2.87, "2.2", "iPhone X front camera 2.87mm f/2.2"),
        new("iPhone 11", "back-wide", 12, 4.25, "1.8", "iPhone 11 back dual wide camera 4.25mm f/1.8"),
        new("iPhone 11", "back-ultrawide", 12, 1.54, "2.4", "iPhone 11 back dual ultrawide camera 1.54mm f/2.4"),
        new("iPhone 11", "front", 12, 2.71, "2.2", "iPhone 11 front camera 2.71mm f/2.2"),
        new("iPhone 11 Pro", "back-wide", 12, 4.25, "1.8", "iPhone 11 Pro back triple camera 4.25mm f/1.8"),
        new("iPhone 11 Pro", "back-tele", 12, 6.0, "2.0", "iPhone 11 Pro back triple camera 6mm f/2.0"),
        new("iPhone 11 Pro", "back-ultrawide", 12, 1.54, "2.4", "iPhone 11 Pro back triple camera 1.54mm f/2.4"),
        new("iPhone 11 Pro", "front", 12, 2.71, "2.2", "iPhone 11 Pro front camera 2.71mm f/2.2"),
        new("iPhone 12", "back-wide", 12, 4.2, "1.6", "iPhone 12 back dual wide camera 4.2mm f/1.6"),
        new("iPhone 12", "back-ultrawide", 12, 1.55, "2.4", "iPhone 12 back dual ultrawide camera 1.55mm f/2.4"),
        new("iPhone 12", "front", 12, 2.71, "2.2", "iPhone 12 front camera 2.71mm f/2.2"),
        new("iPhone 12 Pro", "back-wide", 12, 4.2, "1.6", "iPhone 12 Pro back triple camera 4.2mm f/1.6"),
        new("iPhone 12 Pro", "back-tele", 12, 6.5, "2.0", "iPhone 12 Pro back triple camera 6.5mm f/2.0"),
        new("iPhone 12 Pro", "back-ultrawide", 12, 1.55, "2.4", "iPhone 12 Pro back triple camera 1.55mm f/2.4"),
        new("iPhone 12 Pro", "front", 12, 2.71, "2.2", "iPhone 12 Pro front camera 2.71mm f/2.2"),
        new("iPhone 13", "back-wide", 12, 5.1, "1.6", "iPhone 13 back dual wide camera 5.1mm f/1.6"),
        new("iPhone 13", "back-ultrawide", 12, 1.55, "2.4", "iPhone 13 back dual ultrawide camera 1.55mm f/2.4"),
        new("iPhone 13", "front", 12, 2.71, "2.2", "iPhone 13 front camera 2.71mm f/2.2"),
        new("iPhone 13 Pro", "back-wide", 12, 5.7, "1.5", "iPhone 13 Pro back triple camera 5.7mm f/1.5"),
        new("iPhone 13 Pro", "back-tele", 12, 7.7, "2.8", "iPhone 13 Pro back triple camera 7.7mm f/2.8"),
        new("iPhone 13 Pro", "back-ultrawide", 12, 1.57, "1.8", "iPhone 13 Pro back triple camera 1.57mm f/1.8"),
        new("iPhone 13 Pro", "front", 12, 2.71, "2.2", "iPhone 13 Pro front camera 2.71mm f/2.2"),
        new("iPhone 14", "back-wide", 12, 5.1, "1.5", "iPhone 14 back dual wide camera 5.1mm f/1.5"),
        new("iPhone 14", "back-ultrawide", 12, 1.55, "2.4", "iPhone 14 back dual ultrawide camera 1.55mm f/2.4"),
        new("iPhone 14", "front", 12, 2.71, "1.9", "iPhone 14 front camera 2.71mm f/1.9"),
        new("iPhone 14 Pro", "back-wide", 48, 6.86, "1.78", "iPhone 14 Pro back triple camera 6.86mm f/1.78"),
        new("iPhone 14 Pro", "back-tele", 12, 9.0, "2.8", "iPhone 14 Pro back triple camera 9mm f/2.8"),
        new("iPhone 14 Pro", "back-ultrawide", 12, 2.22, "2.2", "iPhone 14 Pro back triple camera 2.22mm f/2.2"),
        new("iPhone 14 Pro", "front", 12, 2.71, "1.9", "iPhone 14 Pro front camera 2.71mm f/1.9"),
        new("iPhone 15", "back-wide", 48, 6.86, "1.6", "iPhone 15 back dual wide camera 6.86mm f/1.6"),
        new("iPhone 15", "back-ultrawide", 12, 2.22, "2.4", "iPhone 15 back dual ultrawide camera 2.22mm f/2.4"),
        new("iPhone 15", "front", 12, 2.71, "1.9", "iPhone 15 front camera 2.71mm f/1.9"),
        new("iPhone 15 Pro", "back-wide", 48, 6.765, "1.78", "iPhone 15 Pro back triple camera 6.765mm f/1.78"),
        new("iPhone 15 Pro", "back-tele", 12, 9.0, "2.8", "iPhone 15 Pro back triple camera 9mm f/2.8"),
        new("iPhone 15 Pro", "back-ultrawide", 12, 2.22, "2.2", "iPhone 15 Pro back triple camera 2.22mm f/2.2"),
        new("iPhone 15 Pro", "front", 12, 2.71, "1.9", "iPhone 15 Pro front camera 2.71mm f/1.9"),
        new("iPhone 16", "back-wide", 48, 6.765, "1.6", "iPhone 16 back dual wide camera 6.765mm f/1.6"),
        new("iPhone 16", "back-ultrawide", 12, 2.22, "2.2", "iPhone 16 back dual ultrawide camera 2.22mm f/2.2"),
        new("iPhone 16", "front", 12, 2.71, "1.9", "iPhone 16 front camera 2.71mm f/1.9"),
        new("iPhone 16 Pro", "back-wide", 48, 6.765, "1.78", "iPhone 16 Pro back triple camera 6.765mm f/1.78"),
        new("iPhone 16 Pro", "back-tele", 12, 9.0, "2.8", "iPhone 16 Pro back triple camera 9mm f/2.8"),
        new("iPhone 16 Pro", "back-ultrawide", 12, 2.22, "2.2", "iPhone 16 Pro back triple camera 2.22mm f/2.2"),
        new("iPhone 16 Pro", "front", 12, 2.71, "1.9", "iPhone 16 Pro front camera 2.71mm f/1.9"),
    ];

    /// <summary>
    /// The sensor closest in focal length (within 1 mm), else the one whose resolution clearly matches.
    /// Null when the model is unknown or more than one sensor fits.
    /// </summary>
    public static Lens? Find(string? make, string? model, double? focalLength, long? pixels)
    {
        var sensors = make == "Apple" ? Lenses.Where(l => l.Model == model).ToList() : [];
        if (sensors.Count < 2)
        {
            return sensors.FirstOrDefault();
        }

        if (focalLength is { } focal && sensors.Where(s => s.FocalLength is { } f && Math.Abs(f - focal) <= 1)
            .MinBy(s => Math.Abs(s.FocalLength!.Value - focal)) is { } near)
        {
            return near;
        }

        if (pixels is not > 0)
        {
            return null;
        }

        var byDistance = sensors.OrderBy(s => Math.Abs((s.Megapixels * 1_000_000) - pixels.Value)).ToList();
        var first = Math.Abs((byDistance[0].Megapixels * 1_000_000) - pixels.Value);
        var second = Math.Abs((byDistance[1].Megapixels * 1_000_000) - pixels.Value);
        return first == 0 || (second > 0 && (second - first) / second >= 0.1) ? byDistance[0] : null;
    }
}
