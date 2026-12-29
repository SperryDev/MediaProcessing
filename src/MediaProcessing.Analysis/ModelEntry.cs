using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Analysis;

public sealed record ModelEntry(string Name, string File, Uri Url, string Sha256, string Licence);
