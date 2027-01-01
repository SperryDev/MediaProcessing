namespace MediaProcessing.Core.Models;

/// <summary>
/// Two files that show the same picture and are both kept. For the role "edit", <see cref="Path"/> is the edited
/// one and <see cref="Other"/> its original; "ambiguous" (both edited), "rotation" and "crop" have no order.
/// </summary>
/// <param name="Group">Shared by the files of one pair, as the pHashGroup is; null where no group is needed.</param>
public sealed record RelatedFile(string Path, string Other, string Role, string? Group = null);
