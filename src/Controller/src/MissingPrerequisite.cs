namespace MediaProcessing.Controller;

/// <summary>A program the install needs that did not run, and what to do about it.</summary>
public sealed record MissingPrerequisite(string Tool, string Message);
