using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Tests;

public sealed class HostSuppliedPathsTests
{
    [Fact]
    public void ConversionOptionsDefaultsDoNotPointIntoTheUserProfile()
    {
        // Core must not read the user profile; the host supplies the folder (smells-and-perf unit 13).
        var profile = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        var appData = Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        var options = new ConversionOptions();

        Assert.False(options.ProfileFolder.StartsWith(appData, StringComparison.OrdinalIgnoreCase));
        Assert.False(options.ProfileFolder.StartsWith(profile, StringComparison.OrdinalIgnoreCase));
    }
}
