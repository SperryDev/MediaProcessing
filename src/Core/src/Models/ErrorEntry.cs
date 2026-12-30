using System.Collections.Concurrent;
using System.Text.Json;

namespace MediaProcessing.Core.Models;

public sealed record ErrorEntry(string Item, string Step, string Message);
