using System.Globalization;
using System.Net;
using System.Text.Json;
using MediaProcessing.Core.Models;

namespace MediaProcessing.Core.Services.Geo;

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
    private const int VenueRadius = 50;
    private static readonly HashSet<string> AreaTypes = new(StringComparer.Ordinal)
    {
        "yes", "road", "residential", "administrative", "postcode", "city", "town", "village", "hamlet", "suburb",
        "municipality", "county", "state", "country",
    };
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
    private TimeSpan _spacing = Spacing;
    private readonly Dictionary<string, (string?, string?)> _venues = new(StringComparer.Ordinal);

    public async Task<Place?> LookupAsync(double latitude, double longitude, CancellationToken cancel)
    {
        if (!enabled)
        {
            return null;
        }

        foreach (var known in _cache)
        {
            var distance = Metres(latitude, longitude, known.Latitude, known.Longitude);
            if (distance > known.Radius)
            {
                continue;
            }

            if (distance <= VenueRadius)
            {
                return known.Place;
            }

            // The city is the same, the venue is not.
            var (venue, kind) = await VenueAsync(latitude, longitude, cancel).ConfigureAwait(false);
            return known.Place with { Venue = venue, Category = kind };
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
        // At this zoom the answer is usually the city itself, which is not a venue.
        var name = type is null || AreaTypes.Contains(type) ? null : Text(root, "name");
        var (venueName, venueKind) = name is null || name == city
            ? await VenueAsync(latitude, longitude, cancel).ConfigureAwait(false)
            : (name, Category(type!));
        var place = new Place(
            city, Text(address, "state"), Text(address, "country"),
            Text(address, "country_code")?.ToUpperInvariant(), venueName, venueKind);
        if (_cache.Count < CacheLimit)
        {
            _cache.Add((latitude, longitude, Radius(root, latitude, longitude, city), place));
        }

        return place;
    }

    /// <summary>Looks up one point of each group that lies close together, so that later lookups do not wait.</summary>
    public async Task WarmAsync(IEnumerable<(double Latitude, double Longitude)> points, CancellationToken cancel)
    {
        ArgumentNullException.ThrowIfNull(points);
        var centres = new List<(double Latitude, double Longitude)>();
        foreach (var (latitude, longitude) in points)
        {
            if (!centres.Exists(c => Metres(latitude, longitude, c.Latitude, c.Longitude) <= CityRadius))
            {
                centres.Add((latitude, longitude));
                await LookupAsync(latitude, longitude, cancel).ConfigureAwait(false);
            }
        }
    }

    // The nearest named amenity, shop or sight. Not finding one, or not reaching the service, is no error.
    private async Task<(string? Name, string? Category)> VenueAsync(
        double latitude, double longitude, CancellationToken cancel)
    {
        var spot = string.Create(CultureInfo.InvariantCulture, $"{latitude:F4},{longitude:F4}");
        if (_venues.TryGetValue(spot, out var known))
        {
            return known;
        }

        (string?, string?) found = (null, null);
        var query = string.Create(CultureInfo.InvariantCulture,
            $"[out:json][timeout:10];(node(around:{VenueRadius},{latitude},{longitude})[~'^(amenity|leisure|shop|tourism)$'~'.'];);out 1;");
        try
        {
            await SpaceAsync(cancel).ConfigureAwait(false);
            using var request = new HttpRequestMessage(HttpMethod.Post, "https://overpass-api.de/api/interpreter")
            {
                Content = new FormUrlEncodedContent([new("data", query)]),
            };
            request.Headers.UserAgent.ParseAdd("MediaProcessing/1.0");
            using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
            limit.CancelAfter(TimeSpan.FromSeconds(10));
            using var response = await http.SendAsync(request, limit.Token).ConfigureAwait(false);
            if (response.IsSuccessStatusCode)
            {
                using var document = JsonDocument.Parse(
                    await response.Content.ReadAsStringAsync(limit.Token).ConfigureAwait(false));
                found = Venue(document.RootElement);
            }
        }
        catch (Exception ex) when (ex is HttpRequestException or JsonException
            || (ex is OperationCanceledException && !cancel.IsCancellationRequested))
        {
            // The picture keeps its city without a venue.
        }

        if (_venues.Count < CacheLimit)
        {
            _venues[spot] = found;
        }

        return found;
    }

    private static (string?, string?) Venue(JsonElement root)
    {
        if (!root.TryGetProperty("elements", out var elements) || elements.GetArrayLength() == 0
            || !elements[0].TryGetProperty("tags", out var tags) || Text(tags, "name") is not { } name)
        {
            return (null, null);
        }

        var type = Text(tags, "amenity") ?? Text(tags, "leisure") ?? Text(tags, "shop") ?? Text(tags, "tourism");
        return (name, type is null ? null : Category(type));
    }

    private static string Category(string type) => Categories.TryGetValue(type, out var category)
        ? category
        : CultureInfo.InvariantCulture.TextInfo.ToTitleCase(type.Replace('_', ' '));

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
                wait += TimeSpan.FromMilliseconds(500);
                // A service that throttles is asked less often for the rest of the run.
                _spacing = TimeSpan.FromTicks(Math.Max(_spacing.Ticks, wait.Ticks / 2));
                await _delay(wait, cancel).ConfigureAwait(false);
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
            var wait = _spacing - System.Diagnostics.Stopwatch.GetElapsedTime(last);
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
