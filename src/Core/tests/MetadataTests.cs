using MediaProcessing.Core.Contracts;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class MetadataTests : IDisposable
{
    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => t.Name, t => t.Value));

    [Theory]
    [InlineData("a.mp4", "TrackCreateDate", "2019:05:06 07:08:09")]
    [InlineData("a.jpg", "CreateDate", "2021:06:15 12:00:00")]
    public void Track_date_comes_before_original_for_video_and_a_name_date_before_create_date(
        string name, string other, string expected)
    {
        var date = name.EndsWith(".mp4", StringComparison.Ordinal)
            ? DatePlan.For(Tags(("X:" + other, "2019:05:06 07:08:09"), ("X:DateTimeOriginal", "2020:01:02 03:04:05")), name)
            : DatePlan.For(Tags(("X:" + other, "2019:05:06 07:08:09")), "20210615.jpg");

        Assert.Equal(CaptureDate.Parse(expected)!.Local, date.Date.Local);
    }

    [Theory]
    [InlineData("ImageDescription", "OLYMPUS DIGITAL CAMERA", "Olympus")]
    [InlineData("Make", "Apple", "TikTok")]
    public void Camera_description_comes_before_an_editor_export(string tag, string value, string expected) =>
        Assert.Equal(expected, MediaSource.Detect(
            Tags(("X:Software", "{\"transType\":0,\"source\":\"1\"}"), ("X:" + tag, value)), "a.jpg"));

    [Fact]
    public void Subsecond_date_with_offset_wins_for_stills()
    {
        var date = CaptureDate.Best(Tags(
            ("Composite:SubSecDateTimeOriginal", "2021:06:15 10:20:30.250-07:00"),
            ("ExifIFD:DateTimeOriginal", "2019:01:01 00:00:00")), ".jpg");

        Assert.Equal(new CaptureDate(new DateTime(2021, 6, 15, 10, 20, 30, 250), TimeSpan.FromHours(-7)), date);
    }

    [Fact]
    public void Mov_track_date_is_utc()
    {
        var date = CaptureDate.Best(Tags(
            ("Track1:TrackCreateDate", "2021:06:15 10:20:30"),
            ("ExifIFD:DateTimeOriginal", "2019:01:01 00:00:00")), ".mov");

        Assert.Equal(new CaptureDate(new DateTime(2021, 6, 15, 10, 20, 30), TimeSpan.Zero), date);
    }

    [Theory]
    [InlineData(".jpg", 2002)]
    [InlineData(".mp4", 2002)]
    public void Videos_and_stills_prefer_the_media_date(string extension, int year)
    {
        var tags = Tags(
            ("ExifIFD:DateTimeOriginal", "2001:01:01 00:00:00"),
            ("Track1:MediaCreateDate", "2002:01:01 00:00:00"),
            ("ExifIFD:CreateDate", "2003:01:01 00:00:00"));

        var date = CaptureDate.Best(tags, extension)!;

        Assert.Equal(year, date.Local.Year);
    }

    [Fact]
    public void Stills_use_the_video_date_order()
    {
        var tags = Tags(
            ("ExifIFD:DateTimeOriginal", "2001:01:01 00:00:00"),
            ("Track1:MediaCreateDate", "2002:01:01 00:00:00"),
            ("ExifIFD:CreateDate", "2003:01:01 00:00:00"));

        Assert.Equal(CaptureDate.Best(tags, ".mp4")!.Local, CaptureDate.Best(tags, ".jpg")!.Local);
    }

    [Theory]
    [InlineData("0000:00:00 00:00:00")]
    [InlineData("2003:07:04 00:00:00")]
    [InlineData("not a date")]
    [InlineData("")]
    public void Unset_dates_are_ignored(string value) =>
        Assert.Null(CaptureDate.Best(Tags(("ExifIFD:DateTimeOriginal", value)), ".jpg"));

    [Fact]
    public void Utc_video_time_converts_across_daylight_saving()
    {
        var zone = TimeZoneInfo.FindSystemTimeZoneById("Pacific Standard Time");

        var summer = new CaptureDate(new DateTime(2021, 7, 1, 12, 0, 0), TimeSpan.Zero).In(zone);
        var winter = new CaptureDate(new DateTime(2021, 1, 1, 12, 0, 0), TimeSpan.Zero).In(zone);

        Assert.Equal((5, TimeSpan.FromHours(-7)), (summer.Local.Hour, summer.Offset));
        Assert.Equal((4, TimeSpan.FromHours(-8)), (winter.Local.Hour, winter.Offset));
    }

    [Theory]
    [InlineData("RingVideo_1.mp4", "", "", "Ring")]
    [InlineData("a.jpg", "Comment", "-AMZN", "Ring")]
    [InlineData("cm-chat-media-1.jpg", "", "", "Chime")]
    [InlineData("ScreenRecording_1.mp4", "", "", "ScreenRecording")]
    [InlineData("a.mp4", "Author", "ReplayKitRecording", "ScreenRecording")]
    [InlineData("a.png", "UserComment", "Screenshot", "Screenshot")]
    [InlineData("SNAP_1.jpg", "Make", "Apple", "Snapchat")]
    [InlineData("a.jpg", "UserComment", "CgxTbmFwY2hhdC8xMy41", "Snapchat")]
    [InlineData("a.jpg", "Software", "Instagram", "Instagram")]
    [InlineData("a.jpg", "UserComment", "{\"eId\": 1}", "Instagram")]
    [InlineData("a.mp4", "VendorID", "FFmpeg", "Instagram")]
    [InlineData("a.jpg", "Software", "Facebook", "Facebook")]
    [InlineData("a.mp4", "Software", "{\"transType\":2,\"source\":\"5\"}", "TikTok")]
    [InlineData("a.mp4", "Software", "{\"TEEditor\":1,\"source\":\"0\"}", "CapCut")]
    [InlineData("a.jpg", "Make", "Apple", "Apple")]
    [InlineData("a.jpg", "Make", "NIKON CORPORATION", "Nikon")]
    [InlineData("a.jpg", "Software", "Adobe Photoshop 2024", "Photoshop")]
    [InlineData("a.jpg", "ImageDescription", "OLYMPUS DIGITAL CAMERA", "Olympus")]
    [InlineData("a.jpg", "", "", "unknown")]
    public void Each_source_is_detected(string name, string tag, string value, string expected)
    {
        var tags = tag.Length == 0 ? Tags() : Tags(("IFD0:" + tag, value));

        Assert.Equal(expected, MediaSource.Detect(tags, name));
    }

    [Theory]
    [InlineData(false, ".dng", "Apple", "", "RAW")]
    [InlineData(false, ".webp", "Snapchat", "", "SNAP_WEBP")]
    [InlineData(false, ".jpg", "Apple", "", "CAM_IMG")]
    [InlineData(false, ".jpg", "unknown", "Sony", "CAM_IMG")]
    [InlineData(false, ".jpg", "unknown", "", "IMG")]
    [InlineData(true, ".mov", "Apple", "", "CAM_VID")]
    [InlineData(true, ".mp4", "ScreenRecording", "", "SCREEN_REC")]
    [InlineData(true, ".mp4", "unknown", "", "VID")]
    public void File_prefixes_follow_type_source_and_make(bool video, string extension, string source, string make, string expected) =>
        Assert.Equal(expected, FilePrefix.For(video, extension, source, make));

    private string NewImage(string name = "a.jpg")
    {
        var path = Path.Combine(_temp.Path, name);
        new ProcessRunner().RunAsync(
            "ffmpeg", ["-loglevel", "error", "-f", "lavfi", "-i", "color=red:s=16x16", "-frames:v", "1", path],
            TimeSpan.FromMinutes(1), CancellationToken.None).GetAwaiter().GetResult();
        return path;
    }

    [Fact]
    public void Written_fields_read_back_and_keywords_are_not_repeated()
    {
        var image = NewImage();
        var pending = new PendingMetadata();
        pending.Set("DateTimeOriginal", "2021:06:15 10:20:30");
        pending.Set("OffsetTimeOriginal", "-07:00");
        pending.Set("IPTC:DateCreated", "20210615");
        pending.Set("IPTC:TimeCreated", "102030-0700");
        pending.AddKeyword("café");
        var writer = new MetadataWriter(_exiftool);

        writer.Write(image, pending, isVideo: false);
        writer.Write(image, pending, isVideo: false);
        var tags = new ExifToolMetadataReader(_exiftool).Read(image);

        Assert.Equal("2021:06:15 10:20:30", tags.Find("DateTimeOriginal"));
        Assert.Equal("-07:00", tags.Find("OffsetTimeOriginal"));
        Assert.Equal("café", tags.Find("Keywords"));
        Assert.Equal("café", tags.Find("Subject"));
        Assert.False(File.Exists(image + "_original"));
    }

    [Fact]
    public void Offsets_are_never_written_to_video()
    {
        var pending = new PendingMetadata();
        pending.Set("OffsetTimeOriginal", "-07:00");
        pending.Set("CreateDate", "2021:06:15 10:20:30");

        var arguments = MetadataWriter.Arguments(pending, isVideo: true);

        Assert.DoesNotContain(arguments, a => a.Contains("OffsetTime", StringComparison.Ordinal));
        Assert.Contains("-CreateDate=2021:06:15 10:20:30", arguments);
    }

    [Fact]
    public void The_IPTC_digest_is_renewed_on_every_write_even_with_nothing_to_change() =>
        Assert.Contains("-IPTCDigest=new", MetadataWriter.Arguments(new PendingMetadata(), isVideo: false));

    [Fact]
    public void Iptc_date_without_time_is_refused()
    {
        var pending = new PendingMetadata();
        pending.Set("IPTC:DateCreated", "20210615");

        Assert.Throws<InvalidOperationException>(() => MetadataWriter.Arguments(pending, isVideo: false));
    }

    [Fact]
    public void A_failed_write_throws_and_leaves_the_file_as_it_was()
    {
        var broken = _temp.File("broken.jpg", "not a picture");
        var pending = new PendingMetadata();
        pending.Set("DateTimeOriginal", "2021:06:15 10:20:30");

        Assert.Throws<ToolFailedException>(() => new MetadataWriter(_exiftool).Write(broken, pending, isVideo: false));

        Assert.Equal("not a picture", File.ReadAllText(broken));
        Assert.False(File.Exists(broken + "_original"));
    }

    [Fact]
    public void The_fast_reader_agrees_with_exiftool()
    {
        var image = NewImage();
        _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=2021:06:15 10:20:30", "-OffsetTimeOriginal=+05:30",
            "-SubSecTimeOriginal=25", "-Make=Apple", "-Software=Instagram", "-UserComment=hello", image]);

        var fast = new FastMetadataReader(new ExifToolMetadataReader(_exiftool)).Read(image);

        Assert.Equal(("Apple", "Instagram", "hello"), (fast.Find("Make"), fast.Find("Software"), fast.Find("UserComment")));
        Assert.Equal(
            CaptureDate.Best(new ExifToolMetadataReader(_exiftool).Read(image), ".jpg"),
            CaptureDate.Best(fast, ".jpg"));
    }

    [Fact]
    public void The_fast_reader_falls_back_for_unreadable_files()
    {
        var fallback = new RecordingReader();

        new FastMetadataReader(fallback).Read(_temp.File("x.jpg", "not a picture"));
        new FastMetadataReader(fallback).Read(_temp.File("x.heic", "not a picture"));

        Assert.Equal(2, fallback.Reads);
    }

    private sealed class RecordingReader : IMetadataReader
    {
        public int Reads { get; private set; }

        public MediaTags Read(string path)
        {
            Reads++;
            return new MediaTags(new Dictionary<string, string>());
        }
    }
}
