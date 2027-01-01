namespace MediaProcessing.Core.Models;

/// <summary>One EXIF tag that is wrong, missing or disagrees with another tag.</summary>
public sealed record ExifIssue(string Field, ExifIssueKind Kind, string Detail);

