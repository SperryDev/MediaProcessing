using System.IO.Compression;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Input;
using MediaProcessing.Core.Services.Storage;

namespace MediaProcessing.Core.Tests;

public sealed class InputTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private static MediaItem Item(string path, string? id = null, long size = 1, int? second = null, bool still = false) =>
        new(path, size, id, second is { } s ? new DateTime(2021, 1, 1, 0, 0, s) : null, still);

    private static (string Image, string Video, string By)[] Pairs(params MediaItem[] items) =>
        [.. LivePhotoPairing.Group(items).Where(g => g.Video is not null)
            .Select(g => (g.Primary.Path, g.Video!.Path, g.MatchedBy))];

    [Fact]
    public void Matching_content_ids_pair_files_with_different_names() =>
        Assert.Equal([(@"a\one.heic", @"a\two.mov", "uuid")], Pairs(Item(@"a\one.heic", "X"), Item(@"a\two.mov", "X")));

    [Fact]
    public void An_ambiguous_content_id_pairs_nothing_by_id() =>
        Assert.Empty(Pairs(Item(@"a\1.heic", "X"), Item(@"a\2.heic", "X"), Item(@"a\3.mov", "X")));

    [Fact]
    public void The_same_name_in_two_folders_pairs_within_each_folder() =>
        Assert.Equal(
            [(@"a\IMG.jpg", @"a\IMG.mov", "name"), (@"b\IMG.jpg", @"b\IMG (1).mov", "name")],
            Pairs(Item(@"a\IMG.jpg"), Item(@"b\IMG.jpg"), Item(@"a\IMG.mov"), Item(@"b\IMG (1).mov")));

    [Theory]
    [InlineData(4, true, 1)]
    [InlineData(6, true, 0)]
    [InlineData(4, false, 0)]
    public void An_orphan_video_pairs_by_capture_time(int second, bool still, int expected) =>
        Assert.Equal(expected, Pairs(Item(@"a\x.jpg", second: 0), Item(@"a\y.mov", second: second, still: still)).Length);

    [Fact]
    public void A_pair_stays_in_one_chunk_and_an_oversized_file_gets_its_own()
    {
        var groups = LivePhotoPairing.Group(
        [
            Item("big.mp4", size: 500), Item("a.jpg", size: 60), Item("IMG.jpg", size: 30), Item("IMG.mov", size: 30),
        ]);

        var chunks = Chunker.Split(groups, maxBytes: 100);

        Assert.All(chunks, c => Assert.True(c.Count == 1 || c.Sum(g => g.Size) <= 100));
        Assert.Equal(3, chunks.Count);
        Assert.Contains(chunks, c => c.Count == 1 && c[0].Primary.Path == "big.mp4");
        Assert.Contains(chunks, c => c.Any(g => g.Primary.Path == "IMG.jpg" && g.Video?.Path == "IMG.mov"));
    }

    [Fact]
    public void Reserved_names_stay_unique_across_chunks_and_against_the_disk()
    {
        _temp.File("a.jpg", "x");
        var names = new NameReservations();

        var first = names.Reserve(_temp.Path, "a.jpg");
        var second = names.Reserve(_temp.Path, "A.JPG");

        Assert.Equal(("a_001.jpg", "A_002.JPG"), (Path.GetFileName(first), Path.GetFileName(second)));
    }

    private SourceOutcome Delivered(string name, bool succeeded = true, bool committed = true, string? deliveredText = null)
    {
        var source = _temp.File(Path.Combine("source", name), "picture");
        var output = _temp.File(Path.Combine("dest", name), deliveredText ?? "staged");
        var staged = _temp.File(Path.Combine("staged", name), "staged");
        var print = new FileHashFingerprinter().Fingerprint(staged);
        return new SourceOutcome(source, output, new FileInfo(staged).Length, print.ContentHash, succeeded, committed);
    }

    [Fact]
    public void A_source_is_removed_only_when_everything_is_verified()
    {
        var good = Delivered("good.jpg");
        var lateFailure = Delivered("late.jpg", succeeded: false);
        var uncommitted = Delivered("uncommitted.jpg", committed: false);
        var changed = Delivered("changed.jpg", deliveredText: "truncat");
        var unsupported = _temp.File(@"source\notes.txt", "keep me");

        var removed = SourceRemoval.Apply(
            [good, lateFailure, uncommitted, changed], OriginalsPolicy.DeleteAfterVerify, moveAsideRoot: null, sourceRoot: null);

        Assert.Equal([good.Source], removed);
        Assert.False(File.Exists(good.Source));
        Assert.All(new[] { lateFailure.Source, uncommitted.Source, changed.Source, unsupported }, p => Assert.True(File.Exists(p)));
    }

    [Fact]
    public void Keep_and_move_aside_are_honoured()
    {
        var kept = Delivered("kept.jpg");
        var moved = Delivered("moved.jpg");
        var aside = Path.Combine(_temp.Path, "aside");

        SourceRemoval.Apply([kept], OriginalsPolicy.Keep, aside, sourceRoot: null);
        SourceRemoval.Apply([moved], OriginalsPolicy.MoveAside, aside, Path.Combine(_temp.Path, "source"));

        Assert.True(File.Exists(kept.Source));
        Assert.False(File.Exists(moved.Source));
        Assert.True(File.Exists(Path.Combine(aside, "moved.jpg")));
    }

    private string Zip(params (string Name, string Text)[] entries)
    {
        var path = Path.Combine(_temp.Path, Guid.NewGuid().ToString("N") + ".zip");
        using var zip = ZipFile.Open(path, ZipArchiveMode.Create);
        foreach (var (name, text) in entries)
        {
            using var writer = new StreamWriter(zip.CreateEntry(name).Open());
            writer.Write(text);
        }

        return path;
    }

    private string Out => Path.Combine(_temp.Path, "out");

    [Theory]
    [InlineData("../escape.txt")]
    [InlineData("a/../../escape.txt")]
    [InlineData("/absolute.txt")]
    [InlineData("C:/drive.txt")]
    [InlineData("folder/CON.jpg")]
    [InlineData("stream.jpg:hidden")]
    public void Unsafe_entries_are_refused_and_the_archive_is_not_accounted_for(string name)
    {
        var result = ZipExtractor.Extract(Zip((name, "x"), ("ok.jpg", "y")), Out, long.MaxValue);

        Assert.Equal(["ok.jpg"], result.Files.Select(Path.GetFileName));
        Assert.Single(result.Problems);
        Assert.False(result.CanRemoveArchive(result.Files));
        Assert.False(File.Exists(Path.Combine(_temp.Path, "escape.txt")));
    }

    [Fact]
    public void Colliding_names_are_both_kept_and_long_names_are_shortened()
    {
        var zip = Zip(("a/p.jpg", "1"), ("b/P.JPG", "2"), (new string('n', 300) + ".jpg", "3"));

        var result = ZipExtractor.Extract(zip, Out, long.MaxValue);

        Assert.Equal(3, result.Files.Count);
        Assert.Equal(3, result.Files.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.All(result.Files, f => Assert.True(Path.GetFileName(f).Length <= 200));
        Assert.True(result.CanRemoveArchive(result.Files));
        Assert.False(result.CanRemoveArchive(result.Files.Skip(1)));
    }

    [Fact]
    public void Corrupt_and_partial_archives_and_the_size_limit_are_reported()
    {
        var whole = File.ReadAllBytes(Zip(("a.jpg", new string('x', 5000))));
        var partial = Path.Combine(_temp.Path, "partial.zip");
        File.WriteAllBytes(partial, whole[..(whole.Length / 2)]);

        Assert.NotEmpty(ZipExtractor.Extract(_temp.File("bad.zip", "not a zip"), Out, long.MaxValue).Problems);
        Assert.NotEmpty(ZipExtractor.Extract(partial, Out, long.MaxValue).Problems);
        var limited = ZipExtractor.Extract(Zip(("big.jpg", new string('x', 5000))), Out, maxBytes: 100);
        Assert.NotEmpty(limited.Problems);
        Assert.Empty(limited.Files);
        Assert.False(File.Exists(Path.Combine(Out, "big.jpg")));
    }

    [Fact]
    public void A_move_never_overwrites_and_an_interrupted_copy_keeps_the_source()
    {
        var source = _temp.File("from.jpg", "new");
        var existing = _temp.File("to.jpg", "old");

        Assert.Throws<IOException>(() => SafeFile.Move(source, existing));
        Assert.Equal("old", File.ReadAllText(existing));

        var target = Path.Combine(_temp.Path, "other.jpg");
        Assert.Throws<IOException>(() => SafeFile.CopyThenDelete(source, target, (_, partial) =>
        {
            File.WriteAllText(partial, "n");
            throw new IOException("disk gone");
        }));
        Assert.True(File.Exists(source));
        Assert.False(File.Exists(target));
        Assert.Empty(Directory.GetFiles(_temp.Path, "*.partial"));

        SafeFile.CopyThenDelete(source, target, File.Copy);
        Assert.Equal("new", File.ReadAllText(target));
        Assert.False(File.Exists(source));
    }

    [Theory]
    [InlineData(@"source")]
    [InlineData(@"source\temp")]
    [InlineData(@"dest")]
    [InlineData(@"DEST\deeper\er")]
    public void A_temp_root_inside_the_source_or_destination_is_refused(string root) =>
        Assert.Throws<ArgumentException>(() => TempSpace.Create(
            Path.Combine(_temp.Path, root), Path.Combine(_temp.Path, "source"), Path.Combine(_temp.Path, "dest")));

    [Fact]
    public void Cleanup_removes_only_the_folder_the_run_made()
    {
        var root = Path.Combine(_temp.Path, "temproot");
        var unrelated = _temp.File(@"temproot\mine.txt", "keep");

        var space = TempSpace.Create(root, Path.Combine(_temp.Path, "s"), Path.Combine(_temp.Path, "d"));
        File.WriteAllText(Path.Combine(space.Path, "work.bin"), "x");
        space.Dispose();

        Assert.False(Directory.Exists(space.Path));
        Assert.True(File.Exists(unrelated));
    }

    [Fact]
    public void Split_export_json_files_are_merged()
    {
        _temp.File(@"json\chat_history.json", """{"ann":[1],"bob":[2]}""");
        _temp.File(@"json\chat_history_001.json", """{"ann":[3]}""");
        _temp.File(@"json\memories_history.json", """{"Saved Media":[1]}""");
        _temp.File(@"json\memories_history-1.json", """{"Saved Media":[2]}""");
        var folder = Path.Combine(_temp.Path, "json");

        ExportJson.Merge(folder, "chat_history", "memories_history");

        Assert.Equal("""{"ann":[1,3],"bob":[2]}""", File.ReadAllText(Path.Combine(folder, "chat_history.json")));
        Assert.Equal("""{"Saved Media":[1,2]}""", File.ReadAllText(Path.Combine(folder, "memories_history.json")));
        Assert.Equal(2, Directory.GetFiles(folder).Length);
    }
}
