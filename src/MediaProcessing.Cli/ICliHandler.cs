using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>Receives a parsed command. Each method returns the process exit code.</summary>
public interface ICliHandler
{
    int Run(RunOptions options);
    int UndoRename(string destination);
    int RestoreDuplicates(string destination);
    int Rescan(string destination);
    int SyncDates(string destination);
    int Doctor();
    int Install();
}
