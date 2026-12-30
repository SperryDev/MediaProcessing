using Microsoft.CodeAnalysis.CSharp;
using Microsoft.CodeAnalysis.CSharp.Syntax;

namespace MediaProcessing.Tests;

public static class SourceRules
{
    /// <summary>The names of the types declared directly in a namespace or file. Nested types belong to their owner.</summary>
    public static IReadOnlyList<string> TopLevelTypes(string source) =>
    [
        .. CSharpSyntaxTree.ParseText(source).GetCompilationUnitRoot()
            .DescendantNodes(node => node is CompilationUnitSyntax or BaseNamespaceDeclarationSyntax)
            .Select(node => node switch
            {
                BaseTypeDeclarationSyntax type => type.Identifier.Text,
                DelegateDeclarationSyntax type => type.Identifier.Text,
                _ => null,
            })
            .OfType<string>(),
    ];
}
