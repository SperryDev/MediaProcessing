using System.Text.Json;

namespace MediaProcessing.Core.Models;

public sealed record UndoResult(int Restored, IReadOnlyList<PlannedMove> Refused);
