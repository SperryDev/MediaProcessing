using System.Globalization;
using System.Net;
using System.Text.Json;
using MediaProcessing.Core.Exports;

namespace MediaProcessing.Core.Models;

public sealed record Place(
    string? City, string? State, string? Country, string? CountryCode, string? Venue, string? Category);
