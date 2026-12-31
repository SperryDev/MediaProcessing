using System.Text.RegularExpressions;

namespace MediaProcessing.Tests;

public sealed class CiWorkflowTests
{
    private static readonly string Workflow =
        File.ReadAllText(Path.Combine(RepoRoot.Path, ".github", "workflows", "ci.yml")).Replace("\r\n", "\n");

    // Everything before "steps:" belongs to the job; each "- " at step depth starts a step.
    private static string[] Steps(string job) =>
        Regex.Split(Job(job).Split("    steps:\n")[1], "(?m)^      - ").Where(s => s.Trim().Length > 0).ToArray();

    private static string Job(string name) =>
        Regex.Match(Workflow, $@"(?ms)^  {name}:\n(.*?)(?=^  \S|\z)").Groups[1].Value;

    [Fact]
    public void It_runs_for_pull_requests_and_pushes_to_main()
    {
        Assert.Contains("  pull_request:\n", Workflow);
        Assert.Contains("  push:\n    branches: [main]\n", Workflow);
    }

    [Fact]
    public void The_build_restores_builds_tests_packs_and_uploads_in_order()
    {
        var steps = Steps("build");
        string[] expected =
        [
            "fetch-depth: 0", "actions/setup-dotnet", "actions/setup-python", "choco install exiftool ffmpeg imagemagick",
            "dotnet restore", "dotnet build MediaProcessing.slnx -c Release --no-restore -p:BuildModels=true",
            "dotnet test MediaProcessing.slnx -c Release --no-build", "dotnet pack src/Package/src -c Release",
            "dotnet publish src/Cli/src -c Release -r win-x64", "name: nuget-package", "name: cli-win-x64",
        ];

        Assert.Equal(expected.Length, steps.Length);
        Assert.All(expected.Zip(steps), pair => Assert.Contains(pair.First, pair.Second));
    }

    [Fact]
    public void Only_a_push_to_main_publishes_the_package()
    {
        var job = Job("publish");

        Assert.Contains("needs: build", job);
        Assert.Contains("if: github.event_name == 'push' && github.ref == 'refs/heads/main'", job);
        Assert.Contains("packages: write", job);
        Assert.Contains("--skip-duplicate", Steps("publish")[^1]);
        Assert.Single(Regex.Matches(Workflow, "packages: write"));
    }
}
