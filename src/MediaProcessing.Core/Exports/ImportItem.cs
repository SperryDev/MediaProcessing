using System.Globalization;
using System.Text.Json;

namespace MediaProcessing.Core.Exports;

public sealed record ImportItem(string Path, ImportInfo Info);
