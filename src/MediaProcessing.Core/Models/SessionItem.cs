using System.Globalization;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Models;

public sealed record SessionItem(string Folder, string Name, MediaTags Tags, DateTime? Date, PendingMetadata Pending);
