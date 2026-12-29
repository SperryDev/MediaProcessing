using System.Globalization;

namespace MediaProcessing.Core.Analysis;

/// <summary>A box in fractions of the picture, centre first, as image metadata stores regions.</summary>
public sealed record Region(double X, double Y, double Width, double Height, float Score);
