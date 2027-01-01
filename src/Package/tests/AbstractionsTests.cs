using System.Xml.Linq;

namespace MediaProcessing.Tests;

public sealed class AbstractionsTests
{
    private static readonly string Project = Path.Combine(RepoRoot.Path, "src", "Abstractions", "src", "MediaProcessing.Abstractions.csproj");

    [Fact]
    public void Abstractions_takes_no_third_party_package_and_no_project_except_the_analyzers()
    {
        var xml = XDocument.Load(Project);
        var packages = xml.Descendants("PackageReference").Select(e => (string)e.Attribute("Include")!);

        Assert.All(packages, p => Assert.Equal("Microsoft.CodeAnalysis.Analyzers", p));
        Assert.Empty(xml.Descendants("ProjectReference"));
    }
}
