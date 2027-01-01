namespace MediaProcessing.Cli;

/// <summary>A program the install needs that did not run, and what to do about it.</summary>
internal sealed record MissingPrerequisite(string Tool, string Message);
