using MediaProcessing.Controller;

namespace MediaProcessing.Service.Tests;

public sealed class WatchTrackerTests
{
    private static readonly TimeSpan Settle = TimeSpan.FromMinutes(5);

    private DateTimeOffset _now = new(2027, 1, 1, 12, 0, 0, TimeSpan.Zero);
    private readonly HashSet<string> _incomplete = [];

    private WatchTracker NewTracker() => new(Settle, () => _now, path => !_incomplete.Contains(path));

    [Fact]
    public void A_file_still_growing_is_not_released_until_it_has_been_quiet_for_the_settle_time()
    {
        var tracker = NewTracker();
        tracker.Observe("in/IMG_1.jpg", 10);
        _now += TimeSpan.FromMinutes(4);
        tracker.Observe("in/IMG_1.jpg", 20);
        _now += TimeSpan.FromMinutes(4);
        Assert.Empty(tracker.TakeSettledGroups());

        _now += TimeSpan.FromMinutes(1) + TimeSpan.FromSeconds(1);

        var group = Assert.Single(tracker.TakeSettledGroups());
        Assert.Equal(["in/IMG_1.jpg"], group);
    }

    [Fact]
    public void A_live_photo_pair_arriving_minutes_apart_is_one_group()
    {
        var tracker = NewTracker();
        tracker.Observe("in/IMG_2.HEIC", 1);
        _now += TimeSpan.FromMinutes(3);
        tracker.Observe("in/IMG_2.MOV", 1);
        _now += TimeSpan.FromMinutes(4);
        Assert.Empty(tracker.TakeSettledGroups());

        _now += TimeSpan.FromMinutes(1) + TimeSpan.FromSeconds(1);

        var group = Assert.Single(tracker.TakeSettledGroups());
        Assert.Equal(2, group.Count);
    }

    [Fact]
    public void A_zip_is_released_only_when_its_central_directory_reads()
    {
        var tracker = NewTracker();
        _incomplete.Add("in/pics.zip");
        tracker.Observe("in/pics.zip", 1);
        _now += TimeSpan.FromMinutes(6);
        Assert.Empty(tracker.TakeSettledGroups());

        _incomplete.Remove("in/pics.zip");

        var group = Assert.Single(tracker.TakeSettledGroups());
        Assert.Equal(["in/pics.zip"], group);
    }

    [Fact]
    public void An_overflow_asks_for_a_full_rescan_once()
    {
        var tracker = NewTracker();

        tracker.Overflow();

        Assert.True(tracker.TakeRescanRequest());
        Assert.False(tracker.TakeRescanRequest());
    }
}
