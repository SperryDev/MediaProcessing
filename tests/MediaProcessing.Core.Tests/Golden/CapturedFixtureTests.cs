namespace MediaProcessing.Core.Tests.Golden;

public sealed class CapturedFixtureTests
{
    public static TheoryData<string> Snapshots()
    {
        var data = new TheoryData<string>();
        foreach (var file in Directory.EnumerateFiles(Root, "*.json", SearchOption.AllDirectories))
        {
            if (Path.GetFileName(file) != "capture.json")
            {
                data.Add(Path.GetRelativePath(Root, file));
            }
        }

        return data;
    }

    private static string Root => Path.Combine(AppContext.BaseDirectory, "fixtures", "golden");

    [Theory]
    [MemberData(nameof(Snapshots))]
    public void A_captured_snapshot_loads_and_matches_itself(string name)
    {
        var snapshot = Snapshot.Parse(File.ReadAllText(Path.Combine(Root, name)));

        Assert.NotEmpty(snapshot.Files);
        Assert.Empty(GoldenComparer.Compare("fixture", snapshot, snapshot, new AllowList([], [])));
    }

    [Fact]
    public void The_allow_list_loads() =>
        AllowList.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "fixtures", "allowed-differences.json")));
}
