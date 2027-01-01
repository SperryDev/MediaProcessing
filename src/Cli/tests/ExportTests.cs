using System.IO.Compression;
using System.Net;
using System.Net.Http.Headers;
using System.Text;
using MediaProcessing.Conversion;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Geo;
using MediaProcessing.Core.Services.Metadata;
using MediaProcessing.Core.Services.Pipeline;
using MediaProcessing.Core.Services.Tools;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class ExportTests : IDisposable
{
    private const string Id = "0A1B2C3D-1111-2222-3333-444455556666";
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

    private sealed class Recorded(Func<HttpRequestMessage, HttpResponseMessage> reply) : HttpMessageHandler
    {
        public List<HttpRequestMessage> Requests { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            return Task.FromResult(reply(request));
        }
    }

    private static HttpResponseMessage Content(byte[] bytes, string type, HttpStatusCode status = HttpStatusCode.OK, long? length = null)
    {
        var content = new ByteArrayContent(bytes);
        content.Headers.ContentType = new MediaTypeHeaderValue(type);
        content.Headers.ContentLength = length ?? bytes.Length;
        return new HttpResponseMessage(status) { Content = content };
    }

    private static TikTokImport Importer(HttpMessageHandler handler) => new(handler, (_, _) => Task.CompletedTask);

    private Task<RunSummary> Run(PipelineKind pipeline, HttpMessageHandler? downloads = null, string? gallery = null) =>
        new GalleryPipeline(
            new PipelineServices(_runner, _exiftool, new Geocoder(new HttpClient(), enabled: false), (_, _) => Task.FromResult(true))
            {
                Importers = ExportImporters.All(),
                CreateConverter = () => new MediaConverter(new CjxlStub(_runner), _exiftool, new ConversionOptions()),
                CreateThumbnailer = () => new Thumbnailer(_runner, _exiftool),
                Downloads = downloads,
                Wait = (_, _) => Task.CompletedTask,
            },
            Settings.Default with { TempRoot = Path.Combine(_temp.Path, "tmp"), OutputLayout = OutputLayout.None })
            .RunAsync(new RunOptions(Source, Dest, pipeline, null, null, gallery, OriginalsPolicy.Keep, false, false), CancellationToken.None);

    private void Tool(string tool, params string[] arguments) =>
        Assert.Equal(0, _runner.RunAsync(tool, arguments, TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult().ExitCode);

    private string Picture(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        Tool("magick", "-size", "96x96", "plasma:fractal", path);
        return path;
    }

    private MediaTags Read(string path) => new ExifToolMetadataReader(_exiftool).Read(path);

    private string[] Delivered(string folder = "library")
    {
        var path = Path.Combine(Dest, folder);
        return Directory.Exists(path) ? [.. Directory.GetFiles(path).Order(StringComparer.OrdinalIgnoreCase)] : [];
    }

    private void Zip(string name, params (string Entry, string File)[] entries)
    {
        Directory.CreateDirectory(Source);
        using var zip = ZipFile.Open(Path.Combine(Source, name), ZipArchiveMode.Create);
        foreach (var (entry, file) in entries)
        {
            zip.CreateEntryFromFile(file, entry);
        }
    }

    private string Text(string name, string content) => _temp.File(name, content);

    [Fact]
    public async Task Snapchat_applies_memory_and_chat_maps_across_split_zips()
    {
        var main = Picture(Path.Combine(_temp.Path, "in", "main.jpg"));
        var overlay = Picture(Path.Combine(_temp.Path, "in", "overlay.png"));
        var chat = Picture(Path.Combine(_temp.Path, "in", "chat.jpg"));
        var orphan = Picture(Path.Combine(_temp.Path, "in", "orphan.jpg"));
        var memories = Text("m.json", $$"""
            {"Saved Media":[{"Date":"2021-06-15 10:00:00 UTC","Media Type":"Image",
            "Location":"Latitude, Longitude: 50.5, -3.25","Download Link":"https://x/?mid={{Id}}"}]}
            """);
        var chats = Text("c.json", """{"friend":[{"Media IDs":"b~abc | b~def","Created":"2021-06-16 11:00:00 UTC","Content":"hi","IsSender":true}]}""");
        Zip("mydata~1.zip", ("json/memories_history.json", memories), ($"memories/2021-06-15_{Id}-main.jpg", main),
            ($"memories/2021-06-15_{Id}-overlay.png", overlay));
        // The second part repeats a memory, which is a duplicate.
        Zip("mydata~1-2.zip", ("json/chat_history.json", chats), ("chat_media/2021-06-16_b~abc.jpg", chat),
            ("chat_media/2021-06-17_b~zzz.jpg", orphan), ($"memories/2021-06-15_{Id}-main.jpg", main));

        var summary = await Run(PipelineKind.Snapchat);

        Assert.Empty(summary.Errors);
        Assert.Equal((4, 1), (summary.Delivered, summary.Duplicates));
        var files = Delivered().Select(f => (Name: Path.GetFileName(f), Tags: Read(f))).ToList();
        var memory = files.Single(f => f.Name.Contains("-main", StringComparison.Ordinal));
        Assert.Equal("2021:06:15 10:00:00", memory.Tags.Find("DateTimeOriginal"));
        Assert.StartsWith("50.5", memory.Tags.Find("GPSLatitude"), StringComparison.Ordinal);
        Assert.Contains(files, f => f.Name.Contains("-overlay", StringComparison.Ordinal));
        var sent = files.Single(f => f.Tags.Find("DateTimeOriginal") == "2021:06:16 11:00:00");
        Assert.Contains("Sent", sent.Tags.Find("Subject") ?? sent.Tags.Find("Keywords"), StringComparison.Ordinal);
        Assert.Equal(2, Directory.GetFiles(Source, "*.zip").Length);
    }

    [Fact]
    public async Task Snapchat_matches_a_memory_by_date_and_time_when_the_name_has_no_id()
    {
        var picture = Picture(Path.Combine(_temp.Path, "in", "named.jpg"));
        var memories = Text("m.json", $$"""
            {"Saved Media":[{"Date":"2021-06-15 10:00:00 UTC","Download Link":"https://x/?mid={{Id}}"}]}
            """);
        Zip("mydata~3.zip", ("json/memories_history.json", memories), ("memories/2021-06-15_10-00-00.jpg", picture));

        await Run(PipelineKind.Snapchat);

        var tags = Read(Assert.Single(Delivered()));
        Assert.Equal("2021:06:15 10:00:00", tags.Find("DateTimeOriginal"));
        Assert.Equal(Id, tags.Find("Identifier"));
    }

    [Fact]
    public async Task A_TikTok_name_keeps_its_shape_as_a_folder_name()
    {
        var json = Text("t.json", """{"Profile And Settings":{"Profile Info":{"ProfileMap":{"userName":"a:b?"}}}}""");

        var plan = await Importer(new Recorded(_ => new HttpResponseMessage(HttpStatusCode.NotFound)))
            .PrepareAsync(json, Path.Combine(_temp.Path, "cache"), new HashSet<string>(), CancellationToken.None);

        Assert.Equal("a_b_", plan.Gallery);
    }

    [Fact]
    public async Task A_TikTok_entry_without_a_link_is_skipped()
    {
        var requests = 0;
        var json = Text("v.json", """{"Post":{"Posts":{"VideoList":[{"Date":"2021-06-15"},{"Link":"https://www.tiktok.com/a.mp4"}]}}}""");

        await Importer(new Recorded(_ =>
        {
            requests++;
            return new HttpResponseMessage(HttpStatusCode.NotFound);
        })).PrepareAsync(json, Path.Combine(_temp.Path, "cache"), new HashSet<string>(), CancellationToken.None);

        Assert.Equal(1, requests);
    }

    [Fact]
    public async Task Instagram_the_first_record_for_a_file_gives_its_text_and_escaped_paths_match()
    {
        var picture = Picture(Path.Combine(_temp.Path, "in", "a 1.jpg"));
        var profile = Text("p.json", """{"profile_user":[{"string_map_data":{"Username":{"value":"sam"}}}]}""");
        var posts = Text("posts.json", """
            [{"title":"first","media":[{"uri":"media/posts/a%201.jpg","creation_timestamp":1623751200}]},
             {"title":"second","media":[{"uri":"media\\posts\\a 1.jpg","creation_timestamp":1623751200}]}]
            """);
        Zip("instagram-sam-2021-07-01-c.zip", ("personal_information/personal_information.json", profile),
            ("your_instagram_activity/content/posts_1.json", posts), ("media/posts/a 1.jpg", picture));

        var summary = await Run(PipelineKind.Instagram);

        Assert.Empty(summary.Errors);
        Assert.Equal("first", Read(Assert.Single(Delivered())).Find("Description"));
    }

    [Fact]
    public async Task Instagram_a_file_under_other_is_imported_not_skipped()
    {
        var picture = Picture(Path.Combine(_temp.Path, "in", "b.jpg"));
        var profile = Text("p.json", """{"profile_user":[{"string_map_data":{"Username":{"value":"sam"}}}]}""");
        var other = Text("other.json", """
            [{"title":"kept","media":[{"uri":"media/other/b.jpg","creation_timestamp":1623751200}]}]
            """);
        Zip("instagram-sam-2021-07-01-d.zip", ("personal_information/personal_information.json", profile),
            ("your_instagram_activity/other/other_1.json", other), ("media/other/b.jpg", picture));

        var summary = await Run(PipelineKind.Instagram);

        Assert.Empty(summary.Errors);
        Assert.Equal("kept", Read(Assert.Single(Delivered())).Find("Description"));
    }

    [Fact]
    public async Task TikTok_video_without_a_cover_gets_no_cover_art()
    {
        var json = Text(@"source\user_data_tiktok.json", """
            {"Profile And Settings":{"Profile Info":{"ProfileMap":{"userName":"..","profilePhoto":"N/A"}}},
             "Post":{"Posts":{"VideoList":[{"Date":"2021-06-15 10:00:00","Link":"VIDEO_LINK","Title":"t","Sound":"N/A","Likes":"3"}]}}}
            """.Replace("VIDEO_LINK", VideoLink, StringComparison.Ordinal));
        var clip = Path.Combine(_temp.Path, "clip.mp4");
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", clip);
        var handler = new Recorded(_ => Content(File.ReadAllBytes(clip), "video/mp4"));

        var summary = await Run(PipelineKind.TikTok, handler);

        Assert.Empty(summary.Errors);
        Assert.Null(Read(Assert.Single(Delivered(@"galleries\tiktok_user"))).Find("CoverArt"));
    }

    [Fact]
    public async Task Snapchat_reads_the_gallery_folder_and_fails_on_a_missing_part()
    {
        Picture(Path.Combine(_temp.Path, "gallery", "a.jpg"));
        Directory.CreateDirectory(Source);

        var summary = await Run(PipelineKind.Snapchat, gallery: Path.Combine(_temp.Path, "gallery"));
        Assert.Equal(1, summary.Delivered);

        var file = Text("x.json", "{}");
        Zip("mydata~2.zip", ("json/a.json", file));
        Zip("mydata~2-3.zip", ("json/b.json", file));
        var error = await Assert.ThrowsAsync<FatalRunException>(() => Run(PipelineKind.Snapchat));
        Assert.Contains("Part 2", error.Message, StringComparison.Ordinal);
    }

    [Fact]
    public async Task Instagram_merges_parts_repairs_text_and_reports_missing_media()
    {
        var one = Picture(Path.Combine(_temp.Path, "in", "1.jpg"));
        var two = Picture(Path.Combine(_temp.Path, "in", "2.jpg"));
        var profile = Text("p.json", """{"profile_user":[{"string_map_data":{"Username":{"value":"sam"}}}]}""");
        // "Café 😀" as Instagram writes it: each UTF-8 byte as its own character.
        var mangled = Encoding.Latin1.GetString(Encoding.UTF8.GetBytes("Café 😀 #sea"));
        var posts = Text("posts.json", $$$"""
            [{"title":"{{{mangled}}}","media":[{"uri":"media/posts/a/1.jpg","creation_timestamp":1623751200}]},
             {"media":[{"uri":"media/posts/gone.jpg","creation_timestamp":1623751200}]}]
            """);
        var stories = Text("stories.json", """{"ig_stories":[{"uri":"media/stories/b/1.jpg","creation_timestamp":1623837600000,"title":"Déjà"}]}""");
        Zip("instagram-sam-2021-07-01-a.zip", ("personal_information/personal_information.json", profile),
            ("your_instagram_activity/content/posts_1.json", posts), ("media/posts/a/1.jpg", one));
        Zip("instagram-sam-2021-07-01-b.zip", ("your_instagram_activity/content/stories.json", stories),
            ("media/stories/b/1.jpg", two));

        var summary = await Run(PipelineKind.Instagram);

        Assert.Equal("media/posts/gone.jpg", Assert.Single(summary.Errors).Item);
        Assert.Equal(2, summary.Delivered);
        var files = Delivered();
        Assert.All(files, f => Assert.Contains("SAM", Path.GetFileName(f), StringComparison.Ordinal));
        var tags = files.Select(Read).ToList();
        var post = tags.Single(t => t.Find("DateTimeOriginal") == "2021:06:15 10:00:00");
        Assert.Equal("Café 😀 #sea", post.Find("Description"));
        Assert.Contains("sea", post.Find("Subject") ?? post.Find("Keywords"), StringComparison.Ordinal);
        Assert.Contains(tags, t => t.Find("DateTimeOriginal") == "2021:06:16 10:00:00" && t.Find("Description") == "Déjà");
    }

    [Theory]
    [InlineData("CafÃ©", "Café")]
    [InlineData("Café", "Café")]
    [InlineData("naïve ✓", "naïve ✓")]
    public void Only_damaged_text_is_repaired(string input, string expected) =>
        Assert.Equal(expected, InstagramImport.Repair(input));

    private string TikTokJson(params string[] links)
    {
        var videos = string.Join(",", links.Select(l =>
            $$"""{"Date":"2021-06-15 10:00:00","Link":"{{l}}","CoverImage":"{{CoverLink}}","Title":"t","Sound":"N/A","Likes":"3"}"""));
        return Text(@"source\user_data_tiktok.json", $$$$"""
            {"Profile And Settings":{"Profile Info":{"ProfileMap":{"userName":"..","profilePhoto":"N/A"}}},
             "Post":{"Posts":{"VideoList":[{{{{videos}}}}]}}}
            """);
    }

    [Fact]
    public async Task TikTok_delivers_videos_under_the_user_and_does_not_fetch_them_twice()
    {
        TikTokJson(VideoLink);
        var clip = Path.Combine(_temp.Path, "clip.mp4");
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", clip);
        var cover = Picture(Path.Combine(_temp.Path, "cover.jpg"));
        var handler = new Recorded(r => r.RequestUri!.AbsolutePath.Contains("cover", StringComparison.Ordinal)
            ? Content(File.ReadAllBytes(cover), "image/jpeg")
            : Content(File.ReadAllBytes(clip), "video/mp4"));

        var summary = await Run(PipelineKind.TikTok, handler);
        var again = await Run(PipelineKind.TikTok, handler);

        Assert.Empty(summary.Errors);
        Assert.Equal((1, 0), (summary.Delivered, again.Delivered));
        Assert.Single(Delivered(@"galleries\tiktok_user"));
        Assert.Equal(2, handler.Requests.Count);
        Assert.Equal("https://www.tiktok.com/", handler.Requests[0].Headers.Referrer!.ToString());
    }

    [Fact]
    public async Task A_TikTok_video_with_a_cover_gets_it_as_cover_art()
    {
        TikTokJson(VideoLink);
        var clip = Path.Combine(_temp.Path, "clip.mp4");
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", clip);
        var cover = Picture(Path.Combine(_temp.Path, "cover.jpg"));
        var handler = new Recorded(r => r.RequestUri!.AbsolutePath.Contains("cover", StringComparison.Ordinal)
            ? Content(File.ReadAllBytes(cover), "image/jpeg")
            : Content(File.ReadAllBytes(clip), "video/mp4"));

        var summary = await Run(PipelineKind.TikTok, handler);

        Assert.Empty(summary.Errors);
        Assert.NotNull(Read(Assert.Single(Delivered(@"galleries\tiktok_user"))).Find("CoverArt"));
    }

    [Fact]
    public async Task A_TikTok_run_records_each_delivered_source_in_tiktok_done()
    {
        TikTokJson(VideoLink);
        var clip = Path.Combine(_temp.Path, "clip.mp4");
        Tool("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc=s=64x64:d=1:r=10", "-pix_fmt", "yuv420p", clip);
        var handler = new Recorded(_ => Content(File.ReadAllBytes(clip), "video/mp4"));

        await Run(PipelineKind.TikTok, handler);

        var done = Path.Combine(Dest, ".mediaprocessing", "tiktok-done.txt");
        Assert.Single(File.ReadAllLines(done));
    }

    [Theory]
    [InlineData(HttpStatusCode.Forbidden, "video/mp4", null, 1)]
    [InlineData(HttpStatusCode.ServiceUnavailable, "video/mp4", null, 3)]
    [InlineData(HttpStatusCode.OK, "text/html", null, 1)]
    [InlineData(HttpStatusCode.OK, "video/mp4", 999L, 3)]
    public async Task A_failed_download_is_reported_and_not_kept(HttpStatusCode status, string type, long? length, int attempts)
    {
        var path = TikTokJson("https://v.tiktokcdn.com/a.mp4");
        var handler = new Recorded(_ => Content([1, 2, 3], type, status, length));

        var plan = await Importer(handler).PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None);

        Assert.Empty(plan.Items);
        Assert.Single(plan.Problems);
        Assert.Equal(attempts, handler.Requests.Count);
        Assert.Empty(Directory.GetFiles(plan.Root, "*.mp4"));
    }

    [Fact]
    public async Task A_partial_download_is_continued()
    {
        var path = TikTokJson("https://v.tiktokcdn.com/a.mp4");
        var root = Directory.CreateDirectory(Path.Combine(_temp.Path, "tiktok_user")).FullName;
        File.WriteAllBytes(Path.Combine(root, TikTokImport.Key("https://v.tiktokcdn.com/a.mp4") + ".mp4.part"), [1, 2]);
        var handler = new Recorded(r => r.RequestUri!.AbsolutePath.EndsWith("a.mp4", StringComparison.Ordinal)
            ? Content([3], "video/mp4", HttpStatusCode.PartialContent)
            : Content([9], "image/jpeg"));

        var plan = await Importer(handler).PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None);

        Assert.Equal(2, handler.Requests[0].Headers.Range!.Ranges.Single().From);
        Assert.Equal([1, 2, 3], File.ReadAllBytes(Assert.Single(plan.Items).Path));
    }

    [Theory]
    [InlineData("http://v.tiktokcdn.com/a.mp4")]
    [InlineData("https://tiktokcdn.com.example.org/a.mp4")]
    [InlineData("file:///c:/windows/win.ini")]
    public async Task Only_https_TikTok_hosts_are_contacted(string link)
    {
        var path = TikTokJson(link);
        var handler = new Recorded(_ => Content([1], "video/mp4"));

        var plan = await Importer(handler).PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None);

        Assert.Empty(handler.Requests);
        Assert.Single(plan.Problems);
    }

    [Fact]
    public async Task A_redirect_to_a_foreign_host_is_refused()
    {
        var path = TikTokJson("https://v.tiktokcdn.com/a.mp4");
        var handler = new Recorded(_ => new HttpResponseMessage(HttpStatusCode.Found)
        { Headers = { Location = new Uri("https://example.org/a.mp4") } });

        var plan = await Importer(handler).PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None);

        Assert.Single(handler.Requests);
        Assert.Single(plan.Problems);
    }

    [Fact]
    public async Task Expired_links_stop_the_run()
    {
        var path = TikTokJson([.. Enumerable.Range(0, 6).Select(i => $"https://v.tiktokcdn.com/{i}.mp4")]);
        var handler = new Recorded(_ => Content([1], "text/plain", HttpStatusCode.Forbidden));

        await Assert.ThrowsAsync<FatalRunException>(
            () => Importer(handler).PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None));
        Assert.Equal(5, handler.Requests.Count);
    }
}
