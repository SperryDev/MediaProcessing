namespace MediaProcessing.Core.Tests.Golden;

public sealed class GoldenComparerTests
{
    private static SnapshotFile File(string path, string hash, params (string Field, string Value)[] fields) =>
        new(path, hash, fields.ToDictionary(f => f.Field, f => f.Value));

    private static Snapshot Of(params SnapshotFile[] files) => new(files);

    private static readonly Snapshot Expected =
        Of(File("a/1.jpg", "h1", ("Make", "Apple")), File("a/2.jpg", "h2"));

    private static IReadOnlyList<Difference> Compare(Snapshot actual, params AllowedDifference[] allowed) =>
        GoldenComparer.Compare("fx", Expected, actual, new AllowList(allowed, []));

    [Fact]
    public void Identical_snapshots_have_no_differences() => Assert.Empty(Compare(Expected));

    [Fact]
    public void Changed_field_fails()
    {
        var actual = Of(File("a/1.jpg", "h1", ("Make", "Sony")), File("a/2.jpg", "h2"));

        var difference = Assert.Single(Compare(actual));

        Assert.Equal(new Difference("a/1.jpg", "Make", "Apple", "Sony"), difference);
    }

    [Fact]
    public void Missing_and_extra_files_fail()
    {
        var actual = Of(File("a/1.jpg", "h1", ("Make", "Apple")), File("a/3.jpg", "h3"));

        var fields = Compare(actual).Select(d => (d.Path, d.Field)).ToArray();

        Assert.Equal([("a/2.jpg", GoldenComparer.Missing), ("a/3.jpg", GoldenComparer.Extra)], fields);
    }

    [Fact]
    public void Moved_file_is_reported_once()
    {
        var actual = Of(File("a/1.jpg", "h1", ("Make", "Apple")), File("b/2.jpg", "h2"));

        var difference = Assert.Single(Compare(actual));

        Assert.Equal(new Difference("a/2.jpg", GoldenComparer.Moved, "a/2.jpg", "b/2.jpg"), difference);
    }

    [Fact]
    public void Listed_difference_passes_only_for_its_fixture_path_and_field()
    {
        var actual = Of(File("a/1.jpg", "h1", ("Make", "Sony")), File("a/2.jpg", "h2"));

        Assert.Empty(Compare(actual, new AllowedDifference("fx", "a/1.jpg", "Make", "why")));
        Assert.Single(Compare(actual, new AllowedDifference("other", "a/1.jpg", "Make", "why")));
        Assert.Single(Compare(actual, new AllowedDifference("fx", "a/2.jpg", "Make", "why")));
        Assert.Single(Compare(actual, new AllowedDifference("fx", "a/1.jpg", "Model", "why")));
    }

    [Fact]
    public void Volatile_fields_are_ignored()
    {
        var actual = Of(File("a/1.jpg", "h1", ("Make", "Apple"), ("ImageUniqueID", "random")), File("a/2.jpg", "h2"));

        Assert.Empty(GoldenComparer.Compare("fx", Expected, actual, new AllowList([], ["ImageUniqueID"])));
    }

    [Fact]
    public void Allow_list_loads_from_json_and_requires_a_reason()
    {
        const string valid = """{"volatileFields":["X"],"allowed":[{"fixture":"fx","path":"*","field":"Make","reason":"r"}]}""";
        const string noReason = """{"allowed":[{"fixture":"fx","path":"*","field":"Make"}]}""";

        var list = AllowList.Parse(valid);

        Assert.Equal("r", Assert.Single(list.Allowed).Reason);
        Assert.Throws<FormatException>(() => AllowList.Parse(noReason));
    }
}
