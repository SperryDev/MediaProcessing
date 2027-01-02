using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Tests;

public sealed class SettingsAndMetadataTests
{
    [Fact]
    public void Missing_settings_use_the_defaults()
    {
        var settings = Settings.Parse("{}");

        Assert.Equal(OriginalsPolicy.DeleteAfterVerify, settings.Originals);
        Assert.True(settings.NetworkLookups);
        Assert.Null(settings.TempRoot);
    }

    [Fact]
    public void Unattended_runs_keep_their_originals_by_default()
    {
        Assert.False(Settings.Parse("{}").UnattendedRemoveOriginals);
        Assert.True(Settings.Parse("""{"unattendedRemoveOriginals":true}""").UnattendedRemoveOriginals);
    }

    [Fact]
    public void Values_are_read()
    {
        var settings = Settings.Parse("""{"originals":"move-aside","tempRoot":"F:\\t","networkLookups":false}""");

        Assert.Equal((OriginalsPolicy.MoveAside, "F:\\t", false), (settings.Originals, settings.TempRoot, settings.NetworkLookups));
    }

    [Theory]
    [InlineData("""{"originals":"burn"}""", "originals")]
    [InlineData("""{"networkLookups":"yes"}""", "networkLookups")]
    [InlineData("""{"tempRoot":5}""", "tempRoot")]
    [InlineData("""{"orignals":"keep"}""", "orignals")]
    public void An_invalid_setting_is_named(string json, string field)
    {
        var error = Assert.Throws<FormatException>(() => Settings.Parse(json));

        Assert.Contains(field, error.Message, StringComparison.Ordinal);
    }

    [Theory]
    [InlineData("datetimeoriginal")]
    [InlineData("XMP:Nonsense")]
    public void An_unknown_metadata_field_is_rejected(string name) =>
        Assert.Throws<ArgumentException>(() => new PendingMetadata().Set(name, "v"));

    [Fact]
    public void Lists_only_append_and_ignore_repeats()
    {
        var pending = new PendingMetadata();

        pending.AddKeyword("a");
        pending.AddKeyword("b");
        pending.AddKeyword("a");
        pending.AddPerson("p");
        pending.AddPerson(" ");

        Assert.Equal(["a", "b"], pending.Keywords);
        Assert.Equal(["p"], pending.PeopleInImage);
        Assert.Throws<ArgumentException>(() => pending.Set("Keywords", "x"));
    }
}
