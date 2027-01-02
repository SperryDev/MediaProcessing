using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Rename;

namespace MediaProcessing.Core.Tests;

public sealed class RenameTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => "X:" + t.Name, t => t.Value));

    private static (string, string) Taken => ("DateTimeOriginal", "2021:06:15 10:00:00");

    private RenameItem Item(string name, params (string, string)[] tags) =>
        new(_temp.File(name, name), Tags(tags));

    private static string[] Targets(IReadOnlyList<RenameItem> items) =>
        [.. RenamePlanner.Plan(items).Select(m => Path.GetFileName(m.To))];

    [Theory]
    [InlineData("a.jpg", "Make", "Apple", "CAM_IMG_2021-06-15_001.JXL")]
    [InlineData("a.jpg", "BurstUUID", "x", "IMG_2021-06-15_001.JXL")]
    [InlineData("a.jpg", "CameraType", "1", "IMG_2021-06-15_001.JXL")]
    [InlineData("a.jpg", "Software", "scanner", "IMG_2021-06-15_001.JXL")]
    [InlineData("cm-chat-media-1.jpg", "Make", "", "IMG_2021-06-15_001.JXL")]
    [InlineData("a.jpg", "Software", "Instagram", "INSTA_IMG_2021-06-15_001.JXL")]
    [InlineData("a.jpg", "UserComment", "Screenshot", "SCREEN_SHOT_2021-06-15_001.JXL")]
    [InlineData("a.mp4", "Software", "Instagram", "INSTA_VID_2021-06-15_01.MP4")]
    public void Each_case_gets_its_prefix(string name, string tag, string value, string expected) =>
        Assert.Equal([expected], Targets([Item(name, Taken, (tag, value))]));

    [Fact]
    public void An_instagram_batch_names_the_prefix() =>
        Assert.Equal(["INSTA_ARCHIVED_POSTS_IMG_2021-06-15_001.JXL"],
            Targets([Item("a.jpg", Taken) with { InstagramBatch = "archived posts" }]));

    [Fact]
    public void A_file_without_a_date_is_named_with_its_file_time()
    {
        var item = new RenameItem(_temp.File("a.jpg"), Tags());
        System.IO.File.SetLastWriteTime(item.Path, new DateTime(2022, 3, 9, 14, 5, 0));

        Assert.Equal(["IMG_2022-03-09_001.JXL"], Targets([item]));
    }

    // A pair keeps one stem even when only its video name is taken in the folder: both files move to the next free number.
    [Fact]
    public void A_pair_whose_video_name_is_taken_moves_both_files_to_one_free_stem()
    {
        var pair = Item("p.heic", Taken) with { PairedVideo = _temp.File("p.mov") };
        var promised = Path.Combine(_temp.Path, "LIVE_2021-06-15_01.MOV");

        // The library promises the video name, not the still name: the store answers for it through isTaken.
        var moves = RenamePlanner.Plan([pair], path => path.Equals(promised, StringComparison.OrdinalIgnoreCase));

        var still = Path.GetFileNameWithoutExtension(moves[0].To);
        var video = Path.GetFileNameWithoutExtension(moves[1].To);
        Assert.Equal(still, video);
        Assert.NotEqual("LIVE_2021-06-15_01", still);
    }

    // A sidecar follows its media file to the new stem, even when the media name had to skip a taken number.
    [Fact]
    public void A_sidecar_moves_with_its_media_file_to_the_number_it_got()
    {
        var item = Item("s.jpg", Taken);
        File.WriteAllBytes(item.Path + ".xmp", [2]);
        var promised = Path.Combine(_temp.Path, "IMG_2021-06-15_001.JXL");

        var moves = RenamePlanner.Plan([item], path => path.Equals(promised, StringComparison.OrdinalIgnoreCase));

        var expected = new List<string> { "IMG_2021-06-15_001_001.JXL", "IMG_2021-06-15_001_001.JXL.xmp" };
        Assert.Equal(expected.Order(), moves.Select(m => Path.GetFileName(m.To)).Order());
    }

    [Fact]
    public void Numbers_run_per_prefix_for_stills_and_per_date_for_videos_and_pairs_share_a_name()
    {
        var pair = Item("IMG_9.heic", Taken) with { PairedVideo = _temp.File("IMG_9.mov") };

        var targets = Targets(
        [
            Item("b.jpg", ("DateTimeOriginal", "2021:06:15 11:00:00")), Item("a.jpg", Taken),
            Item("c.mp4", Taken), Item("d.mp4", ("MediaCreateDate", "2021:06:15 12:00:00"), ("Software", "Instagram")),
            pair with { Suffix = "" },
        ]);

        Assert.Equal(
            new List<string> { "LIVE_2021-06-15_01.HEIC", "LIVE_2021-06-15_01.MOV", "IMG_2021-06-15_001.JXL", "VID_2021-06-15_01.MP4",
                "IMG_2021-06-15_002.JXL", "INSTA_VID_2021-06-15_02.MP4" }
                .Order(StringComparer.Ordinal),
            targets.Order(StringComparer.Ordinal));
    }

    [Fact]
    public void A_second_run_changes_nothing_and_new_files_do_not_take_used_names()
    {
        var first = Item("IMG_2021-06-15_001.JXL", Taken);
        Assert.Empty(RenamePlanner.Plan([first]));

        var added = Item("new.jpg", Taken);

        Assert.Equal(["IMG_2021-06-15_002.JXL"], Targets([first, added]));
    }

    [Theory]
    [InlineData("Instagram", "INSTAGRAM-Art__2021-06-15_001.JXL")]
    [InlineData("Photoshop", "ART__2021-06-15_001.JXL")]
    public void Only_social_sources_name_the_art_prefix(string software, string expected) =>
        Assert.Equal([expected],
            Targets([Item("a.jpg", Taken, ("Software", software)) with { IsArt = true }]));

    [Fact]
    public void Nothing_to_name_gives_no_moves() => Assert.Empty(RenamePlanner.Plan([]));

    // Characterises the name given to a folder's files when another file already holds the first number.
    [Fact]
    public void Files_in_one_folder_skip_a_name_held_elsewhere_and_never_share_one()
    {
        var moves = RenamePlanner.Plan(
            [Item("a.jpg", Taken), Item("b.jpg", Taken)],
            path => string.Equals(Path.GetFileName(path), "IMG_2021-06-15_001.JXL", StringComparison.OrdinalIgnoreCase));

        var names = moves.Select(m => Path.GetFileName(m.To)).ToList();
        Assert.Equal(2, names.Count);
        Assert.Equal(2, names.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.DoesNotContain("IMG_2021-06-15_001.JXL", names);
    }

    [Fact]
    public void A_snapchat_photo_is_named_as_one() =>
        Assert.Equal(["SNAP_IMG_2021-06-15_001.JXL"], Targets([Item("a.jpg", Taken, ("Software", "Snapchat"))]));

    [Fact]
    public void A_live_pair_that_is_already_named_is_left_alone() =>
        Assert.Empty(RenamePlanner.Plan(
            [Item("LIVE_2021-06-15_01.HEIC", Taken) with { PairedVideo = _temp.File("LIVE_2021-06-15_01.MOV") }]));

    [Fact]
    public void A_live_pair_takes_one_name_that_is_free_for_both_files()
    {
        _temp.File("LIVE_2021-06-15_01.MOV");
        var pair = Item("a.heic", Taken) with { PairedVideo = _temp.File("a.mov") };

        Assert.Equal(["LIVE_2021-06-15_02.HEIC", "LIVE_2021-06-15_02.MOV"], Targets([pair]));
    }

    private (RenameJournal Journal, IReadOnlyList<PlannedMove> Plan) Planned()
    {
        var item = Item("a.jpg", Taken);
        _temp.File("a.xmp", "side");
        _temp.File("a.jpg.json", "google");
        return (new RenameJournal(Path.Combine(_temp.Path, "journal.jsonl")), RenamePlanner.Plan([item]));
    }

    private string[] Files() => [.. Directory.GetFiles(_temp.Path).Select(f => Path.GetFileName(f)!)
        .Where(f => f != "journal.jsonl").Order(StringComparer.Ordinal)];

    [Fact]
    public void Planning_alone_changes_nothing() 
    {
        var (_, plan) = Planned();

        Assert.Equal(3, plan.Count);
        Assert.Equal(["a.jpg", "a.jpg.json", "a.xmp"], Files());
    }

    [Fact]
    public void Undo_restores_media_and_sidecars()
    {
        var (journal, plan) = Planned();
        journal.Apply(plan);
        Assert.Equal(["IMG_2021-06-15_001.JXL", "IMG_2021-06-15_001.JXL.json", "IMG_2021-06-15_001.xmp"], Files());

        var result = journal.Undo();

        Assert.Equal((3, 0), (result.Restored, result.Refused.Count));
        Assert.Equal(["a.jpg", "a.jpg.json", "a.xmp"], Files());
    }

    [Fact]
    public void Undo_after_an_interruption_restores_what_had_moved_and_never_overwrites()
    {
        var (journal, plan) = Planned();
        // The third move fails, as if the run had stopped there.
        _temp.File(Path.GetFileName(plan[2].To), "in the way");
        Assert.Throws<IOException>(() => journal.Apply(plan));
        File.Delete(plan[2].To);
        _temp.File(Path.GetFileName(plan[0].From), "someone else");

        var result = journal.Undo();

        Assert.Equal(1, result.Restored);
        Assert.Equal([plan[0]], result.Refused);
        Assert.Equal("someone else", File.ReadAllText(plan[0].From));
        Assert.True(File.Exists(plan[0].To));
    }
}
