using System.Text.Json;

namespace MediaProcessing.Core.Models;

public sealed record ModelEntry(string Name, string File, Uri Url, string Sha256, string Licence);
