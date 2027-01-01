using System.Diagnostics;
using System.IO.Compression;
using System.Xml.Linq;

namespace MediaProcessing.Tests;

/// <summary>The one NuGet package: the components in lib, their third-party packages as dependencies.</summary>
public sealed class PackageTests : IDisposable
{
    private static readonly string[] Components =
        ["MediaProcessing.Abstractions", "MediaProcessing.Core", "MediaProcessing.Analysis", "MediaProcessing.Conversion", "MediaProcessing.Exports"];

    private readonly string _output = Directory.CreateTempSubdirectory("pack").FullName;

    public void Dispose() => Directory.Delete(_output, recursive: true);

    [Fact]
    public async Task The_package_holds_the_components_and_declares_their_dependencies()
    {
        await Pack();

        using var package = ZipFile.OpenRead(Assert.Single(Directory.GetFiles(_output, "*.nupkg")));
        var libraries = package.Entries.Where(e => e.FullName.StartsWith("lib/", StringComparison.Ordinal))
            .Select(e => e.FullName).Order(StringComparer.Ordinal);
        Assert.Equal(Components.Select(c => $"lib/net10.0/{c}.dll").Order(StringComparer.Ordinal), libraries);

        using var nuspec = package.Entries.Single(e => e.FullName.EndsWith(".nuspec", StringComparison.Ordinal)).Open();
        var manifest = XDocument.Load(nuspec);
        Assert.Equal("AGPL-3.0-only", manifest.Descendants().SingleOrDefault(e => e.Name.LocalName == "license")?.Value);
        var declared = manifest.Descendants().Where(e => e.Name.LocalName == "dependency")
            .Select(e => e.Attribute("id")!.Value).Order(StringComparer.Ordinal);
        var needed = Components
            .Select(c => XDocument.Load(Path.Combine(RepoRoot.Path, "src", c["MediaProcessing.".Length..], "src", c + ".csproj")))
            .SelectMany(p => p.Descendants("PackageReference"))
            // Build-time packages (PrivateAssets=all, such as analyzers) are not dependencies of the package.
            .Where(e => e.Element("PrivateAssets")?.Value != "all")
            .Select(e => e.Attribute("Include")!.Value).Distinct().Order(StringComparer.Ordinal);
        Assert.Equal(needed, declared);
    }

    private async Task Pack()
    {
        var start = new ProcessStartInfo("dotnet")
        {
            WorkingDirectory = RepoRoot.Path,
            RedirectStandardOutput = true,
        };
        foreach (var argument in (string[])["pack", "src/Package/src", "-c", "Release", "-o", _output])
        {
            start.ArgumentList.Add(argument);
        }

        using var process = Process.Start(start)!;
        var log = await process.StandardOutput.ReadToEndAsync();
        await process.WaitForExitAsync();
        Assert.True(process.ExitCode == 0, log);
    }
}
