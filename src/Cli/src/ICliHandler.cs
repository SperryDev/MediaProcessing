using MediaProcessing.Core.Models;

namespace MediaProcessing.Cli;

/// <summary>Receives a parsed command. Each method returns the process exit code.</summary>
public interface ICliHandler
{
    Task<int> Run(RunOptions options);
    Task<int> UndoRename(string destination);
    Task<int> RestoreDuplicates(string destination);
    Task<int> Rescan(string destination);
    Task<int> SyncDates(string destination);
    Task<int> Doctor();
    Task<int> Install();
}
