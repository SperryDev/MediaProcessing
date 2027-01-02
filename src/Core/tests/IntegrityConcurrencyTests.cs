using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Dedup;

namespace MediaProcessing.Core.Tests;

public sealed class IntegrityConcurrencyTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    // Integrity checks start one process each; the peak must reach the dedup limit and never pass it.
    [Fact]
    public async Task Integrity_checks_never_run_more_processes_at_once_than_the_limit()
    {
        var files = Enumerable.Range(0, 40).Select(i =>
        {
            var path = Path.Combine(_temp.Path, $"f{i:D2}.jpg");
            File.WriteAllBytes(path, [(byte)i]);
            return path;
        }).ToList();
        var runner = new OverlapMeter();

        var broken = await new IntegrityChecker(runner).BrokenAsync(files, TestContext.Current.CancellationToken);

        Assert.Empty(broken);
        Assert.Equal(Deduplicator.ParallelLimit, runner.Peak);
    }

    private sealed class OverlapMeter : IProcessRunner
    {
        private int _running;
        private int _peak;
        private readonly TaskCompletionSource _full = new(TaskCreationOptions.RunContinuationsAsynchronously);

        public int Peak => _peak;

        public async Task<ToolResult> RunAsync(
            string fileName, IReadOnlyList<string> arguments, TimeSpan timeout, CancellationToken cancellation)
        {
            var now = Interlocked.Increment(ref _running);
            InterlockedMax(ref _peak, now);
            if (now >= Deduplicator.ParallelLimit)
            {
                _full.TrySetResult();
            }

            await _full.Task.WaitAsync(TimeSpan.FromSeconds(10), cancellation);
            await Task.Delay(5, cancellation);
            Interlocked.Decrement(ref _running);
            return new ToolResult(0, "", "");
        }

        private static void InterlockedMax(ref int target, int value)
        {
            int seen;
            do
            {
                seen = target;
                if (value <= seen)
                {
                    return;
                }
            }
            while (Interlocked.CompareExchange(ref target, value, seen) != seen);
        }
    }
}
