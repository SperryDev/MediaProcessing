using System.Globalization;
using System.Text.RegularExpressions;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Models;

/// <summary>One file to name, or a Live Photo still with its video.</summary>
public sealed record RenameItem(
    string Path, MediaTags Tags, string? PairedVideo = null, string Suffix = "", string? InstagramBatch = null,
    bool IsArt = false);
