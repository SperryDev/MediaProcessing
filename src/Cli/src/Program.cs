using MediaProcessing.Cli;

using var cancel = new CancellationTokenSource();
Console.CancelKeyPress += (_, e) =>
{
    // Let the run stop between files and clean up its temp folder.
    e.Cancel = true;
    cancel.Cancel();
};

// A redirected input means a script or a schedule is running this, so there is nobody to ask.
var input = Console.IsInputRedirected ? null : Console.In;
return await CliApp.InvokeAsync(args, new PipelineHandler(Console.Out, Console.Error, cancel.Token, input), Console.Out, Console.Error);
