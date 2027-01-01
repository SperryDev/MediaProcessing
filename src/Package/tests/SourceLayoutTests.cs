namespace MediaProcessing.Tests;

public sealed class SourceLayoutTests
{
    // The last ones leave Core when their component project takes them.
    private static readonly string[] CoreFolders =
        ["Contracts", "Models", "Services", "Extensions"];

    private static readonly List<string> Sources =
    [
        .. Directory.EnumerateFiles(Path.Combine(RepoRoot.Path, "src"), "*.cs", SearchOption.AllDirectories)
            .Select(file => Path.GetRelativePath(RepoRoot.Path, file).Replace('\\', '/'))
            .Where(path => !path.Split('/').Any(part => part is "bin" or "obj" or "tests")),
    ];

    [Fact]
    public void Each_source_file_declares_at_most_one_type()
    {
        Assert.NotEmpty(Sources);

        var crowded = Sources.Where(
            path => SourceRules.TopLevelTypes(File.ReadAllText(Path.Combine(RepoRoot.Path, path))).Count > 1);

        Assert.Empty(crowded);
    }

    [Fact]
    public void Core_source_is_only_in_the_layout_folders()
    {
        var strays = Sources.Select(path => path.Split('/'))
            .Where(parts => parts.Length >= 3 && parts[0] == "src" && parts[1] == "Core" && parts[2] == "src"
                && (parts.Length < 5 || !CoreFolders.Contains(parts[3])))
            .Select(parts => string.Join('/', parts));

        Assert.Empty(strays);
    }

    [Fact]
    public void Component_types_are_not_in_Core()
    {
        string[] moved = ["MediaConverter", "Thumbnailer", "InstagramImport", "SnapchatImport", "TikTokImport"];

        var found = Sources.Where(path => path.StartsWith("src/Core/src/", StringComparison.Ordinal))
            .SelectMany(path => SourceRules.TopLevelTypes(File.ReadAllText(Path.Combine(RepoRoot.Path, path))))
            .Intersect(moved);

        Assert.Empty(found);
    }

    [Fact]
    public void Cli_builds_no_process_runner_or_exiftool_session()
    {
        // The composition root is Core's (PipelineHost and HostTools); Cli asks for them and does not build them.
        var built = Sources.Where(path => path.StartsWith("src/Cli/src/", StringComparison.Ordinal))
            .Where(path => File.ReadAllText(Path.Combine(RepoRoot.Path, path))
                is var text && (text.Contains("new ProcessRunner(", StringComparison.Ordinal)
                    || text.Contains("new ExifToolSession(", StringComparison.Ordinal)));

        Assert.Empty(built);
    }

    [Fact]
    public void The_type_rule_counts_every_kind_of_type_but_not_nested_ones() =>
        Assert.Equal(
            ["A", "B", "C", "D", "E"],
            SourceRules.TopLevelTypes("""
                namespace N;
                public record A;
                internal readonly record struct B;
                public enum C { None }
                public delegate void D();
                public static class E { public sealed record Nested; }
                """));
}
