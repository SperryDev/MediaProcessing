using System.Xml.Linq;

namespace MediaProcessing.Tests;

/// <summary>The layout rules. Each returns the violations it finds.</summary>
public static class RepoRules
{
    public const string Product = "MediaProcessing";

    private static readonly (string Name, string Value)[] Required =
        [("TargetFramework", "net10.0"), ("Nullable", "enable"), ("ImplicitUsings", "enable")];

    public static IEnumerable<string> Settings(string path, XDocument project)
    {
        foreach (var (name, value) in Required)
        {
            if (Property(project, name) != value)
            {
                yield return $"{path}: {name} must be declared as {value}";
            }
        }

        if (Name(path) != Product && Property(project, "IsPackable") != "false")
        {
            yield return $"{path}: IsPackable must be false";
        }
    }

    public static IEnumerable<string> Names(string path, XDocument project)
    {
        var name = Name(path);
        var parts = path.Split('/');
        var source = name.EndsWith(".Tests", StringComparison.Ordinal) ? name[..^6] : name;
        var area = source == Product ? "Package" : source.StartsWith(Product + ".", StringComparison.Ordinal) ? source[(Product.Length + 1)..] : source;
        if (parts.Length < 4 || parts[^3] != area || parts[^2] is not ("src" or "tests"))
        {
            yield return $"{path}: must sit under src/{area}/src or src/{area}/tests";
        }

        foreach (var property in new[] { "AssemblyName", "RootNamespace" })
        {
            if (Property(project, property) is { } value && value != name)
            {
                yield return $"{path}: {property} is {value}";
            }
        }
    }

    public static IEnumerable<string> Listing(IReadOnlyCollection<string> onDisk, XDocument solution)
    {
        var listed = solution.Descendants("Project").Select(p => (string)p.Attribute("Path")!).ToList();
        foreach (var path in onDisk.Union(listed))
        {
            var times = listed.Count(l => l == path);
            if (times != 1 || !onDisk.Contains(path))
            {
                yield return $"{path}: on disk {onDisk.Contains(path)}, listed {times} times";
            }
        }
    }

    public static IEnumerable<string> Folders(IReadOnlyCollection<string> onDisk, XDocument solution)
    {
        var folders = solution.Root!.Elements("Folder").ToList();
        var names = folders.Select(f => ((string)f.Attribute("Name")!).Trim('/')).ToList();
        foreach (var name in names.GroupBy(n => n).Where(g => g.Count() > 1 || g.Key is "src" or "tests"))
        {
            yield return $"folder {name.Key} repeats or is named after a top level directory";
        }

        var ordered = names.OrderBy(n => n == Product ? 0 : n == "Core" ? 1 : 2).ThenBy(n => n, StringComparer.Ordinal);
        if (!names.SequenceEqual(ordered))
        {
            yield return "folders must be the product, Core, then alphabetical";
        }

        foreach (var (folder, name) in folders.Zip(names))
        {
            var project = name == Product ? Product : $"{Product}.{name}";
            var area = name == Product ? "Package" : name;
            var expected = new[] { $"src/{area}/src/{project}.csproj", $"src/{area}/tests/{project}.Tests.csproj" }
                .Where(onDisk.Contains);
            var actual = folder.Elements("Project").Select(p => (string)p.Attribute("Path")!);
            if (!expected.SequenceEqual(actual))
            {
                yield return $"folder {name} must hold its source project, then its test project";
            }
        }
    }

    /// <summary>Core stands alone; a component knows Core only. The program and the package may know all.</summary>
    public static IEnumerable<string> References(string path, XDocument project)
    {
        var name = Name(path);
        if (!path.StartsWith("src/", StringComparison.Ordinal) || name == Product || name == $"{Product}.Cli")
        {
            yield break;
        }

        var core = $"{Product}.Core";
        var abstractions = $"{Product}.Abstractions";
        foreach (var target in Includes(project, "ProjectReference").Select(t => Name(t.Replace('\\', '/'))))
        {
            if (name == core ? target != abstractions : target != core)
            {
                yield return $"{path}: must not reference {target}";
            }
        }

        foreach (var package in Includes(project, "PackageReference")
            .Where(p => name == core && (p.StartsWith("LLamaSharp", StringComparison.Ordinal)
                || p.StartsWith("Microsoft.ML.", StringComparison.Ordinal))))
        {
            yield return $"{path}: the AI package {package} belongs to Analysis";
        }
    }

    private static IEnumerable<string> Includes(XDocument project, string item) =>
        project.Descendants(item).Select(e => (string)e.Attribute("Include")!);

    private static string Name(string path) => Path.GetFileNameWithoutExtension(path);

    private static string? Property(XDocument project, string name) =>
        project.Root!.Elements("PropertyGroup").Elements(name).LastOrDefault()?.Value;
}
