using System.Net;
using System.Net.Http.Headers;
using MediaProcessing.Core.Models;
using MediaProcessing.Exports;

namespace MediaProcessing.Cli.Tests;

public sealed class ParityExportRuleTests : IDisposable
{
    private const string CoverLink = "https://p16.tiktokcdn.com/cover.jpeg?sig=1";

    private readonly TempFolder _temp = new();

    public void Dispose() => _temp.Dispose();

    private sealed class Routes(Func<Uri, HttpResponseMessage> reply) : HttpMessageHandler
    {
        public List<Uri> Requested { get; } = [];

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requested.Add(request.RequestUri!);
            return Task.FromResult(reply(request.RequestUri!));
        }
    }

    private static HttpResponseMessage Bytes(string type, HttpStatusCode status = HttpStatusCode.OK)
    {
        var content = new ByteArrayContent([1, 2, 3]);
        content.Headers.ContentType = new MediaTypeHeaderValue(type);
        return new HttpResponseMessage(status) { Content = content };
    }

    private static string TikTokJson(string links, string? cover = null) =>
        "{\"Profile And Settings\":{\"Profile Info\":{\"ProfileMap\":{\"userName\":\"sam\"}}}," +
        "\"Post\":{\"Posts\":{\"VideoList\":[{\"Date\":\"2021-06-15 10:00:00\",\"Link\":\"" + links + "\"" +
        (cover is null ? "" : ",\"CoverImage\":\"" + cover + "\"") + ",\"Title\":\"t\"}]}}}";

    private Task<ImportPlan> PrepareTikTok(Routes routes, string json)
    {
        var path = _temp.File("user_data_tiktok.json", json);
        return new TikTokImport(routes, (_, _) => Task.CompletedTask)
            .PrepareAsync(path, _temp.Path, new HashSet<string>(), CancellationToken.None);
    }

    [Fact]
    public void p103_Instagram_username_comes_from_personal_information()
    {
        var root = Path.Combine(_temp.Path, "export");
        _temp.File("export/personal_information.json", """{"profile_user":[{"string_map_data":{"Username":{"value":"sam"}}}]}""");
        _temp.File("export/media/posts/a.jpg");

        var plan = Assert.Single(InstagramImport.Prepare(root, _temp.Path));

        Assert.Equal("sam", Assert.Single(plan.Items).Info.Batch);
    }

    [Fact]
    public void p103_Instagram_username_falls_back_to_the_folder_name()
    {
        var root = Path.Combine(_temp.Path, "Jane Doe");
        _temp.File("Jane Doe/media/posts/a.jpg");

        var plan = Assert.Single(InstagramImport.Prepare(root, _temp.Path));

        Assert.Equal("Jane Doe", Assert.Single(plan.Items).Info.Batch);
    }

    [Fact]
    public void p104_Instagram_recognises_the_six_sections()
    {
        var root = Path.Combine(_temp.Path, "export");
        string[] sections = ["posts_1", "stories_1", "reels_1", "archived_posts_1", "profile_photos_1", "other_1"];
        foreach (var name in sections)
        {
            _temp.File($"export/your_instagram_activity/{name}.json",
                "[{\"title\":\"#sec_" + name + "\",\"media\":[{\"uri\":\"media/" + name + ".jpg\"}]}]");
            _temp.File($"export/media/{name}.jpg");
        }

        var plan = Assert.Single(InstagramImport.Prepare(root, _temp.Path));

        foreach (var name in sections)
        {
            var item = plan.Items.Single(i => Path.GetFileName(i.Path) == name + ".jpg");
            Assert.Contains("sec_" + name, item.Info.Keywords);
        }
    }

    [Fact]
    public void p108_Instagram_null_island_gps_is_rejected()
    {
        var root = Path.Combine(_temp.Path, "export");
        _temp.File("export/your_instagram_activity/posts_1.json", """
            [{"title":"null","media":[{"uri":"media/null.jpg","creation_timestamp":1623751200,
              "media_metadata":{"photo_exif_data":[{"latitude":0.00001,"longitude":0.00002}]}}]},
             {"title":"real","media":[{"uri":"media/real.jpg","creation_timestamp":1623751200,
              "media_metadata":{"photo_exif_data":[{"latitude":51.5,"longitude":-0.12}]}}]}]
            """);
        _temp.File("export/media/null.jpg");
        _temp.File("export/media/real.jpg");

        var plan = Assert.Single(InstagramImport.Prepare(root, _temp.Path));
        var nowhere = plan.Items.Single(i => Path.GetFileName(i.Path) == "null.jpg").Info;
        var real = plan.Items.Single(i => Path.GetFileName(i.Path) == "real.jpg").Info;

        Assert.Null(nowhere.Latitude);
        Assert.Null(nowhere.Longitude);
        Assert.Equal(51.5, real.Latitude);
        Assert.Equal(-0.12, real.Longitude);
    }

    [Fact]
    public async Task p138_TikTok_every_successful_link_of_an_entry_is_delivered()
    {
        var routes = new Routes(_ => Bytes("video/mp4"));
        var json = TikTokJson(string.Join("\\n", "https://v16.tiktokv.us/storage/v1/a?sig=1", "https://v16.tiktokv.us/storage/v1/b?sig=1"));

        var plan = await PrepareTikTok(routes, json);

        Assert.Equal(2, plan.Items.Count);
        Assert.Empty(plan.Problems);
    }

    [Fact]
    public async Task p138_TikTok_a_failed_link_does_not_stop_the_others()
    {
        var routes = new Routes(uri => uri.AbsolutePath.Contains("/a", StringComparison.Ordinal)
            ? Bytes("video/mp4", HttpStatusCode.NotFound)
            : Bytes("video/mp4"));
        var json = TikTokJson(string.Join("\\n", "https://v16.tiktokv.us/storage/v1/a?sig=1", "https://v16.tiktokv.us/storage/v1/b?sig=1"));

        var plan = await PrepareTikTok(routes, json);

        Assert.Single(plan.Items);
        Assert.Single(plan.Problems);
    }

    [Fact]
    public async Task p139_TikTok_cover_is_downloaded_only_for_the_first_video_link()
    {
        var routes = new Routes(uri => uri.Host == "p16.tiktokcdn.com" ? Bytes("image/jpeg") : Bytes("video/mp4"));
        var json = TikTokJson(string.Join("\\n", "https://v16.tiktokv.us/storage/v1/a?sig=1", "https://v16.tiktokv.us/storage/v1/b?sig=1"), CoverLink);

        var plan = await PrepareTikTok(routes, json);

        Assert.Equal(2, plan.Items.Count);
        Assert.NotNull(plan.Items[0].Info.Cover);
        Assert.Null(plan.Items[1].Info.Cover);
        Assert.Single(routes.Requested, u => u.Host == "p16.tiktokcdn.com");
    }
}
