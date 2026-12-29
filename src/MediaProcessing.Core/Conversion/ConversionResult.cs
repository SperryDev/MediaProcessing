using System.Globalization;

namespace MediaProcessing.Core.Conversion;

/// <summary><see cref="Delivered"/> is the file to hand on: the new one, or the source when nothing replaced it.</summary>
public sealed record ConversionResult(string Source, string Delivered, ConversionOutcome Outcome, string? Reason = null);
