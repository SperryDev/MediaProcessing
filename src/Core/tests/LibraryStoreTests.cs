using System.Diagnostics;
using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Tests;

public sealed class LibraryStoreTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private LibraryStore Open() => LibraryStore.Open(Path.Combine(_temp.Path, "out"));

    [Fact]
    public void A_finished_step_stays_finished_after_reopening()
    {
        using (var store = Open())
        {
            store.Track("in/a.jpg", 10, DateTime.UnixEpoch);
            store.CompleteStep("in/a.jpg", "repair");
        }

        using var reopened = Open();
        reopened.Track("in/a.jpg", 10, DateTime.UnixEpoch);

        Assert.True(reopened.IsStepDone("in/a.jpg", "repair"));
        Assert.False(reopened.IsStepDone("in/a.jpg", "rename"));
    }

    [Theory]
    [InlineData(11, 0)]
    [InlineData(10, 1)]
    public void A_changed_source_is_processed_again(long size, int seconds)
    {
        using var store = Open();
        store.Track("in/a.jpg", 10, DateTime.UnixEpoch);
        store.CompleteStep("in/a.jpg", "repair");

        store.Track("in/a.jpg", size, DateTime.UnixEpoch.AddSeconds(seconds));

        Assert.False(store.IsStepDone("in/a.jpg", "repair"));
    }

    [Fact]
    public void A_move_is_journaled_and_never_overwrites()
    {
        using var store = Open();
        var from = _temp.File("in/a.jpg", "new");
        var existing = _temp.File("out/a.jpg", "old");

        Assert.Throws<IOException>(() => store.Move(from, existing));

        Assert.Equal("old", File.ReadAllText(existing));
        Assert.True(File.Exists(from));
    }

    [Theory]
    [InlineData(true, false)]   // killed before the move
    [InlineData(false, true)]   // killed after the move, before the commit
    [InlineData(true, true)]    // killed after a cross volume copy, before the source was removed
    public void Recovery_reports_an_interrupted_move_and_changes_no_file(bool sourceExists, bool targetExists)
    {
        var from = Path.Combine(_temp.Path, "in", "a.jpg");
        var to = Path.Combine(_temp.Path, "out", "b", "a.jpg");
        if (sourceExists) { _temp.File("in/a.jpg", "data"); }
        if (targetExists) { _temp.File("out/b/a.jpg", "data"); }
        using (var store = Open())
        {
            store.PlanMove(from, to);
        }

        using var reopened = Open();
        var reported = reopened.InterruptedMoves();

        Assert.Equal(new PlannedMove(from, to), Assert.Single(reported));
        Assert.Equal(sourceExists, File.Exists(from));
        Assert.Equal(targetExists, File.Exists(to));
    }

    [Fact]
    public void Recovery_reports_a_move_whose_two_files_differ_and_keeps_both()
    {
        var from = _temp.File("in/a.jpg", "mine");
        var to = _temp.File("out/a.jpg", "other");
        using var store = Open();
        store.PlanMove(from, to);

        var reported = Assert.Single(store.InterruptedMoves());

        Assert.Equal(from, reported.From);
        Assert.Equal(("mine", "other"), (File.ReadAllText(from), File.ReadAllText(to)));
    }

    [Fact]
    public void A_pending_move_whose_target_holds_the_bytes_is_adopted_not_delivered_again()
    {
        var dead = Path.Combine(_temp.Path, "staged", "gone.jpg");
        var to = _temp.File("out/b/a.jpg", "data");
        var hash = new FileHashFingerprinter().Fingerprint(to, TestContext.Current.CancellationToken).ContentHash;
        using var store = Open();
        store.PlanMove(dead, to);

        Assert.True(store.PendingByContent().TryGetValue(hash, out var pending));
        store.AdoptPendingMove(pending, "b/a.jpg", new Fingerprint(hash));

        Assert.Empty(store.InterruptedMoves());
        Assert.NotNull(store.FindByContentHash(hash));
    }

    [Fact]
    public void A_locked_destination_refuses_a_second_run()
    {
        using var first = Open();

        Assert.Throws<DestinationLockedException>(() => Open());
    }

    [Fact]
    public void Rescan_reads_a_library_without_changing_it()
    {
        var file = _temp.File("out/library/2021/a.jpg", "picture");
        var stamp = File.GetLastWriteTimeUtc(file);
        using var store = Open();

        var count = store.Rescan(new FileHashFingerprinter(), TestContext.Current.CancellationToken);

        Assert.Equal(1, count);
        Assert.Equal(("picture", stamp), (File.ReadAllText(file), File.GetLastWriteTimeUtc(file)));
        Assert.True(store.IsNameReserved("library/2021/a.jpg"));
        var duplicate = new FileHashFingerprinter().Fingerprint(_temp.File("in/copy.jpg", "picture"), TestContext.Current.CancellationToken);
        Assert.Equal("library/2021/a.jpg", store.FindByContentHash(duplicate.ContentHash));
    }

    [Fact]
    public void Rescan_keeps_perceptual_data()
    {
        _temp.File("out/a.jpg");
        using var store = Open();

        store.Rescan(new StubFingerprinter(new Fingerprint("c", 42UL, [0.5f, 0.25f])), TestContext.Current.CancellationToken);

        var stored = store.GetFingerprint("a.jpg")!;
        Assert.Equal(42UL, stored.PerceptualHash);
        Assert.Equal([0.5f, 0.25f], stored.Histogram!);
    }

    [Fact]
    public void A_hundred_thousand_records_stay_fast()
    {
        using var store = Open();
        var insert = Stopwatch.StartNew();
        store.InTransaction(() =>
        {
            for (var i = 0; i < 100_000; i++)
            {
                store.Track($"in/{i}.jpg", i, DateTime.UnixEpoch);
            }
        });
        insert.Stop();

        var query = Stopwatch.StartNew();
        for (var i = 0; i < 1000; i++)
        {
            store.IsStepDone($"in/{i * 97}.jpg", "repair");
        }

        Assert.True(insert.Elapsed < TimeSpan.FromSeconds(30), $"insert took {insert.Elapsed}");
        Assert.True(query.Elapsed.TotalMilliseconds / 1000 < 5, $"1000 queries took {query.Elapsed}");
    }

    private sealed class StubFingerprinter(Fingerprint value) : IFileFingerprinter
    {
        public Fingerprint Fingerprint(string path, CancellationToken cancellation) => value;
    }
}
