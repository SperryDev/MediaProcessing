using System.Text.Json;
using MediaProcessing.Core.Models;
using MediaProcessing.Core.Services.Output;
using MediaProcessing.Core.Services.Tools;

namespace MediaProcessing.Core.Tests;

public sealed class SidecarRulesTests : IDisposable
{
    private static readonly string[] TakenAtPlusTwo = ["-overwrite_original", "-DateTimeOriginal=2021:06:15 10:00:00", "-OffsetTimeOriginal=+02:00"];
    private static readonly string[] Plasma = ["-size", "16x16", "plasma:fractal"];
    private static readonly string[] Names = ["Ann", "Bo", "Cy"];
    private static readonly string[] Ann = ["-overwrite_original", "-XMP-iptcExt:PersonInImage=Ann, Bo ,,Cy"];

    private readonly TempFolder _temp = new();
    private readonly ExifToolSession _exiftool = new();

    public void Dispose()
    {
        _exiftool.Dispose();
        _temp.Dispose();
    }

    private string Picture()
    {
        var path = Path.Combine(_temp.Path, "a.jpg");
        new ProcessRunner().RunAsync("magick", [.. Plasma, path], TimeSpan.FromMinutes(1), CancellationToken.None)
            .GetAwaiter().GetResult();
        Assert.True(File.Exists(path));
        return path;
    }

    private JsonElement Sidecar(string media)
    {
        new SidecarWriter(_exiftool).Write(media, OutputLayout.GooglePhotos);
        return JsonElement.Parse(File.ReadAllText(media + ".json"));
    }

    [Fact]
    public void Google_photos_time_is_epoch_seconds_in_utc()
    {
        var path = Picture();
        _exiftool.Execute([.. TakenAtPlusTwo, path]);

        var taken = Sidecar(path).GetProperty("photoTakenTime");

        // 10:00 at +02:00 is 08:00 UTC.
        Assert.Equal("1623744000", taken.GetProperty("timestamp").GetString());
    }

    [Fact]
    public void People_are_listed_one_by_one_with_blanks_dropped()
    {
        var path = Picture();
        _exiftool.Execute([.. Ann, path]);

        var people = Sidecar(path).GetProperty("people").EnumerateArray()
            .Select(p => p.GetProperty("name").GetString()).ToArray();

        Assert.Equal(Names, people);
    }
}
