using System.Globalization;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using MediaProcessing.Core.Diagnostics;

namespace MediaProcessing.Core.Exports;

/// <summary>
/// Downloads what a TikTok export lists. A file gets its final name only when it arrived complete; a partial
/// one is continued by the next run. A delivered link is remembered and not fetched again.
/// </summary>
public sealed class TikTokImport(HttpMessageHandler handler, Func<TimeSpan, CancellationToken, Task> wait)
{
    private const int Attempts = 3;
    private const int ExpiredAfter = 5;

    private static readonly string[] Hosts =
        ["tiktok.com", "tiktokv.com", "tiktokv.us", "tiktokv.eu", "tiktokcdn.com", "tiktokcdn-us.com", "tiktokcdn-eu.com"];

    private static readonly (string Name, string Value)[] Headers =
    [
        ("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"),
        ("Referer", "https://www.tiktok.com/"),
        ("Accept", "image/avif,image/webp,image/apng,video/mp4,*/*;q=0.8"),
        ("Accept-Language", "en-US,en;q=0.9"),
        ("sec-fetch-dest", "empty"),
        ("sec-fetch-mode", "cors"),
        ("sec-fetch-site", "cross-site"),
    ];

    private static readonly string[] KeywordFields =
        ["AIGeneratedContent", "Sound", "Location", "AddYoursText", "AlternateText", "NumberOfCollections", "Likes", "WhoCanView"];

    private static readonly string[] StillExtensions = [".jpg", ".jpeg", ".png"];

    private static readonly (string Name, string Extension, string Kind)[] ProfileAssets =
        [("profilePhoto", ".webp", "image"), ("profileVideo", ".mp4", "video")];

    private int _failures;
    private int _downloads;

    public static bool Allowed(Uri uri)
    {
        ArgumentNullException.ThrowIfNull(uri);
        return uri.Scheme == Uri.UriSchemeHttps && Hosts.Any(h =>
            uri.Host.Equals(h, StringComparison.OrdinalIgnoreCase)
            || uri.Host.EndsWith("." + h, StringComparison.OrdinalIgnoreCase));
    }

    /// <summary>Identifies a link by its path; the signature in the query changes with every export.</summary>
    public static string Key(string link)
    {
        var path = Uri.TryCreate(link, UriKind.Absolute, out var uri) ? uri.Host + uri.AbsolutePath : link;
        return Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(path)))[..16];
    }

    public async Task<ImportPlan> PrepareAsync(
        string source, string cache, IReadOnlySet<string> done, CancellationToken cancellation)
    {
        ArgumentNullException.ThrowIfNull(done);
        var path = File.Exists(source) ? source : Path.Combine(source, "user_data_tiktok.json");
        if (!File.Exists(path))
        {
            throw new FatalRunException($"'{path}' does not exist.");
        }

        var json = Json.Load(path);
        var profile = Json.Get(json, "Profile And Settings", "Profile Info", "ProfileMap") ?? default;
        var user = string.Concat((Json.Text(profile, "userName") ?? "").Split(Path.GetInvalidFileNameChars())).Trim('.', ' ');
        user = user.Length == 0 ? "tiktok_user" : user;
        var root = Directory.CreateDirectory(Path.Combine(cache, user)).FullName;
        var items = new List<ImportItem>();
        var problems = new List<(string, string)>();

        async Task<string?> Fetch(string link, string name, string kind)
        {
            try
            {
                var file = await DownloadAsync(link, Path.Combine(root, name), kind, cancellation).ConfigureAwait(false);
                _failures = 0;
                _downloads++;
                return file;
            }
            catch (Exception ex) when (ex is HttpRequestException or IOException or InvalidDataException)
            {
                problems.Add((link.Split('?')[0], ex.Message));
                if (_downloads == 0 && ++_failures >= ExpiredAfter)
                {
                    throw new FatalRunException(
                        "The TikTok links appear to have expired. Export your data from TikTok again and retry.", ex);
                }

                return null;
            }
        }

        foreach (var entry in Json.Items(Json.Get(json, "Post", "Posts", "VideoList")))
        {
            var links = (Json.Text(entry, "Link") ?? "").Split('\n', StringSplitOptions.TrimEntries | StringSplitOptions.RemoveEmptyEntries);
            var first = true;
            foreach (var link in links.Where(l => !done.Contains(Key(l))))
            {
                var video = link.Contains("tiktokv.us/storage/v1/", StringComparison.OrdinalIgnoreCase)
                    || link.Contains(".mp4", StringComparison.OrdinalIgnoreCase)
                    || link.Contains("mime_type=video", StringComparison.OrdinalIgnoreCase);
                var extension = video ? ".mp4" : StillExtensions
                    .FirstOrDefault(e => link.Contains(e, StringComparison.OrdinalIgnoreCase)) ?? ".webp";
                if (await Fetch(link, Key(link) + extension, video ? "video" : "image").ConfigureAwait(false) is not { } file)
                {
                    continue;
                }

                string? cover = null;
                if (video && first && Json.Text(entry, "CoverImage") is { } coverLink)
                {
                    cover = await Fetch(coverLink, Key(link) + "_cover.jpg", "image").ConfigureAwait(false);
                }

                first = false;
                items.Add(new ImportItem(file, Describe(entry, cover)));
            }
        }

        foreach (var (name, fallback, kind) in ProfileAssets)
        {
            if (Json.Text(profile, name) is { } link && !done.Contains(Key(link))
                && await Fetch(link, Key(link) + fallback, kind).ConfigureAwait(false) is { } file)
            {
                var info = new ImportInfo();
                info.Fields["XMP:Source"] = "TikTok";
                info.Keywords.Add("TikTok profile");
                items.Add(new ImportItem(file, info));
            }
        }

        return new ImportPlan(root, items) { Gallery = user, Problems = problems };
    }

    private static ImportInfo Describe(JsonElement entry, string? cover)
    {
        var info = new ImportInfo
        {
            Cover = cover,
            // The export gives UTC times.
            Utc = DateTimeOffset.TryParse(
                Json.Text(entry, "Date"), CultureInfo.InvariantCulture, DateTimeStyles.AssumeUniversal, out var date)
                ? date
                : null,
        };
        if (Json.Text(entry, "Title") is { } title)
        {
            info.Describe(title);
        }

        info.Fields["XMP:Source"] = "TikTok";
        info.Fields["IPTC:Source"] = "TikTok";
        info.Keywords.AddRange(KeywordFields.Where(f => Json.Text(entry, f) is not null)
            .Select(f => $"{f}: {Json.Text(entry, f)}"));
        return info;
    }

    private async Task<string> DownloadAsync(string link, string target, string kind, CancellationToken cancellation)
    {
        if (File.Exists(target))
        {
            return target;
        }

        if (!Uri.TryCreate(link, UriKind.Absolute, out var uri) || !Allowed(uri))
        {
            throw new InvalidDataException("The link does not point to TikTok over https.");
        }

        for (var attempt = 1; ; attempt++)
        {
            try
            {
                await AttemptAsync(uri, target, kind, cancellation).ConfigureAwait(false);
                return target;
            }
            catch (Exception ex) when (attempt < Attempts && IsTransient(ex))
            {
                await wait(TimeSpan.FromSeconds(attempt * 2), cancellation).ConfigureAwait(false);
            }
        }
    }

    private static bool IsTransient(Exception ex) => ex switch
    {
        HttpRequestException http => http.StatusCode is null or HttpStatusCode.TooManyRequests or >= HttpStatusCode.InternalServerError,
        IOException => true,
        _ => false,
    };

    private async Task AttemptAsync(Uri uri, string target, string kind, CancellationToken cancellation)
    {
        var part = target + ".part";
        var have = File.Exists(part) ? new FileInfo(part).Length : 0;
        using var client = new HttpClient(handler, disposeHandler: false);
        HttpResponseMessage response;
        // Redirects are followed by hand so that every hop is checked.
        for (var hops = 0; ; hops++)
        {
            using var request = new HttpRequestMessage(HttpMethod.Get, uri);
            foreach (var (name, value) in Headers)
            {
                request.Headers.TryAddWithoutValidation(name, value);
            }

            if (have > 0)
            {
                request.Headers.Range = new(have, null);
            }

            response = await client.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellation).ConfigureAwait(false);
            if (response.Headers.Location is not { } next || (int)response.StatusCode is < 300 or > 399)
            {
                break;
            }

            response.Dispose();
            uri = next.IsAbsoluteUri ? next : new Uri(uri, next);
            if (hops >= 5 || !Allowed(uri))
            {
                throw new InvalidDataException("The link redirects away from TikTok.");
            }
        }

        using (response)
        {
            response.EnsureSuccessStatusCode();
            var type = response.Content.Headers.ContentType?.MediaType ?? "";
            if (!type.StartsWith(kind + "/", StringComparison.OrdinalIgnoreCase) && type != "application/octet-stream")
            {
                throw new InvalidDataException($"Expected {kind} content but received '{type}'.");
            }

            var resumed = response.StatusCode == HttpStatusCode.PartialContent && have > 0;
            var expected = response.Content.Headers.ContentLength;
            var output = new FileStream(part, resumed ? FileMode.Append : FileMode.Create);
            await using (output.ConfigureAwait(false))
            {
                await response.Content.CopyToAsync(output, cancellation).ConfigureAwait(false);
            }

            var received = new FileInfo(part).Length - (resumed ? have : 0);
            if (received == 0 || (expected is { } length && received != length))
            {
                throw new IOException("The download is incomplete.");
            }
        }

        File.Move(part, target);
    }
}
