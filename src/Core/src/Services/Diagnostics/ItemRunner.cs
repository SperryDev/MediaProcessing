using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Diagnostics;

/// <summary>Runs one step over many items. A failing item is reported; fatal errors and cancellation end the run.</summary>
public static class ItemRunner
{
    public static void Run<T>(
        IEnumerable<T> items, string step, Action<T> action, ErrorReport report, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(items);
        ArgumentNullException.ThrowIfNull(action);
        ArgumentNullException.ThrowIfNull(report);

        foreach (var item in items)
        {
            cancellation.ThrowIfCancellationRequested();
            try
            {
                action(item);
            }
            catch (Exception ex) when (ex is not (FatalRunException or OperationCanceledException or OutOfMemoryException))
            {
                report.Add(item?.ToString() ?? "", step, ex);
            }
        }
    }
}
