namespace MediaProcessing.Cli;

/// <summary>One built model: the tool script that makes it and the folder it is written to.</summary>
internal sealed record ModelBuild(string Name, string Script, string OutputRoot);
