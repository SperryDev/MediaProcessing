using System.Globalization;
using System.Text.Json;

namespace MediaProcessing.Core.Models;

public sealed record ImportItem(string Path, ImportInfo Info);
