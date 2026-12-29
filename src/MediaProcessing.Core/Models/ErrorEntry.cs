using System.Collections.Concurrent;
using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Core.Models;

public sealed record ErrorEntry(string Item, string Step, string Message);
