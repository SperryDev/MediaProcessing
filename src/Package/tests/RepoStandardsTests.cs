using System.Xml.Linq;

namespace MediaProcessing.Tests;

public sealed class RepoStandardsTests
{
    private static readonly string Root = RepoRoot.Path;

    private static readonly List<string> Projects =
    [
        .. new[] { "src" }
            .SelectMany(top => Directory.EnumerateFiles(Path.Combine(Root, top), "*.csproj", SearchOption.AllDirectories))
            .Select(file => Path.GetRelativePath(Root, file).Replace('\\', '/'))
            .Where(path => !path.Split('/').Any(part => part is "bin" or "obj"))
            .Order(StringComparer.Ordinal),
    ];

    private static XDocument Solution => XDocument.Load(Path.Combine(Root, "MediaProcessing.slnx"));

    [Fact]
    public void Projects_are_found() => Assert.NotEmpty(Projects);

    [Fact]
    public void Every_project_declares_its_settings() =>
        Assert.Empty(Projects.SelectMany(p => RepoRules.Settings(p, Load(p))));

    [Fact]
    public void Folder_project_assembly_and_namespace_names_match() =>
        Assert.Empty(Projects.SelectMany(p => RepoRules.Names(p, Load(p))));

    [Fact]
    public void Every_project_is_in_the_solution_once() => Assert.Empty(RepoRules.Listing(Projects, Solution));

    [Fact]
    public void Solution_folders_are_by_component() => Assert.Empty(RepoRules.Folders(Projects, Solution));

    [Fact]
    public void The_settings_rule_reports_each_missing_setting() =>
        Assert.Equal(4, RepoRules.Settings("src/A/A.csproj", XDocument.Parse("<Project />")).Count());

    [Fact]
    public void The_names_rule_reports_folder_and_namespace_differences() =>
        Assert.Equal(2, RepoRules.Names(
            "src/B/src/A.csproj",
            XDocument.Parse("<Project><PropertyGroup><RootNamespace>C</RootNamespace></PropertyGroup></Project>")).Count());

    [Fact]
    public void The_listing_rule_reports_missing_and_repeated_projects() =>
        Assert.Equal(2, RepoRules.Listing(
            ["a.csproj", "b.csproj"],
            XDocument.Parse("""<Solution><Project Path="a.csproj" /><Project Path="a.csproj" /></Solution>""")).Count());

    [Fact]
    public void The_folders_rule_reports_top_level_names_and_order() =>
        Assert.Equal(2, RepoRules.Folders(
            [],
            XDocument.Parse("""<Solution><Folder Name="/src/" /><Folder Name="/Core/" /></Solution>""")).Count());

    [Fact]
    public void Components_reference_Core_only() =>
        Assert.Empty(Projects.Where(p => !p.Split('/').Contains("tests"))
            .SelectMany(p => RepoRules.References(p, Load(p))));

    private static readonly string[] CliRoots = ["src/Cli/src/MediaProcessing.Cli.csproj", "src/Cli/app/MediaProcessing.Cli.App.csproj"];

    [Fact]
    public void The_Cli_library_and_its_app_may_reference_components() =>
        Assert.Empty(CliRoots.SelectMany(p => RepoRules.References(p, Load(p))));

    [Fact]
    public void The_Cli_app_is_named_for_its_folder_and_builds_the_Cli_exe() =>
        Assert.Empty(RepoRules.Names(CliRoots[1], Load(CliRoots[1])));

    [Fact]
    public void The_references_rule_reports_component_links_and_AI_packages_in_Core()
    {
        var project = XDocument.Parse("""
            <Project><ItemGroup>
              <ProjectReference Include="..\MediaProcessing.Exports\MediaProcessing.Exports.csproj" />
              <PackageReference Include="LLamaSharp" />
            </ItemGroup></Project>
            """);

        Assert.Equal(2, RepoRules.References("src/Core/src/MediaProcessing.Core.csproj", project).Count());
        Assert.Single(RepoRules.References("src/Analysis/src/MediaProcessing.Analysis.csproj", project));
    }

    private static XDocument Load(string path) => XDocument.Load(Path.Combine(Root, path));
}
