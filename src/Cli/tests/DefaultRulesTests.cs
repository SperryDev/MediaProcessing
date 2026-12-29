using MediaProcessing.Cli;

namespace MediaProcessing.Cli.Tests;

public sealed class DefaultRulesTests
{
    [Fact]
    public void The_default_destination_is_a_MediaProcessing_folder_in_My_Documents() =>
        Assert.Equal(
            Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyDocuments), "MediaProcessing"),
            CliApp.DefaultDestination);
}
