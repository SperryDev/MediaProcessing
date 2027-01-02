using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;

namespace MediaProcessing.Core.Tests;

public sealed class LivePhotoPairingTests
{
    private static readonly DateTime Moment = new(2021, 5, 6, 7, 8, 9);

    [Fact]
    public void The_same_content_id_pairs_inside_each_folder_that_holds_one_of_each()
    {
        var groups = LivePhotoPairing.Group(
        [
            Still(@"a\IMG1.HEIC", "X"), Video(@"a\IMG1.MOV", "X"),
            Still(@"b\IMG2.HEIC", "X"), Video(@"b\IMG2.MOV", "X"),
        ]);

        Assert.Equal(
            [(@"a\IMG1.HEIC", @"a\IMG1.MOV", "uuid"), (@"b\IMG2.HEIC", @"b\IMG2.MOV", "uuid")],
            groups.Select(Summary));
    }

    // Worst case for the lookups: every id is distinct, many videos have no still, and the times spread over many
    // folders. The bound is generous so it does not flake; it catches a return to the quadratic scan.
    [Fact]
    public void Many_unmatched_videos_and_stills_pair_in_bounded_time()
    {
        const int count = 4000;
        var items = new List<MediaItem>(count * 2);
        for (var i = 0; i < count; i++)
        {
            var folder = $"f{i % 400}";
            items.Add(Still($@"{folder}\S{i}.HEIC", $"S{i}", Moment.AddMinutes(i)));
            items.Add(Video($@"{folder}\V{i}.MOV", $"V{i}", Moment.AddMinutes(i + 1000), stillTime: true));
        }

        var clock = System.Diagnostics.Stopwatch.StartNew();
        var groups = LivePhotoPairing.Group(items);
        clock.Stop();

        Assert.Equal(count * 2, groups.Count);
        Assert.True(clock.Elapsed < TimeSpan.FromSeconds(20), $"took {clock.Elapsed}");
    }

    [Fact]
    public void Conflicting_content_ids_block_a_name_match()
    {
        var groups = LivePhotoPairing.Group(
        [
            Still(@"a\IMG.JPG", "A"), Video(@"a\IMG.MOV", "B"),
        ]);

        Assert.Equal([(@"a\IMG.JPG", null, ""), (@"a\IMG.MOV", null, "")], groups.Select(Summary));
    }

    [Fact]
    public void Two_stills_within_five_seconds_of_a_video_block_a_time_match()
    {
        var groups = LivePhotoPairing.Group(
        [
            Video(@"a\V.MOV", null, Moment, stillTime: true),
            Still(@"a\s1.JPG", null, Moment.AddSeconds(1)),
            Still(@"a\s2.JPG", null, Moment.AddSeconds(2)),
        ]);

        Assert.Equal(3, groups.Count);
        Assert.All(groups, g => Assert.Equal("", g.MatchedBy));
    }

    [Fact]
    public void A_still_taken_by_name_is_not_reused_by_time()
    {
        var groups = LivePhotoPairing.Group(
        [
            Still(@"a\P.JPG", null, Moment), Video(@"a\P.MOV"),
            Video(@"a\Z.MOV", null, Moment, stillTime: true),
        ]);

        Assert.Equal(
            [(@"a\P.JPG", @"a\P.MOV", "name"), (@"a\Z.MOV", null, "")],
            groups.Select(Summary));
    }

    [Fact]
    public void Output_lists_pairs_first_then_singles_in_path_order()
    {
        var groups = LivePhotoPairing.Group(
        [
            Still(@"b\z.JPG"), Still(@"a\m.JPG"), Video(@"a\m.MOV"), Still(@"a\a.PNG"),
        ]);

        Assert.Equal(
            [(@"a\m.JPG", @"a\m.MOV", "name"), (@"a\a.PNG", null, ""), (@"b\z.JPG", null, "")],
            groups.Select(Summary));
    }

    [Fact]
    public void Content_ids_match_case_sensitively()
    {
        var groups = LivePhotoPairing.Group(
        [
            Still(@"a\one.HEIC", "abc"), Video(@"a\two.MOV", "ABC"),
        ]);

        Assert.Equal([(@"a\one.HEIC", null, ""), (@"a\two.MOV", null, "")], groups.Select(Summary));
    }

    private static (string Primary, string? Video, string MatchedBy) Summary(MediaGroup group) =>
        (group.Primary.Path, group.Video?.Path, group.MatchedBy);

    private static MediaItem Still(string path, string? id = null, DateTime? time = null) =>
        new(path, 1, id, time);

    private static MediaItem Video(string path, string? id = null, DateTime? time = null, bool stillTime = false) =>
        new(path, 1, id, time, stillTime);
}
