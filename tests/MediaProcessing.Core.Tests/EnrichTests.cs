using System.Text;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Enrich;
using MediaProcessing.Core.Services.Metadata;

namespace MediaProcessing.Core.Tests;

public sealed class EnrichTests
{
    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => "X:" + t.Name, t => t.Value));

    private static PendingMetadata Enrich(
        MediaTags tags, string name = "a.jpg", bool video = false, Place? place = null, CaptureDate? date = null)
    {
        var pending = new PendingMetadata();
        Enricher.Apply(new EnrichInput(tags, name, video, place, date), pending);
        return pending;
    }

    [Fact]
    public void Artist_and_copyright_reach_exif_and_a_missing_altitude_ref_is_added()
    {
        var values = Enrich(Tags(("Artist", "Ann"), ("Copyright", "(c) Ann"), ("GPSAltitude", "-12.5"))).Values;

        Assert.Equal(("Ann", "(c) Ann", "1"),
            (values["EXIF:Artist"], values["EXIF:Copyright"], values["EXIF:GPSAltitudeRef#"]));
    }

    [Fact]
    public void Rights_are_always_added() =>
        Assert.Equal("DMI-PROHIBITED-GENAIMLTRAINING", Enrich(Tags()).Values["XMP-plus:DataMining#"]);

    [Theory]
    [InlineData("Software", "Instagram", "Instagram")]
    [InlineData("Make", "NIKON CORPORATION", "Nikon")]
    [InlineData("Make", "Apple", null)]
    public void Known_sources_are_tagged(string tag, string value, string? expected) =>
        Assert.Equal(expected, Enrich(Tags((tag, value))).Values.GetValueOrDefault("XMP:Source"));

    [Fact]
    public void The_place_is_written_to_xmp_and_iptc()
    {
        var values = Enrich(Tags(), place: new Place("Town", "State", "Land", "LA", "Cafe Blue", "Cafe")).Values;

        Assert.Equal(("Town", "Town", "State", "Land", "LA"), (values["XMP-photoshop:City"], values["IPTC:City"],
            values["IPTC:Province-State"], values["XMP-iptcCore:CountryName"], values["IPTC:Country-PrimaryLocationCode"]));
    }

    [Fact]
    public void A_capture_date_fills_the_iptc_pair_for_stills_only()
    {
        var date = new CaptureDate(new DateTime(2021, 6, 15, 10, 20, 30), TimeSpan.FromHours(-7));

        var still = Enrich(Tags(), date: date).Values;
        var video = Enrich(Tags(), "a.mp4", video: true, date: date).Values;

        Assert.Equal(("20210615", "102030-0700"), (still["IPTC:DateCreated"], still["IPTC:TimeCreated"]));
        Assert.Equal("2021-06-15T10:20:30-07:00", still["XMP-photoshop:DateCreated"]);
        Assert.False(video.ContainsKey("IPTC:DateCreated"));
        Assert.Equal("2021-06-15T10:20:30-07:00", video["XMP:DateCreated"]);
    }

    [Theory]
    [InlineData("CameraType", "1", "Selfie")]
    [InlineData("HDRHeadroom", "1.5", "HDR")]
    [InlineData("PortraitEffectsMatte", "x", "PortraitMatte")]
    [InlineData("BurstUUID", "x", "Burst")]
    [InlineData("VideoFrameRate", "240", "Slow Motion")]
    public void Capture_details_become_keywords(string tag, string value, string keyword) =>
        Assert.Contains(keyword, Enrich(Tags((tag, value), ("Make", "Apple")), video: tag == "VideoFrameRate").Keywords);

    [Fact]
    public void Light_and_colour_fields_are_written()
    {
        var values = Enrich(Tags(("LightSource", "Cloudy Weather"), ("ColorTemperature", "5200"),
            ("ProfileID", "ca1a9582257f104d389913d5d1ea1582"))).Values;

        Assert.Equal(("10", "Cloudy", "5200", "Display P3"), (values["EXIF:LightSource"], values["XMP-crs:WhiteBalance"],
            values["XMP-crs:Temperature"], values["XMP-photoshop:ICCProfile"]));
    }

    [Fact]
    public void An_iphone_without_a_profile_or_lens_gets_both_inferred()
    {
        var values = Enrich(Tags(("Make", "Apple"), ("Model", "iPhone 13 Pro"), ("FocalLength", "5.7"))).Values;

        Assert.Equal("Display P3", values["XMP-photoshop:ICCProfile"]);
        Assert.Equal("iPhone 13 Pro back triple camera 5.7mm f/1.5", values["EXIF:LensModel"]);
    }

    [Fact]
    public void Camera_names_are_tidied() =>
        Assert.Equal(("Canon", "EOS 5D"), (Enrich(Tags(("Make", "Canon Inc."))).Values["EXIF:Make"],
            Enrich(Tags(("Make", "Canon"), ("Model", "Canon EOS 5D"))).Values["EXIF:Model"]));

    [Fact]
    public void Owner_and_editor_identity_are_copied()
    {
        var values = Enrich(Tags(("Copyright", "0123456789abcdef0123456789abcdef"), ("Artist", "Ann"),
            ("Software", "{\"transType\":1,\"source\":\"2\"}"))).Values;

        Assert.Equal(("Ann", "Ann", "0123456789abcdef0123456789abcdef"),
            (values["XMP:Creator"], values["IPTC:By-line"], values["XMP:ImageUniqueID"]));
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void An_instagram_comment_gives_caption_creator_and_people(bool encoded)
    {
        const string Json = """{"eId":1,"caption":"Hello","username":"ann","tagged_users":["bob",{"name":"cy"}]}""";
        var comment = encoded ? Convert.ToBase64String(Encoding.UTF8.GetBytes(Json)) : Json;

        var pending = Enrich(Tags(("UserComment", comment), ("Software", "Instagram")));

        Assert.Equal(("Hello", "ann"), (pending.Values["XMP:Description"], pending.Values["XMP:Creator"]));
        Assert.Equal(["bob", "cy"], pending.PeopleInImage);
    }

    [Fact]
    public void A_second_run_adds_nothing()
    {
        var first = Enrich(Tags(("Make", "Apple"), ("CameraType", "1")));
        var written = first.Values.ToDictionary(v => "X:" + v.Key[(v.Key.IndexOf(':') + 1)..].TrimEnd('#'), v => v.Value);
        written["X:DataMining"] = first.Values["XMP-plus:DataMining#"];
        written["X:Keywords"] = string.Join("; ", first.Keywords);
        written["X:Make"] = "Apple";
        written["X:CameraType"] = "1";

        var second = Enrich(new MediaTags(written));

        Assert.Empty(second.Values);
        Assert.Empty(second.Keywords);
    }
}
