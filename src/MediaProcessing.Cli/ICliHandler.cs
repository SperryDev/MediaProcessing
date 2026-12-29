using MediaProcessing.Core;

namespace MediaProcessing.Cli;

/// <summary>Receives a parsed command. Each method returns the process exit code.</summary>
public interface ICliHandler
{
    int Run(RunOptions options);
    int UndoRename(string destination);
    int RestoreDuplicates(string destination);
    int Rescan(string destination);
    int Doctor();
    int Install();
}

public static class ExitCodes
{
    public const int Success = 0;
    public const int Failed = 1;
    public const int Usage = 2;
    public const int Cancelled = 130;
}
