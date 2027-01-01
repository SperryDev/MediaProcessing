using MediaProcessing.Controller;
using System.Net;
using System.Net.Http.Headers;
using System.Text.Json;
using MediaProcessing.Cli;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Output;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class ParityMetadataRuleTests : IDisposable
{
    private const string VideoLink = "https://v16.tiktokv.us/storage/v1/clip?sig=1";
    private const string CoverLink = "https://p16.tiktokcdn.com/cover.jpeg?sig=1";

    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();
    private readonly ProcessRunner _runner = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private string Source => Path.Combine(_temp.Path, "source");
    private string Dest => Path.Combine(_temp.Path, "dest");

    private sealed class Fetch(Func<HttpRequestMessage, HttpResponseMessage> reply) : HttpMessageHandler
    {
        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken) =>
            Task.FromResult(reply(request));
    }

    private static HttpResponseMessage Content(byte[] bytes, string type)
    {
        var content = new ByteArrayContent(bytes);
        content.Headers.ContentType = new MediaTypeHeaderValue(type);
        return new HttpResponseMessage(HttpStatusCode.OK) { Content = content };
    }

    private void Tool(string tool, params string[] arguments) =>
        Assert.Equal(0, _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult().ExitCode);

    private string Picture(string name, string? date = null)
    {
        var path = Path.Combine(Source, name);
        Directory.CreateDirectory(Source);
        Tool("magick", "-size", "96x96", "plasma:fractal", path);
        if (date is not null)
        {
            _exiftool.Execute(["-overwrite_original", "-DateTimeOriginal=" + date, path]);
        }

        return path;
    }

    private string Clip(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", path);
        return path;
    }

    private static void Text(string path, string content)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path, content);
    }

    private string[] Delivered(string folder = "library")
    {
        var path = Path.Combine(Dest, folder);
        return Directory.Exists(path) ? Directory.GetFiles(path) : [];
    }

    private string Tag(string path, string tag) => _exiftool.Execute(["-s3", "-" + tag, path]).Output.Trim();

    private Task<RunSummary> Run(PipelineKind pipeline, Settings? settings = null, HttpMessageHandler? downloads = null) =>
        new GalleryPipeline(
            new PipelineServices(_runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
            {
                Importers = ExportImporters.All(),
                CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
                CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
                Downloads = downloads,
                Wait = (_, _) => Task.CompletedTask,
            },
            (settings ?? Settings.Default) with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None })
            .RunAsync(new RunOptions(Source, Dest, pipeline, null, null, null, OriginalsPolicy.Keep, false, false), CancellationToken.None);

    // m14
    [Fact]
    public async Task Sync_dates_skips_a_file_without_a_date()
    {
        var dated = Picture("dated.jpg", "2021:06:15 10:00:00");
        var bare = Picture("bare.jpg");
        var stamp = new DateTime(2019, 1, 2, 3, 4, 5, DateTimeKind.Utc);
        File.SetLastWriteTimeUtc(bare, stamp);
        var output = new StringWriter();
        var handler = new PipelineHandler(output, new StringWriter(), CancellationToken.None);

        var exit = await handler.SyncDates(Source);

        Assert.Equal(ExitCodes.Success, exit);
        Assert.Equal(stamp, File.GetLastWriteTimeUtc(bare));
        Assert.Equal(2021, File.GetLastWriteTime(dated).Year);
        Assert.Contains("Set the dates of 1 files.", output.ToString(), StringComparison.Ordinal);
    }

    // m20
    [Fact]
    public async Task Repair_tags_a_filename_date_estimate()
    {
        Picture("IMG_20210615_100000.jpg");

        var summary = await Run(PipelineKind.Gallery);

        Assert.Empty(summary.Errors);
        var file = Assert.Single(Delivered());
        Assert.Contains("pipeline:date-estimated:filename", Tag(file, "Keywords"), StringComparison.Ordinal);
    }

    // m100
    // m100: the PS bug writes AllDates as ISO with Z. The C# port must write EXIF form, one value per AllDates tag.
    [Fact]
    public async Task AllDates_is_written_in_exif_form()
    {
        Picture("IMG_20210615_100000.jpg");

        var summary = await Run(PipelineKind.Gallery);

        Assert.Empty(summary.Errors);
        var file = Assert.Single(Delivered());
        var values = Tag(file, "AllDates").Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        Assert.NotEmpty(values);
        Assert.All(values, v => Assert.Equal("2021:06:15 10:00:00", v));
    }

    // m103
    [Fact]
    public async Task Repair_tags_an_uncertain_timezone_guess()
    {
        // Only sources that drop the zone (Snapchat here, from the SNAP_ name) take the home-zone guess.
        Picture("SNAP_20210615_100000.jpg", "2021:06:15 10:00:00");
        var settings = Settings.Default with { HomeTimeZone = "Europe/London" };

        var summary = await Run(PipelineKind.Gallery, settings);

        Assert.Empty(summary.Errors);
        var file = Assert.Single(Delivered());
        Assert.Contains("pipeline:tz-uncertain", Tag(file, "Keywords"), StringComparison.Ordinal);
    }

    // m133
    [Fact]
    public void Google_JSON_writes_geoData_from_gps_tags()
    {
        var media = Picture("geo.jpg");
        _exiftool.Execute(["-overwrite_original", "-GPSLatitude=51.5", "-GPSLatitudeRef=N",
            "-GPSLongitude=0.12", "-GPSLongitudeRef=W", media]);

        new SidecarWriter(_exiftool).Write(media, OutputLayout.GooglePhotos);

        using var json = JsonDocument.Parse(File.ReadAllText(media + ".json"));
        var geo = json.RootElement.GetProperty("geoData");
        Assert.Equal(51.5, geo.GetProperty("latitude").GetDouble(), 6);
        Assert.Equal(-0.12, geo.GetProperty("longitude").GetDouble(), 6);
    }

    // p154
    [Fact]
    public async Task TikTok_cover_is_embedded_in_the_video()
    {
        const string template = """
            {"Profile And Settings":{"Profile Info":{"ProfileMap":{"userName":"..","profilePhoto":"N/A"}}},
             "Post":{"Posts":{"VideoList":[{"Date":"2021-06-15 10:00:00","Link":"VIDEO_LINK","CoverImage":"COVER_LINK","Title":"t","Sound":"N/A","Likes":"3"}]}}}
            """;
        Text(Path.Combine(Source, "user_data_tiktok.json"),
            template.Replace("VIDEO_LINK", VideoLink).Replace("COVER_LINK", CoverLink));
        var clip = Clip(Path.Combine(_temp.Path, "clip.mp4"));
        var cover = Picture("cover.jpg");
        var fetch = new Fetch(r => r.RequestUri!.AbsolutePath.Contains("cover", StringComparison.Ordinal)
            ? Content(File.ReadAllBytes(cover), "image/jpeg")
            : Content(File.ReadAllBytes(clip), "video/mp4"));

        var summary = await Run(PipelineKind.TikTok, downloads: fetch);

        Assert.Empty(summary.Errors);
        var video = Assert.Single(Delivered(@"galleries\tiktok_user"));
        Assert.NotEqual("", Tag(video, "CoverArt"));
    }
}
