using System.Globalization;
using System.Net;
using System.Text.Json;
using MediaProcessing.Core.Diagnostics;

namespace MediaProcessing.Core.Geo;

public sealed record Place(
    string? City, string? State, string? Country, string? CountryCode, string? Venue, string? Category);

/// <summary>
/// Reverse geocoding with OpenStreetMap services. One request at a time, at least 1.1 s apart, and answers
/// are reused for nearby points.
/// </summary>
public sealed class Geocoder(HttpClient http, bool enabled, Func<TimeSpan, CancellationToken, Task>? delay = null)
{
    private const double CityRadius = 8047;
    private const double CountyRadius = 1609;
    private const double LargestRadius = 25000;
    private const int CacheLimit = 5000;
    private static readonly TimeSpan Spacing = TimeSpan.FromMilliseconds(1100);

    private static readonly Dictionary<string, string> Categories = new(StringComparer.Ordinal)
    {
        ["restaurant"] = "Restaurant",
        ["fast_food"] = "Restaurant",
        ["cafe"] = "Cafe",
        ["bar"] = "Bar",
        ["pub"] = "Bar",
        ["nightclub"] = "Nightclub",
        ["hotel"] = "Hotel",
        ["hostel"] = "Hotel",
        ["museum"] = "Museum",
        ["gallery"] = "Gallery",
        ["art_gallery"] = "Gallery",
        ["park"] = "Park",
        ["garden"] = "Park",
        ["nature_reserve"] = "Nature Reserve",
        ["beach"] = "Beach",
        ["viewpoint"] = "Viewpoint",
        ["stadium"] = "Stadium",
        ["sports_centre"] = "Sports Centre",
        ["gym"] = "Gym",
        ["fitness_centre"] = "Gym",
        ["cinema"] = "Cinema",
        ["theatre"] = "Theatre",
        ["library"] = "Library",
        ["school"] = "School",
        ["university"] = "University",
        ["college"] = "University",
        ["hospital"] = "Hospital",
        ["clinic"] = "Clinic",
        ["pharmacy"] = "Pharmacy",
        ["supermarket"] = "Supermarket",
        ["marketplace"] = "Market",
        ["mall"] = "Shopping Mall",
        ["department_store"] = "Shopping Mall",
        ["airport"] = "Airport",
        ["train_station"] = "Train Station",
        ["bus_station"] = "Bus Station",
        ["ferry_terminal"] = "Ferry Terminal",
        ["place_of_worship"] = "Place of Worship",
        ["church"] = "Place of Worship",
        ["mosque"] = "Place of Worship",
        ["temple"] = "Place of Worship",
        ["attraction"] = "Attraction",
        ["theme_park"] = "Theme Park",
        ["zoo"] = "Zoo",
        ["aquarium"] = "Aquarium",
    };

    private readonly Func<TimeSpan, CancellationToken, Task> _delay = delay ?? Task.Delay;
    private readonly List<(double Latitude, double Longitude, double Radius, Place Place)> _cache = [];
    private long? _lastRequest;

    public async Task<Place?> LookupAsync(double latitude, double longitude, CancellationToken cancel)
    {
        if (!enabled)
        {
            return null;
        }

        foreach (var known in _cache)
        {
            if (Metres(latitude, longitude, known.Latitude, known.Longitude) <= known.Radius)
            {
                return known.Place;
            }
        }

        var url = string.Create(CultureInfo.InvariantCulture,
            $"https://nominatim.openstreetmap.org/reverse?format=json&lat={latitude}&lon={longitude}&zoom=10&addressdetails=1");
        if (await GetAsync(url, cancel).ConfigureAwait(false) is not { } body)
        {
            return null;
        }

        using var document = JsonDocument.Parse(body);
        var root = document.RootElement;
        if (!root.TryGetProperty("address", out var address))
        {
            return null;
        }

        var city = Text(address, "city") ?? Text(address, "town") ?? Text(address, "village");
        var type = Text(root, "type");
        var place = new Place(
            city, Text(address, "state"), Text(address, "country"),
            Text(address, "country_code")?.ToUpperInvariant(), Text(root, "name"),
            type is not null && Categories.TryGetValue(type, out var category) ? category : null);
        if (_cache.Count < CacheLimit)
        {
            _cache.Add((latitude, longitude, Radius(root, latitude, longitude, city), place));
        }

        return place;
    }

    private static double Radius(JsonElement root, double latitude, double longitude, string? city)
    {
        if (city is null)
        {
            return CountyRadius;
        }

        if (root.TryGetProperty("boundingbox", out var box) && box.ValueKind == JsonValueKind.Array
            && box.GetArrayLength() == 4
            && double.TryParse(box[1].GetString(), CultureInfo.InvariantCulture, out var north)
            && double.TryParse(box[3].GetString(), CultureInfo.InvariantCulture, out var east))
        {
            return Math.Min(Metres(latitude, longitude, north, east), LargestRadius);
        }

        return CityRadius;
    }

    private async Task<string?> GetAsync(string url, CancellationToken cancel)
    {
        var failures = 0;
        var throttled = 0;
        while (true)
        {
            await SpaceAsync(cancel).ConfigureAwait(false);
            using var request = new HttpRequestMessage(HttpMethod.Get, url);
            request.Headers.UserAgent.ParseAdd("MediaProcessing/1.0");
            using var response = await http.SendAsync(request, cancel).ConfigureAwait(false);
            if (response.IsSuccessStatusCode)
            {
                return await response.Content.ReadAsStringAsync(cancel).ConfigureAwait(false);
            }

            if (response.StatusCode == HttpStatusCode.Forbidden)
            {
                throw new FatalRunException(
                    "The geocoding service refused this computer (403). Try later, or turn network lookups off.");
            }

            if (response.StatusCode == HttpStatusCode.TooManyRequests && ++throttled <= 5)
            {
                var wait = response.Headers.RetryAfter?.Delta ?? TimeSpan.FromSeconds(5);
                await _delay(wait + TimeSpan.FromMilliseconds(500), cancel).ConfigureAwait(false);
            }
            else if ((int)response.StatusCode >= 500 && ++failures < 3)
            {
                await _delay(TimeSpan.FromSeconds(Math.Pow(2, failures)), cancel).ConfigureAwait(false);
            }
            else
            {
                return null;
            }
        }
    }

    private async Task SpaceAsync(CancellationToken cancel)
    {
        if (_lastRequest is { } last)
        {
            var wait = Spacing - System.Diagnostics.Stopwatch.GetElapsedTime(last);
            if (wait > TimeSpan.Zero)
            {
                await _delay(wait, cancel).ConfigureAwait(false);
            }
        }

        _lastRequest = System.Diagnostics.Stopwatch.GetTimestamp();
    }

    private static string? Text(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.GetString() is { Length: > 0 } text ? text : null;

    /// <summary>Great circle distance.</summary>
    public static double Metres(double latitude1, double longitude1, double latitude2, double longitude2)
    {
        static double Radians(double degrees) => degrees * Math.PI / 180;
        var a = Math.Pow(Math.Sin(Radians(latitude2 - latitude1) / 2), 2)
            + (Math.Cos(Radians(latitude1)) * Math.Cos(Radians(latitude2))
                * Math.Pow(Math.Sin(Radians(longitude2 - longitude1) / 2), 2));
        return 2 * 6371000 * Math.Asin(Math.Sqrt(a));
    }
}
