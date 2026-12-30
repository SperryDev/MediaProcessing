using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Tests;

/// <summary>File name prefixes that depend on how a picture was made, not on its camera.</summary>
public sealed class PrefixRulesTests
{
    [Theory]
    [InlineData("cinematic", "CINE_VID")]
    [InlineData("slowmo", "SLOMO_VID")]
    [InlineData("timelapse", "TLAPSE_VID")]
    public void A_capture_mode_overrides_the_source_for_video(string mode, string expected) =>
        Assert.Equal(expected, FilePrefix.For(isVideo: true, ".mov", "Apple", captureMode: mode));

    [Fact]
    public void A_long_exposure_still_has_its_own_prefix() =>
        Assert.Equal("LONGEXP_IMG", FilePrefix.For(isVideo: false, ".jpg", "Apple", captureMode: "longexposure"));

    [Fact]
    public void Art_in_the_gallery_is_marked_ART() =>
        Assert.Equal("ART_", FilePrefix.For(isVideo: false, ".jpg", "", isArt: true));

    [Fact]
    public void Art_from_a_pipeline_is_marked_with_its_name() =>
        Assert.Equal("TIKTOK-Art_", FilePrefix.For(isVideo: false, ".jpg", "", isArt: true, pipeline: "tiktok"));

    [Fact]
    public void A_video_from_a_cut_editor_is_a_tiktok_video() =>
        Assert.Equal("TIKTOK", FilePrefix.For(isVideo: true, ".mp4", "", software: "TEEditor"));

    [Fact]
    public void Settings_default_to_no_face_analysis_and_the_system_temp_folder()
    {
        Assert.DoesNotContain("face", MediaProcessing.Core.Models.Settings.Default.Ai);
        Assert.Null(MediaProcessing.Core.Models.Settings.Default.TempRoot);
    }

    [Fact]
    public void A_video_without_an_editor_is_a_plain_video() =>
        Assert.Equal("VID", FilePrefix.For(isVideo: true, ".mp4", ""));
}
