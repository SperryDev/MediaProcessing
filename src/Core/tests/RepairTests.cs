using System.Net;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Repair;

namespace MediaProcessing.Core.Tests;

public sealed class RepairTests : IDisposable
{
    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private static MediaTags Tags(params (string Name, string Value)[] tags) =>
        new(tags.ToDictionary(t => "X:" + t.Name, t => t.Value));

    private string Bytes(string name, byte[] content)
    {
        var path = Path.Combine(_temp.Path, name);
        File.WriteAllBytes(path, content);
        return path;
    }

    private static byte[] Ftyp(string brand) =>
        [0, 0, 0, 24, .. "ftyp"u8, .. System.Text.Encoding.ASCII.GetBytes(brand), 0, 0, 0, 0];

    [Theory]
    [InlineData("heic", ".heic")]
    [InlineData("mif1", ".heic")]
    [InlineData("qt  ", ".mov")]
    [InlineData("mp42", ".mp4")]
    [InlineData("isom", ".mp4")]
    [InlineData("zzzz", null)]
    public void Container_brands_decide_the_extension(string brand, string? expected) =>
        Assert.Equal(expected, ContentSniffer.Extension(Bytes("f", Ftyp(brand))));

    [Fact]
    public void More_stills_and_videos_are_recognised_by_their_content()
    {
        var cases = new (string Expected, byte[] Content)[]
        {
            (".gif", "GIF89a\0\0\0\0\0\0\0\0\0\0"u8.ToArray()),
            (".bmp", "BM\0\0\0\0\0\0\0\0\0\0\0\0"u8.ToArray()),
            (".jxl", [0xFF, 0x0A, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
            (".jxl", [0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A, 0x87, 0x0A]),
            (".mkv", [0x1A, 0x45, 0xDF, 0xA3, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]),
            (".avi", [.. "RIFF"u8, 0, 0, 0, 0, .. "AVI "u8]),
            (".avif", Ftyp("avif")),
            (".3gp", Ftyp("3gp4")),
        };

        foreach (var (expected, content) in cases)
        {
            Assert.Equal(expected, ContentSniffer.Extension(Bytes("f" + expected, content)));
        }
    }

    [Fact]
    public void Extensionless_and_misnamed_stills_with_known_content_are_renamed()
    {
        var unknown = _temp.File("mystery", "hello");
        var named = Bytes("other.jpeg", [0xFF, 0xD8, 0xFF, 0xE0]);
        var misnamed = Bytes("shot.png", [0xFF, 0xD8, 0xFF, 0xE0]);
        var bare = Bytes("photo", [0xFF, 0xD8, 0xFF, 0xE0]);
        _temp.File("photo.jpg", "already here");
        _temp.File("photo.json", "{}");

        var moves = ExtensionRepair.Apply([unknown, named, bare, misnamed]);

        Assert.Equal([("photo", "photo_001.jpg"), ("photo.json", "photo_001.json"), ("shot.png", "shot.jpg")],
            moves.Select(m => (Path.GetFileName(m.From), Path.GetFileName(m.To))));
        Assert.True(File.Exists(unknown));
        Assert.True(File.Exists(named));
        Assert.Equal("already here", File.ReadAllText(Path.Combine(_temp.Path, "photo.jpg")));
    }

    [Fact]
    public void A_pair_keeps_one_base_name()
    {
        var still = Bytes("IMG", Ftyp("heic"));
        var video = Bytes("IMG.mov", Ftyp("qt  "));
        _temp.File("IMG.heic", "other");

        ExtensionRepair.Apply([still]);

        Assert.True(File.Exists(Path.Combine(_temp.Path, "IMG_001.heic")));
        Assert.True(File.Exists(Path.Combine(_temp.Path, "IMG_001.mov")));
        Assert.False(File.Exists(video));
    }

    [Theory]
    [InlineData("IMG_20210615_102030.jpg", 10)]
    [InlineData("2021-06-15.jpg", 12)]
    public void A_date_in_the_name_is_read(string name, int hour) =>
        Assert.Equal(new DateTime(2021, 6, 15, hour, hour == 10 ? 20 : 0, hour == 10 ? 30 : 0), DatePlan.FromName(name));

    [Fact]
    public void Repair_prefers_tags_then_the_name_then_the_sentinel()
    {
        var tagged = DatePlan.For(Tags(("DateTimeOriginal", "2020:01:02 03:04:05")), "20210615.jpg");
        var named = DatePlan.For(Tags(), "20210615.jpg");
        var undated = DatePlan.For(Tags(), "a.jpg");

        Assert.Equal((2020, DateOrigin.Tags), (tagged.Date.Local.Year, tagged.Origin));
        Assert.Equal((2021, DateOrigin.FileName), (named.Date.Local.Year, named.Origin));
        Assert.Equal((new DateTime(2003, 7, 4, 12, 0, 0), DateOrigin.Unknown), (undated.Date.Local, undated.Origin));
    }

    [Fact]
    public void File_times_follow_the_capture_instant()
    {
        var path = _temp.File("a.jpg");

        DateSync.Apply(path, new CaptureDate(new DateTime(2021, 6, 15, 10, 0, 0), TimeSpan.FromHours(-7)));

        Assert.Equal(new DateTime(2021, 6, 15, 17, 0, 0, DateTimeKind.Utc), File.GetLastWriteTimeUtc(path));
        Assert.Equal(new DateTime(2021, 6, 15, 17, 0, 0, DateTimeKind.Utc), File.GetCreationTimeUtc(path));
    }

    [Fact]
    public void An_offset_comes_from_gps_with_daylight_saving()
    {
        var tags = Tags(("GPSLatitude", "34.05"), ("GPSLongitude", "-118.24"));

        Assert.Equal("-07:00", OffsetPlan.Missing(tags, new DateTime(2021, 7, 1), "Apple", null, null));
        Assert.Equal("-08:00", OffsetPlan.Missing(tags, new DateTime(2021, 1, 1), "Apple", null, null));
    }

    [Theory]
    [InlineData("+02:00", "Apple", null, "+02:00")]
    [InlineData(null, "Apple", "America/New_York", null)]
    [InlineData(null, "Instagram", "America/New_York", "-04:00")]
    public void Without_gps_only_a_neighbour_or_a_source_default_applies(
        string? neighbour, string source, string? home, string? expected) =>
        Assert.Equal(expected, OffsetPlan.Missing(Tags(), new DateTime(2021, 7, 1), source, neighbour, home));

    [Theory]
    [InlineData("+01:00", null, null, "+01:00")]
    [InlineData("+01:00", "+01:00", "+03:00", "+01:00")]
    [InlineData("+01:00", "+01:00", "+01:00", null)]
    [InlineData("+01:00", "+03:00", null, "+02:00")]
    public void Offsets_that_do_not_all_agree_are_settled_by_consensus_and_then_the_neighbour(
        string original, string? plain, string? digitized, string? expected)
    {
        var tags = Tags(("OffsetTimeOriginal", original), ("OffsetTime", plain ?? ""), ("OffsetTimeDigitized", digitized ?? ""));

        Assert.Equal(expected, OffsetPlan.Missing(tags, new DateTime(2021, 7, 1), "Apple", "+02:00", null));
    }

    [Fact]
    public void A_utc_suffix_is_read_as_utc() =>
        Assert.Equal(TimeSpan.Zero, CaptureDate.Parse("2021-07-01 10:00:00 UTC")?.Offset);

    private sealed class Server(params (HttpStatusCode Status, string Body)[] replies) : HttpMessageHandler
    {
        private readonly Queue<(HttpStatusCode, string)> _replies = new(replies);
        public List<HttpRequestMessage> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            var (status, body) = _replies.Count > 0 ? _replies.Dequeue() : (HttpStatusCode.OK, "{}");
            return Task.FromResult(new HttpResponseMessage(status) { Content = new StringContent(body) });
        }
    }

    private const string City =
        """{"name":"Blue Cafe","type":"cafe","address":{"city":"Town","state":"State","country":"Land","country_code":"la"}}""";

    private static (Geocoder, List<TimeSpan>) NewGeocoder(Server server, bool enabled = true)
    {
        var waits = new List<TimeSpan>();
        return (new Geocoder(new HttpClient(server), enabled, (t, _) => { waits.Add(t); return Task.CompletedTask; }), waits);
    }

    [Fact]
    public async Task Lookups_are_cached_by_radius_spaced_and_culture_free()
    {
        var server = new Server((HttpStatusCode.OK, City), (HttpStatusCode.OK, City));
        var (geocoder, waits) = NewGeocoder(server);
        var culture = Thread.CurrentThread.CurrentCulture;
        Thread.CurrentThread.CurrentCulture = new System.Globalization.CultureInfo("de-DE");
        try
        {
            var first = await geocoder.LookupAsync(34.5, -118.25, TestContext.Token);
            var near = await geocoder.LookupAsync(34.5003, -118.25, TestContext.Token);
            await geocoder.LookupAsync(10, 10, TestContext.Token);

            Assert.Equal(("Town", "State", "Land", "LA", "Blue Cafe", "Cafe"),
                (first!.City, first.State, first.Country, first.CountryCode, first.Venue, first.Category));
            Assert.Equal(first, near);
        }
        finally
        {
            Thread.CurrentThread.CurrentCulture = culture;
        }

        Assert.Equal(2, server.Requests.Count);
        Assert.Contains("lat=34.5&lon=-118.25", server.Requests[0].RequestUri!.Query);
        Assert.Contains("zoom=10&addressdetails=1", server.Requests[0].RequestUri!.Query);
        Assert.Equal("MediaProcessing/1.0", server.Requests[0].Headers.UserAgent.ToString());
        // The wait is 1.1 s less the time the first request took, so it is only bounded.
        Assert.Contains(waits, w => w > TimeSpan.Zero && w <= TimeSpan.FromSeconds(1.1));
    }

    [Fact]
    public async Task Too_many_requests_back_off_server_errors_retry_and_forbidden_stops_the_run()
    {
        var server = new Server((HttpStatusCode.TooManyRequests, ""), (HttpStatusCode.BadGateway, ""), (HttpStatusCode.OK, City));
        var (geocoder, waits) = NewGeocoder(server);

        Assert.NotNull(await geocoder.LookupAsync(1, 1, TestContext.Token));
        Assert.Contains(TimeSpan.FromSeconds(5.5), waits);

        var (blocked, _) = NewGeocoder(new Server((HttpStatusCode.Forbidden, "")));
        await Assert.ThrowsAsync<FatalRunException>(() => blocked.LookupAsync(2, 2, TestContext.Token));
    }

    [Fact]
    public async Task Opting_out_sends_nothing()
    {
        var server = new Server();
        var (geocoder, _) = NewGeocoder(server, enabled: false);

        Assert.Null(await geocoder.LookupAsync(1, 1, TestContext.Token));
        Assert.Empty(server.Requests);
    }

    private const string Suburb =
        """{"name":"Town","type":"administrative","address":{"city":"Town","country":"Land"}}""";

    private const string Museum = """{"elements":[{"tags":{"name":"Old Hall","tourism":"museum"}}]}""";

    [Fact]
    public async Task A_venue_is_looked_up_for_each_spot_and_the_city_is_reused()
    {
        var server = new Server((HttpStatusCode.OK, Suburb), (HttpStatusCode.OK, Museum), (HttpStatusCode.OK, "{}"));
        var (geocoder, _) = NewGeocoder(server);

        var first = await geocoder.LookupAsync(34.5, -118.25, TestContext.Token);
        var away = await geocoder.LookupAsync(34.51, -118.25, TestContext.Token);

        Assert.Equal(("Old Hall", "Museum"), (first!.Venue, first.Category));
        Assert.Equal(("Town", null, null), (away!.City, away.Venue, away.Category));
        Assert.Equal(
            ["nominatim.openstreetmap.org", "overpass-api.de", "overpass-api.de"],
            server.Requests.Select(r => r.RequestUri!.Host));
    }

    [Fact]
    public async Task Points_close_together_are_looked_up_once_ahead_of_time()
    {
        var server = new Server((HttpStatusCode.OK, City), (HttpStatusCode.OK, City));
        var (geocoder, _) = NewGeocoder(server);

        await geocoder.WarmAsync([(34.5, -118.25), (34.51, -118.25), (10, 10)], TestContext.Token);

        Assert.Equal(2, server.Requests.Count(r => r.RequestUri!.Host.StartsWith("nominatim", StringComparison.Ordinal)));
        Assert.Equal(2, server.Requests.Count);
    }

    private const string CountyOnly =
        """{"address":{"county":"Kern","country":"Land","country_code":"la"}}""";

    [Fact]
    public async Task A_county_only_answer_covers_a_mile_and_no_more()
    {
        // In order: address and venue for the first point, venue for the nearby one, address and venue for the far one.
        var server = new Server(
            (HttpStatusCode.OK, CountyOnly), (HttpStatusCode.OK, "{}"), (HttpStatusCode.OK, "{}"),
            (HttpStatusCode.OK, CountyOnly), (HttpStatusCode.OK, "{}"));
        var (geocoder, _) = NewGeocoder(server);

        var first = await geocoder.LookupAsync(34.5, -118.25, TestContext.Token);
        var within = await geocoder.LookupAsync(34.509, -118.25, TestContext.Token);
        var beyond = await geocoder.LookupAsync(34.518, -118.25, TestContext.Token);

        Assert.Null(first!.City);
        Assert.Equal(first.City, within!.City);
        // The nearby point reuses the county answer; only the far point asks the address service again.
        Assert.Equal(2, server.Requests.Count(r => r.RequestUri!.Host.StartsWith("nominatim", StringComparison.Ordinal)));
        Assert.Null(beyond!.City);
    }

    private static class TestContext
    {
        public static CancellationToken Token => CancellationToken.None;
    }
}
