using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Core.Models;

public sealed record UndoResult(int Restored, IReadOnlyList<PlannedMove> Refused);
