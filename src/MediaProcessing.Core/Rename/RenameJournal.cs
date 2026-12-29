using System.Text.Json;
using MediaProcessing.Core.Input;
using MediaProcessing.Core.Storage;

namespace MediaProcessing.Core.Rename;

public sealed record UndoResult(int Restored, IReadOnlyList<PlannedMove> Refused);

/// <summary>Records each rename before making it, so that it can be undone even after a crash.</summary>
public sealed class RenameJournal(string path)
{
    public void Apply(IReadOnlyList<PlannedMove> moves)
    {
        ArgumentNullException.ThrowIfNull(moves);
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        foreach (var move in moves)
        {
            File.AppendAllText(path, JsonSerializer.Serialize(move) + "\n");
            SafeFile.Move(move.From, move.To);
        }
    }

    /// <summary>Moves files back, newest first. A move whose old name is taken again is left alone and reported.</summary>
    public UndoResult Undo()
    {
        var restored = 0;
        var refused = new List<PlannedMove>();
        foreach (var line in File.ReadAllLines(path).Reverse())
        {
            if (JsonSerializer.Deserialize<PlannedMove>(line) is not { } move || !File.Exists(move.To))
            {
                continue;
            }

            if (File.Exists(move.From))
            {
                // Both names exist, so which file is ours is unknown. Leave both and report it.
                refused.Add(move);
                continue;
            }

            SafeFile.Move(move.To, move.From);
            restored++;
        }

        return new UndoResult(restored, refused);
    }
}
