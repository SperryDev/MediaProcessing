namespace MediaProcessing.Core.Models;

/// <summary>
/// Two files that show the same picture and are both kept. For the role "edit", <see cref="Path"/> is the edited
/// one and <see cref="Other"/> its original; "ambiguous" (both edited), "rotation" and "crop" have no order.
/// </summary>
public sealed record RelatedFile(string Path, string Other, string Role);
