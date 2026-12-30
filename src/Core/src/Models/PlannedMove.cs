using System.Runtime.InteropServices;
using Microsoft.Data.Sqlite;

namespace MediaProcessing.Core.Models;

public sealed record PlannedMove(string From, string To);
