using System.Diagnostics;
using System.Text.RegularExpressions;

namespace MediaProcessing.Tests;

/// <summary>Content moved out of the repo stays out, and nothing links to it.</summary>
public sealed partial class RepoContentTests
{
    private static readonly string[] Moved =
        ["powershell/", ".github/agents/", ".github/prompts/", ".github/copilot-", ".github/PROTECTED_FILES.md"];

    [Fact]
    public void Moved_content_is_not_tracked() => Assert.DoesNotContain(TrackedFiles(), IsMoved);

    [Fact]
    public void No_document_links_to_moved_content()
    {
        var broken = TrackedFiles()
            .Where(f => f.EndsWith(".md", StringComparison.Ordinal) && !f.StartsWith("docs/plans/", StringComparison.Ordinal))
            .Select(f => (File: f, Path: Path.Combine(RepoRoot.Path, f)))
            .Where(f => File.Exists(f.Path) && LinksToMoved(File.ReadAllText(f.Path)))
            .Select(f => f.File);

        Assert.Empty(broken);
    }

    [Theory]
    [InlineData("[x](powershell/CLAUDE.md)", true)]
    [InlineData("[x](../.github/prompts/Plan.prompt.md)", true)]
    [InlineData("```powershell\ndotnet test\n```", false)]
    [InlineData("[x](docs/behaviour.md)", false)]
    public void The_link_rule_matches_link_targets_only(string text, bool expected) =>
        Assert.Equal(expected, LinksToMoved(text));

    private static bool IsMoved(string path) => Moved.Any(m => path.StartsWith(m, StringComparison.Ordinal));

    private static bool LinksToMoved(string markdown) =>
        LinkTarget().Matches(markdown).Any(m => IsMoved(m.Groups[1].Value.Replace("../", "", StringComparison.Ordinal)));

    // Files deleted but not yet staged are still listed by git, so the disk is checked as well.
    private static List<string> TrackedFiles()
    {
        var start = new ProcessStartInfo("git", "ls-files") { WorkingDirectory = RepoRoot.Path, RedirectStandardOutput = true };
        using var git = Process.Start(start)!;
        var output = git.StandardOutput.ReadToEnd();
        git.WaitForExit();
        Assert.Equal(0, git.ExitCode);
        var files = output.Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Where(f => File.Exists(Path.Combine(RepoRoot.Path, f))).ToList();
        Assert.NotEmpty(files);
        return files;
    }

    [GeneratedRegex(@"\]\(([^)\s]+)")]
    private static partial Regex LinkTarget();
}
