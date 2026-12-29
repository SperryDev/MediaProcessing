using MediaProcessing.Cli;

using var cancel = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) =>
{
    // Let the run stop between files and clean up its temp folder.
    e.Cancel = true;
    cancel.Cancel();
};

return CliApp.Invoke(args, new PipelineHandler(Console.Out, Console.Error, cancel.Token), Console.Out, Console.Error);
