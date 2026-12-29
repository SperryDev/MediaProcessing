using System.Globalization;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Exports;

/// <summary>Files of one export under one root, with the archives they came from and what was wrong.</summary>
public sealed record ImportPlan(string Root, IReadOnlyList<ImportItem> Items)
{
    public string? Gallery { get; init; }
    public IReadOnlyList<(string Zip, ZipResult Result)> Archives { get; init; } = [];
    public IReadOnlyList<(string Item, string Problem)> Problems { get; init; } = [];
}
