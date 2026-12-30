using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Tests;

public sealed class CameraTests
{
    [Theory]
    [InlineData("NIKON CORPORATION", "Nikon")]
    [InlineData("  canon inc. ", "Canon")]
    [InlineData("Apple", null)]
    [InlineData("Unknown Maker", null)]
    [InlineData("", null)]
    public void A_make_is_returned_only_when_it_needs_changing(string make, string? expected) =>
        Assert.Equal(expected, Camera.NormalizedMake(make));

    [Theory]
    [InlineData("Canon EOS 5D", "Canon", "EOS 5D")]
    [InlineData("EOS 5D", "Canon", null)]
    [InlineData("Canon", "Canon", null)]
    public void A_repeated_make_is_removed_from_the_model(string model, string make, string? expected) =>
        Assert.Equal(expected, Camera.NormalizedModel(model, make));

    [Theory]
    [InlineData(false, ".jpg", "BurstUUID", "x", "burst")]
    [InlineData(false, ".jpg", "NightMode", "1", "night")]
    [InlineData(false, ".jpg", "NightMode", "0", "standard")]
    [InlineData(false, ".jpg", "PortraitVersion", "3", "portrait")]
    [InlineData(false, ".jpg", "SubjectDistanceRange", "1", "macro")]
    [InlineData(false, ".jpg", "ProjectionType", "equirectangular", "panorama")]
    [InlineData(false, ".jpg", "CustomRendered", "HDR", "hdr")]
    [InlineData(false, ".heic", "BitsPerSample", "32", "proraw")]
    [InlineData(true, ".mov", "CinematicVideoStyle", "1", "cinematic")]
    [InlineData(true, ".mov", "VideoFrameRate", "240", "slowmo")]
    [InlineData(true, ".mov", "CaptureMode", "Time-lapse", "timelapse")]
    [InlineData(false, ".jpg", "LivePhotoAuto", "1", "longexposure")]
    public void The_capture_mode_comes_from_the_tags(bool video, string extension, string tag, string value, string expected) =>
        Assert.Equal(expected, Camera.Mode(new MediaTags(new Dictionary<string, string> { ["XMP:" + tag] = value }), video, extension));
}
