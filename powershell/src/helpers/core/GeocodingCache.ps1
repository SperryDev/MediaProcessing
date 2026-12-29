<#
.SYNOPSIS
    GPS reverse-geocoding with multi-level cache: L1/L2 in-memory, L3 SQLite, Nominatim API, Overpass API.
.DESCRIPTION
    L1 cache ($script:GeoCache): raw coordinate entries; Haversine <= 8047m (5 miles) counts as a hit.
    L2 cache ($script:CityRegistry): per-city bounding-box radius grouping.
    L3 cache ($script:GeoCacheDb): SQLite persistent DB (geocoding.db in source folder) -- survives across runs.
    Overpass API: OSM amenity lookup within 50m for venue name/category enrichment.
    APIs: Nominatim + Overpass (openstreetmap.org) -- no API key; shared rate-limit >= 1100ms.
#>

# ---------------------------------------------------------------------------
# Module-level state
# ---------------------------------------------------------------------------
$script:GeoCache              = [System.Collections.ArrayList]::new()
$script:GeoCacheMaxEntries    = 5000
$script:CityRegistry          = @{}
$script:NominatimFloorMs      = 1100
$script:NominatimLastCall     = [datetime]::MinValue
$script:NominatimConsec429    = 0
$script:OverpassCache         = @{}   # key: "{lat:F4}|{lon:F4}" -> {VenueName; VenueCategory}
$script:GeoCacheDb            = $null # open Microsoft.Data.Sqlite.SqliteConnection or $null
$script:OverpassTimeoutCount  = 0
$script:OverpassCallCount     = 0

function script:Add-GeoCacheEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Entry
    )

    if ($null -eq $script:GeoCache) {
        $script:GeoCache = [System.Collections.ArrayList]::new()
    }

    while ($script:GeoCache.Count -ge $script:GeoCacheMaxEntries) {
        $script:GeoCache.RemoveAt(0)
    }

    [void]$script:GeoCache.Add($Entry)
}

# OSM amenity/leisure/shop tag -> readable category
$script:OsmCategoryMap = @{
    'restaurant'      = 'Restaurant'
    'fast_food'       = 'Restaurant'
    'cafe'            = 'Cafe'
    'bar'             = 'Bar'
    'pub'             = 'Bar'
    'nightclub'       = 'Nightclub'
    'hotel'           = 'Hotel'
    'hostel'          = 'Hotel'
    'museum'          = 'Museum'
    'gallery'         = 'Gallery'
    'art_gallery'     = 'Gallery'
    'park'            = 'Park'
    'garden'          = 'Park'
    'nature_reserve'  = 'Nature Reserve'
    'beach'           = 'Beach'
    'viewpoint'       = 'Viewpoint'
    'stadium'         = 'Stadium'
    'sports_centre'   = 'Sports Centre'
    'gym'             = 'Gym'
    'fitness_centre'  = 'Gym'
    'cinema'          = 'Cinema'
    'theatre'         = 'Theatre'
    'library'         = 'Library'
    'school'          = 'School'
    'university'      = 'University'
    'college'         = 'University'
    'hospital'        = 'Hospital'
    'clinic'          = 'Clinic'
    'pharmacy'        = 'Pharmacy'
    'supermarket'     = 'Supermarket'
    'marketplace'     = 'Market'
    'mall'            = 'Shopping Mall'
    'department_store' = 'Shopping Mall'
    'airport'         = 'Airport'
    'train_station'   = 'Train Station'
    'bus_station'     = 'Bus Station'
    'ferry_terminal'  = 'Ferry Terminal'
    'place_of_worship' = 'Place of Worship'
    'church'          = 'Place of Worship'
    'mosque'          = 'Place of Worship'
    'temple'          = 'Place of Worship'
    'attraction'      = 'Attraction'
    'theme_park'      = 'Theme Park'
    'zoo'             = 'Zoo'
    'aquarium'        = 'Aquarium'
}

# ---------------------------------------------------------------------------
# Test-SqliteAvailable -- checks for Microsoft.Data.Sqlite assembly
# ---------------------------------------------------------------------------
function Test-SqliteAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        [void][System.Reflection.Assembly]::Load('Microsoft.Data.Sqlite')
        return $true
    }
    catch {
        return $false
    }
}

# ---------------------------------------------------------------------------
# Test-GeoTimeZoneAvailable -- checks for GeoTimeZone .NET library
# ---------------------------------------------------------------------------
function Test-GeoTimeZoneAvailable {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    try {
        [void][System.Reflection.Assembly]::Load('GeoTimeZone')
        return $true
    }
    catch {
        return $false
    }
}

# ---------------------------------------------------------------------------
# ConvertFrom-GpsToTimezone -- GPS coordinate to standard timezone offset.
# ---------------------------------------------------------------------------
function ConvertFrom-GpsToTimezone {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][double]$Latitude,
        [Parameter(Mandatory = $true)][double]$Longitude
    )

    if (-not (Test-GeoTimeZoneAvailable)) {
        return $null
    }

    try {
        return Get-StandardOffsetFromGps -Lat $Latitude -Lon $Longitude
    }
    catch {
        Write-Verbose "ConvertFrom-GpsToTimezone: failed for ($Latitude, $Longitude) — $($_.Exception.Message)"
        return $null
    }
}

# ---------------------------------------------------------------------------
# Get-HaversineDistance -- WGS-84 great-circle distance in metres
# ---------------------------------------------------------------------------
function Get-HaversineDistance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][double]$Lat1,
        [Parameter(Mandatory = $true)][double]$Lon1,
        [Parameter(Mandatory = $true)][double]$Lat2,
        [Parameter(Mandatory = $true)][double]$Lon2
    )
    $R  = 6371000.0
    $d1 = ($Lat2 - $Lat1) * [Math]::PI / 180.0
    $d2 = ($Lon2 - $Lon1) * [Math]::PI / 180.0
    $a  = [Math]::Sin($d1 / 2.0) * [Math]::Sin($d1 / 2.0) +
          [Math]::Cos($Lat1 * [Math]::PI / 180.0) * [Math]::Cos($Lat2 * [Math]::PI / 180.0) *
          [Math]::Sin($d2 / 2.0) * [Math]::Sin($d2 / 2.0)
    $c  = 2.0 * [Math]::Atan2([Math]::Sqrt($a), [Math]::Sqrt(1.0 - $a))
    return $R * $c
}

# ---------------------------------------------------------------------------
# script:Convert-GpsDmsToDecimal
#   Accepts: double, float, int, long, decimal string, or
#   DMS strings in two formats:
#     "40 deg 26' 46.56" N"   (exiftool verbose)
#     "48° 11' 35.82""        (MetadataExtractor / degree-symbol, optional direction)
#   Returns [double] or $null on failure.
# ---------------------------------------------------------------------------
$script:GpsDmsExiftoolRe     = [regex]::new('(\d+)\s+deg\s+(\d+)['']\s+(\d+(?:\.\d+)?)"?\s*([NSEW])')
$script:GpsDmsDegreeSymbolRe = [regex]::new('^(-?)(\d+)°\s*(\d+)['']\s*(\d+(?:\.\d+)?)["]?\s*([NSEW]?)$')
$script:GpsDmsCompactRe      = [regex]::new('^(\d+(?:\.\d+)?)\s*([NSEW])$')

function script:Convert-GpsDmsToDecimal {
    param([object]$Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [double]) { return $Value }
    if ($Value -is [float])  { return [double]$Value }
    if ($Value -is [int] -or $Value -is [long]) { return [double]$Value }

    $s = [string]$Value
    $plain = 0.0
    if ([double]::TryParse($s, [System.Globalization.NumberStyles]::Number,
            [System.Globalization.CultureInfo]::InvariantCulture, [ref]$plain)) {
        return $plain
    }
    # Full DMS exiftool: "40 deg 26' 46.56" N"
    $m = $script:GpsDmsExiftoolRe.Match($s)
    if ($m.Success) {
        $dec = [double]$m.Groups[1].Value + [double]$m.Groups[2].Value / 60.0 + [double]$m.Groups[3].Value / 3600.0
        if ($m.Groups[4].Value -eq 'S' -or $m.Groups[4].Value -eq 'W') { $dec = -$dec }
        return $dec
    }
    # DMS with degree symbol: "48° 11' 35.82"" or "-122° 7' 22.59"" (MetadataExtractor)
    # Direction letter is optional; negative sign may be embedded in degrees instead.
    $m = $script:GpsDmsDegreeSymbolRe.Match($s)
    if ($m.Success) {
        $dec = [double]$m.Groups[2].Value + [double]$m.Groups[3].Value / 60.0 + [double]$m.Groups[4].Value / 3600.0
        if ($m.Groups[5].Value -eq 'S' -or $m.Groups[5].Value -eq 'W') { $dec = -$dec }
        elseif ($m.Groups[1].Value -eq '-') { $dec = -$dec }
        return $dec
    }
    # Compact: "40.4462666666667N"
    $m = $script:GpsDmsCompactRe.Match($s)
    if ($m.Success) {
        $dec = [double]$m.Groups[1].Value
        if ($m.Groups[2].Value -eq 'S' -or $m.Groups[2].Value -eq 'W') { $dec = -$dec }
        return $dec
    }
    return $null
}

# ---------------------------------------------------------------------------
# script:Invoke-NominatimRequest
#   Single reverse-geocode HTTP request with dynamic rate limiting.
#   Throws on HTTP 403 (FATAL). Returns $null on 3x429, 3x5xx, or other errors.
# ---------------------------------------------------------------------------
function script:Invoke-NominatimRequest {
    param(
        [Parameter(Mandatory = $true)][double]$Lat,
        [Parameter(Mandatory = $true)][double]$Lon
    )
    $url = "https://nominatim.openstreetmap.org/reverse?format=json&lat=$Lat&lon=$Lon&zoom=10&addressdetails=1"
    $ua  = 'MediaProcessing-PowerShell/1.0'

    for ($attempt = 0; $attempt -lt 3; $attempt++) {
        $priorElapsedMs = ([datetime]::UtcNow - $script:NominatimLastCall).TotalMilliseconds
        if ($priorElapsedMs -lt $script:NominatimFloorMs) {
            $waitMs = [int][Math]::Ceiling($script:NominatimFloorMs - $priorElapsedMs)
            Start-Sleep -Milliseconds $waitMs
        }
        $script:NominatimLastCall = [datetime]::UtcNow
        $resp   = $null
        $status = 0

        try {
            $resp   = Invoke-WebRequest -Uri $url -Headers @{ 'User-Agent' = $ua } `
                        -UseBasicParsing -ErrorAction Stop
            $status = [int]$resp.StatusCode
        }
        catch {
            $ex = $_
            try {
                if ($null -ne $ex.Exception.Response) {
                    $status = [int]$ex.Exception.Response.StatusCode
                }
            }
            catch { $status = 0 }
        }

        if ($status -ge 200 -and $status -lt 300 -and $null -ne $resp) {
            $script:NominatimConsec429 = 0
            try { return $resp.Content | ConvertFrom-Json -ErrorAction Stop }
            catch { return $null }
        }

        if ($status -eq 403) {
            throw "Nominatim:403 - Access forbidden (HTTP 403). Resolve the block then re-run with the same -BatchJsonPath to resume."
        }

        if ($status -eq 429) {
            $script:NominatimConsec429++
            $retryAfter = 5
            try {
                if ($null -ne $resp -and $resp.Headers -and $resp.Headers['Retry-After']) {
                    $ra = [string]$resp.Headers['Retry-After']
                    $raNum = 0
                    if ([int]::TryParse($ra, [ref]$raNum) -and $raNum -gt 0) { $retryAfter = $raNum }
                }
            }
            catch { $retryAfter = 5 }
            $sleepMs = ($retryAfter * 1000) + 500
            $newFloor = [int]($sleepMs / 2)
            if ($newFloor -gt $script:NominatimFloorMs) { $script:NominatimFloorMs = $newFloor }
            if ($script:NominatimConsec429 -ge 3) { $script:NominatimFloorMs = 5000 }
            Start-Sleep -Milliseconds $sleepMs
            continue
        }

        if ($status -ge 500) {
            $backoffMs = [int]([Math]::Pow(2.0, $attempt + 1.0) * 1000.0)
            Start-Sleep -Milliseconds $backoffMs
            continue
        }

        Write-Verbose "GeocodingCache: unexpected status $status for lat=$Lat lon=$Lon"
        return $null
    }
    return $null
}

# ---------------------------------------------------------------------------
# script:Open-GeoCacheDb -- open (or create) the SQLite geocoding.db
#   Returns an open SqliteConnection or $null if SQLite is unavailable.
# ---------------------------------------------------------------------------
function script:Open-GeoCacheDb {
    param([Parameter(Mandatory = $true)][string]$DbPath)
    if (-not (Test-SqliteAvailable)) { return $null }
    try {
        $connType = [type]::GetType('Microsoft.Data.Sqlite.SqliteConnection, Microsoft.Data.Sqlite')
        if ($null -eq $connType) { return $null }
        $conn = [Activator]::CreateInstance($connType, "Data Source=$DbPath")
        $conn.Open()
        $ddl = @(
            "CREATE TABLE IF NOT EXISTS location_cache (
                lat REAL NOT NULL, lon REAL NOT NULL,
                city TEXT, state TEXT, country TEXT, country_code TEXT, display_name TEXT,
                venue_name TEXT, venue_category TEXT,
                PRIMARY KEY (ROUND(lat,6), ROUND(lon,6))
            )",
            "CREATE TABLE IF NOT EXISTS city_registry (
                city TEXT, state TEXT, country TEXT, country_code TEXT,
                center_lat REAL, center_lon REAL, radius_meters REAL, display_name TEXT,
                PRIMARY KEY (LOWER(city||'|'||state||'|'||country))
            )",
            "CREATE TABLE IF NOT EXISTS overpass_cache (
                lat_key TEXT NOT NULL, lon_key TEXT NOT NULL,
                venue_name TEXT, venue_category TEXT,
                PRIMARY KEY (lat_key, lon_key)
            )"
        )
        foreach ($sql in $ddl) {
            $cmd = $conn.CreateCommand()
            $cmd.CommandText = $sql
            $cmd.ExecuteNonQuery() | Out-Null
            $cmd.Dispose()
        }
        return $conn
    }
    catch {
        Write-Verbose "GeocodingCache: SQLite open failed: $_"
        return $null
    }
}

# ---------------------------------------------------------------------------
# script:Load-GeoCacheDbToMemory -- seed L1/L2/Overpass caches from SQLite
# ---------------------------------------------------------------------------
function script:Load-GeoCacheDbToMemory {
    param([Parameter(Mandatory = $true)][object]$Conn)
    try {
        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'SELECT lat, lon, city, state, country, country_code, display_name, venue_name, venue_category FROM location_cache'
        $reader = $cmd.ExecuteReader()
        while ($reader.Read()) {
            script:Add-GeoCacheEntry -Entry ([PSCustomObject]@{
                Lat           = $reader.GetDouble(0)
                Lon           = $reader.GetDouble(1)
                City          = if ($reader.IsDBNull(2)) { '' } else { $reader.GetString(2) }
                State         = if ($reader.IsDBNull(3)) { '' } else { $reader.GetString(3) }
                Country       = if ($reader.IsDBNull(4)) { '' } else { $reader.GetString(4) }
                CountryCode   = if ($reader.IsDBNull(5)) { '' } else { $reader.GetString(5) }
                DisplayName   = if ($reader.IsDBNull(6)) { '' } else { $reader.GetString(6) }
                VenueName     = if ($reader.IsDBNull(7)) { '' } else { $reader.GetString(7) }
                VenueCategory = if ($reader.IsDBNull(8)) { '' } else { $reader.GetString(8) }
            })
        }
        $reader.Close()
        $cmd.Dispose()

        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'SELECT city, state, country, country_code, center_lat, center_lon, radius_meters, display_name FROM city_registry'
        $reader = $cmd.ExecuteReader()
        while ($reader.Read()) {
            $city    = if ($reader.IsDBNull(0)) { '' } else { $reader.GetString(0) }
            $state   = if ($reader.IsDBNull(1)) { '' } else { $reader.GetString(1) }
            $country = if ($reader.IsDBNull(2)) { '' } else { $reader.GetString(2) }
            $key     = "$city|$state|$country".ToLowerInvariant()
            $script:CityRegistry[$key] = [PSCustomObject]@{
                City         = $city
                State        = $state
                Country      = $country
                CountryCode  = if ($reader.IsDBNull(3)) { '' } else { $reader.GetString(3) }
                CenterLat    = $reader.GetDouble(4)
                CenterLon    = $reader.GetDouble(5)
                RadiusMeters = $reader.GetDouble(6)
                DisplayName  = if ($reader.IsDBNull(7)) { '' } else { $reader.GetString(7) }
            }
        }
        $reader.Close()
        $cmd.Dispose()

        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'SELECT lat_key, lon_key, venue_name, venue_category FROM overpass_cache'
        $reader = $cmd.ExecuteReader()
        while ($reader.Read()) {
            $k = "$($reader.GetString(0))|$($reader.GetString(1))"
            $script:OverpassCache[$k] = [PSCustomObject]@{
                VenueName     = if ($reader.IsDBNull(2)) { '' } else { $reader.GetString(2) }
                VenueCategory = if ($reader.IsDBNull(3)) { '' } else { $reader.GetString(3) }
            }
        }
        $reader.Close()
        $cmd.Dispose()
    }
    catch {
        Write-Verbose "GeocodingCache: SQLite load failed: $_"
    }
}

# ---------------------------------------------------------------------------
# script:Write-GeoCacheEntryToDb -- INSERT OR IGNORE one L1 row into SQLite
# ---------------------------------------------------------------------------
function script:Write-GeoCacheEntryToDb {
    param(
        [Parameter(Mandatory = $true)][object]$Conn,
        [Parameter(Mandatory = $true)][object]$Entry
    )
    try {
        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'INSERT OR IGNORE INTO location_cache
            (lat, lon, city, state, country, country_code, display_name, venue_name, venue_category)
            VALUES ($lat,$lon,$city,$state,$country,$cc,$dn,$vn,$vc)'
        $cmd.Parameters.AddWithValue('$lat',   $Entry.Lat)          | Out-Null
        $cmd.Parameters.AddWithValue('$lon',   $Entry.Lon)          | Out-Null
        $cmd.Parameters.AddWithValue('$city',  $Entry.City)         | Out-Null
        $cmd.Parameters.AddWithValue('$state', $Entry.State)        | Out-Null
        $cmd.Parameters.AddWithValue('$country', $Entry.Country)    | Out-Null
        $cmd.Parameters.AddWithValue('$cc',    $Entry.CountryCode)  | Out-Null
        $cmd.Parameters.AddWithValue('$dn',    $Entry.DisplayName)  | Out-Null
        $cmd.Parameters.AddWithValue('$vn',    $(if ($Entry.PSObject.Properties.Name -contains 'VenueName') { $Entry.VenueName } else { '' }))     | Out-Null
        $cmd.Parameters.AddWithValue('$vc',    $(if ($Entry.PSObject.Properties.Name -contains 'VenueCategory') { $Entry.VenueCategory } else { '' })) | Out-Null
        $cmd.ExecuteNonQuery() | Out-Null
        $cmd.Dispose()
    }
    catch { Write-Verbose "GeocodingCache: SQLite L1 write failed: $_" }
}

# ---------------------------------------------------------------------------
# script:Write-CityRegistryEntryToDb -- INSERT OR IGNORE one L2 row into SQLite
# ---------------------------------------------------------------------------
function script:Write-CityRegistryEntryToDb {
    param(
        [Parameter(Mandatory = $true)][object]$Conn,
        [Parameter(Mandatory = $true)][object]$Entry
    )
    try {
        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'INSERT OR IGNORE INTO city_registry
            (city, state, country, country_code, center_lat, center_lon, radius_meters, display_name)
            VALUES ($city,$state,$country,$cc,$clat,$clon,$rad,$dn)'
        $cmd.Parameters.AddWithValue('$city',   $Entry.City)         | Out-Null
        $cmd.Parameters.AddWithValue('$state',  $Entry.State)        | Out-Null
        $cmd.Parameters.AddWithValue('$country', $Entry.Country)     | Out-Null
        $cmd.Parameters.AddWithValue('$cc',     $Entry.CountryCode)  | Out-Null
        $cmd.Parameters.AddWithValue('$clat',   $Entry.CenterLat)    | Out-Null
        $cmd.Parameters.AddWithValue('$clon',   $Entry.CenterLon)    | Out-Null
        $cmd.Parameters.AddWithValue('$rad',    $Entry.RadiusMeters) | Out-Null
        $cmd.Parameters.AddWithValue('$dn',     $Entry.DisplayName)  | Out-Null
        $cmd.ExecuteNonQuery() | Out-Null
        $cmd.Dispose()
    }
    catch { Write-Verbose "GeocodingCache: SQLite L2 write failed: $_" }
}

# ---------------------------------------------------------------------------
# script:Write-OverpassEntryToDb -- INSERT OR IGNORE one overpass row into SQLite
# ---------------------------------------------------------------------------
function script:Write-OverpassEntryToDb {
    param(
        [Parameter(Mandatory = $true)][object]$Conn,
        [Parameter(Mandatory = $true)][string]$LatKey,
        [Parameter(Mandatory = $true)][string]$LonKey,
        [Parameter(Mandatory = $true)][string]$VenueName,
        [Parameter(Mandatory = $true)][string]$VenueCategory
    )
    try {
        $cmd = $Conn.CreateCommand()
        $cmd.CommandText = 'INSERT OR IGNORE INTO overpass_cache
            (lat_key, lon_key, venue_name, venue_category) VALUES ($lk,$lok,$vn,$vc)'
        $cmd.Parameters.AddWithValue('$lk',  $LatKey)        | Out-Null
        $cmd.Parameters.AddWithValue('$lok', $LonKey)        | Out-Null
        $cmd.Parameters.AddWithValue('$vn',  $VenueName)     | Out-Null
        $cmd.Parameters.AddWithValue('$vc',  $VenueCategory) | Out-Null
        $cmd.ExecuteNonQuery() | Out-Null
        $cmd.Dispose()
    }
    catch { Write-Verbose "GeocodingCache: SQLite overpass write failed: $_" }
}

# ---------------------------------------------------------------------------
# Invoke-OverpassQuery -- OSM amenity lookup within 50m of a coordinate.
#   Returns PSCustomObject {VenueName; VenueCategory} or $null on miss/timeout.
#   Shares the Nominatim rate-limit clock (>= NominatimFloorMs between any API call).
# ---------------------------------------------------------------------------
function Invoke-OverpassQuery {
    [CmdletBinding()]
    [OutputType([object])]
    param(
        [Parameter(Mandatory = $true)][double]$Lat,
        [Parameter(Mandatory = $true)][double]$Lon
    )
    $latKey = $Lat.ToString('F4', [System.Globalization.CultureInfo]::InvariantCulture)
    $lonKey = $Lon.ToString('F4', [System.Globalization.CultureInfo]::InvariantCulture)
    $cacheKey = "$latKey|$lonKey"

    if ($script:OverpassCache.ContainsKey($cacheKey)) {
        return $script:OverpassCache[$cacheKey]
    }

    $script:OverpassCallCount++

    # Respect shared rate-limit clock (same floor as Nominatim)
    $priorElapsedMs = ([datetime]::UtcNow - $script:NominatimLastCall).TotalMilliseconds
    if ($priorElapsedMs -lt $script:NominatimFloorMs) {
        $waitMs = [int][Math]::Ceiling($script:NominatimFloorMs - $priorElapsedMs)
        Start-Sleep -Milliseconds $waitMs
    }
    $script:NominatimLastCall = [datetime]::UtcNow

    $query = "[out:json][timeout:10];(node(around:50,$Lat,$Lon)[~'^(amenity|leisure|shop|tourism)$'~'.'];);out 1;"
    $url   = "https://overpass-api.de/api/interpreter"
    $ua    = 'MediaProcessing-PowerShell/1.0'

    $result = $null
    try {
        $resp = Invoke-WebRequest -Uri $url -Method Post -Body "data=$([System.Uri]::EscapeDataString($query))" `
                    -Headers @{ 'User-Agent' = $ua } -UseBasicParsing -TimeoutSec 10 -ErrorAction Stop
        if ($resp.StatusCode -ge 200 -and $resp.StatusCode -lt 300) {
            $json = $resp.Content | ConvertFrom-Json -ErrorAction Stop
            if ($null -ne $json -and $json.PSObject.Properties.Name -contains 'elements' -and
                @($json.elements).Count -gt 0) {
                $el   = @($json.elements)[0]
                $tags = if ($el.PSObject.Properties.Name -contains 'tags') { $el.tags } else { $null }
                $venueName = ''
                $venueCategory = ''
                if ($null -ne $tags) {
                    if ($tags.PSObject.Properties.Name -contains 'name') { $venueName = $tags.name }
                    foreach ($tagKey in @('amenity', 'leisure', 'shop', 'tourism')) {
                        if ($tags.PSObject.Properties.Name -contains $tagKey -and
                            -not [string]::IsNullOrWhiteSpace($tags.$tagKey)) {
                            $rawCat = $tags.$tagKey
                            $venueCategory = if ($script:OsmCategoryMap.ContainsKey($rawCat)) {
                                $script:OsmCategoryMap[$rawCat]
                            } else {
                                (Get-Culture).TextInfo.ToTitleCase($rawCat.Replace('_', ' '))
                            }
                            break
                        }
                    }
                }
                $result = [PSCustomObject]@{ VenueName = $venueName; VenueCategory = $venueCategory }
            }
        }
    }
    catch {
        $script:OverpassTimeoutCount++
        $ratio = if ($script:OverpassCallCount -gt 0) { $script:OverpassTimeoutCount / $script:OverpassCallCount } else { 0 }
        if ($ratio -gt 0.1 -and $script:OverpassCallCount -ge 10) {
            Write-Verbose ("GeocodingCache: Overpass timeout rate {0:P0} ({1}/{2}) — consider reducing calls." -f `
                $ratio, $script:OverpassTimeoutCount, $script:OverpassCallCount)
        }
        $result = $null
    }

    # Cache the result (including $null miss as empty entry) so we don't retry
    $cacheValue = if ($null -ne $result) { $result } else {
        [PSCustomObject]@{ VenueName = ''; VenueCategory = '' }
    }
    $script:OverpassCache[$cacheKey] = $cacheValue

    if ($null -ne $script:GeoCacheDb) {
        script:Write-OverpassEntryToDb -Conn $script:GeoCacheDb -LatKey $latKey -LonKey $lonKey `
            -VenueName $cacheValue.VenueName -VenueCategory $cacheValue.VenueCategory
    }

    return $result
}

# ---------------------------------------------------------------------------
# Initialize-GeoCaches -- load L1 / L2 caches from a persisted batch object
# ---------------------------------------------------------------------------
function Initialize-GeoCaches {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$BatchObject = $null,
        # When set, skip the state-reset so existing cache entries are preserved.
        # Use this when appending per-chunk batch entries after Initialize-DestDir
        # has already seeded the global cache via a prior non-Append call.
        [switch]$Append,
        # Path to the source/dest folder where geocoding.db will be read/written.
        # When omitted, SQLite L3 is skipped and only batch JSON + in-memory caches are used.
        [Parameter(Mandatory = $false)][string]$DbFolder = ''
    )

    if (-not $Append) {
        $script:GeoCache             = [System.Collections.ArrayList]::new()
        $script:CityRegistry         = @{}
        $script:NominatimFloorMs     = 1100
        $script:NominatimLastCall    = [datetime]::MinValue
        $script:NominatimConsec429   = 0
        $script:OverpassCache        = @{}
        $script:OverpassTimeoutCount = 0
        $script:OverpassCallCount    = 0

        # Close any prior SQLite connection
        if ($null -ne $script:GeoCacheDb) {
            try { $script:GeoCacheDb.Close(); $script:GeoCacheDb.Dispose() } catch { Write-Verbose "GeocodingCache: error closing SQLite connection: $_" }
            $script:GeoCacheDb = $null
        }

        # Open SQLite L3 when a folder is provided
        if (-not [string]::IsNullOrWhiteSpace($DbFolder) -and (Test-Path -LiteralPath $DbFolder -PathType Container)) {
            $dbPath = Join-Path $DbFolder 'geocoding.db'
            $script:GeoCacheDb = script:Open-GeoCacheDb -DbPath $dbPath
            if ($null -ne $script:GeoCacheDb) {
                script:Load-GeoCacheDbToMemory -Conn $script:GeoCacheDb
            }
        }
    }

    if ($null -eq $BatchObject) { return }

    if ($BatchObject.PSObject.Properties.Name -contains 'locationCache' -and
        $null -ne $BatchObject.locationCache) {
        foreach ($entry in @($BatchObject.locationCache)) {
            if ($null -eq $entry) { continue }
            $latV = script:Convert-GpsDmsToDecimal -Value $entry.Lat
            $lonV = script:Convert-GpsDmsToDecimal -Value $entry.Lon
            if ($null -eq $latV -or $null -eq $lonV) { continue }
            script:Add-GeoCacheEntry -Entry ([PSCustomObject]@{
                Lat         = $latV
                Lon         = $lonV
                City        = [string]$entry.City
                State       = [string]$entry.State
                Country     = [string]$entry.Country
                CountryCode = if ($entry.PSObject.Properties.Name -contains 'CountryCode') { [string]$entry.CountryCode } else { '' }
                DisplayName = [string]$entry.DisplayName
            })
        }
    }

    if ($BatchObject.PSObject.Properties.Name -contains 'cityRegistry' -and
        $null -ne $BatchObject.cityRegistry) {
        foreach ($entry in @($BatchObject.cityRegistry)) {
            if ($null -eq $entry) { continue }
            $latV = script:Convert-GpsDmsToDecimal -Value $entry.CenterLat
            $lonV = script:Convert-GpsDmsToDecimal -Value $entry.CenterLon
            if ($null -eq $latV -or $null -eq $lonV) { continue }
            $radV = 8047.0
            try {
                if ($null -ne $entry.RadiusMeters) { $radV = [double]$entry.RadiusMeters }
            }
            catch { $radV = 8047.0 }
            $key = "$($entry.City)|$($entry.State)|$($entry.Country)".ToLowerInvariant()
            $script:CityRegistry[$key] = [PSCustomObject]@{
                CenterLat    = $latV
                CenterLon    = $lonV
                RadiusMeters = $radV
                City         = [string]$entry.City
                State        = [string]$entry.State
                Country      = [string]$entry.Country
                CountryCode  = if ($entry.PSObject.Properties.Name -contains 'CountryCode') { [string]$entry.CountryCode } else { '' }
                DisplayName  = [string]$entry.DisplayName
            }
        }
    }
}

# ---------------------------------------------------------------------------
# Export-GeoCaches -- flush L1/L2/Overpass to SQLite; write L1/L2 to batch object
# ---------------------------------------------------------------------------
function Export-GeoCaches {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$BatchObject
    )

    # Flush new entries to SQLite L3
    if ($null -ne $script:GeoCacheDb) {
        foreach ($entry in $script:GeoCache) {
            script:Write-GeoCacheEntryToDb -Conn $script:GeoCacheDb -Entry $entry
        }
        foreach ($k in $script:CityRegistry.Keys) {
            script:Write-CityRegistryEntryToDb -Conn $script:GeoCacheDb -Entry $script:CityRegistry[$k]
        }
        try { $script:GeoCacheDb.Close(); $script:GeoCacheDb.Dispose() } catch { Write-Verbose "GeocodingCache: error closing SQLite on export: $_" }
        $script:GeoCacheDb = $null
    }

    $BatchObject | Add-Member -NotePropertyName 'locationCache' -NotePropertyValue @($script:GeoCache) -Force
    $cityList = [System.Collections.ArrayList]::new()
    foreach ($k in $script:CityRegistry.Keys) { [void]$cityList.Add($script:CityRegistry[$k]) }
    $BatchObject | Add-Member -NotePropertyName 'cityRegistry' -NotePropertyValue @($cityList) -Force
}

# ---------------------------------------------------------------------------
# Get-LocationFromGPS -- public API
#   Checks L1 -> L2 -> Nominatim. Returns PSCustomObject {City; State; Country; DisplayName} or $null.
#   Throws on Nominatim HTTP 403 (caller must handle and flush batch).
# ---------------------------------------------------------------------------
function Get-LocationFromGPS {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][double]$Lat,
        [Parameter(Mandatory = $true)][double]$Lon
    )

    # L1: linear scan -- Haversine <= 8047m
    foreach ($entry in $script:GeoCache) {
        if ((Get-HaversineDistance -Lat1 $Lat -Lon1 $Lon -Lat2 $entry.Lat -Lon2 $entry.Lon) -le 8047.0) {
            return [PSCustomObject]@{
                City          = $entry.City
                State         = $entry.State
                Country       = $entry.Country
                CountryCode   = $entry.CountryCode
                DisplayName   = $entry.DisplayName
                VenueName     = if ($entry.PSObject.Properties.Name -contains 'VenueName') { $entry.VenueName } else { '' }
                VenueCategory = if ($entry.PSObject.Properties.Name -contains 'VenueCategory') { $entry.VenueCategory } else { '' }
            }
        }
    }

    # L2: city registry -- distance to city center <= RadiusMeters
    foreach ($key in $script:CityRegistry.Keys) {
        $cityEntry = $script:CityRegistry[$key]
        if ((Get-HaversineDistance -Lat1 $Lat -Lon1 $Lon -Lat2 $cityEntry.CenterLat -Lon2 $cityEntry.CenterLon) -le $cityEntry.RadiusMeters) {
            # L2 hit: no per-point venue data; attempt Overpass for venue enrichment
            $venueData = Invoke-OverpassQuery -Lat $Lat -Lon $Lon
            $newEntry = [PSCustomObject]@{
                Lat           = $Lat
                Lon           = $Lon
                City          = $cityEntry.City
                State         = $cityEntry.State
                Country       = $cityEntry.Country
                CountryCode   = $cityEntry.CountryCode
                DisplayName   = $cityEntry.DisplayName
                VenueName     = if ($null -ne $venueData) { $venueData.VenueName } else { '' }
                VenueCategory = if ($null -ne $venueData) { $venueData.VenueCategory } else { '' }
            }
            script:Add-GeoCacheEntry -Entry $newEntry
            if ($null -ne $script:GeoCacheDb) { script:Write-GeoCacheEntryToDb -Conn $script:GeoCacheDb -Entry $newEntry }
            return [PSCustomObject]@{
                City          = $cityEntry.City
                State         = $cityEntry.State
                Country       = $cityEntry.Country
                CountryCode   = $cityEntry.CountryCode
                DisplayName   = $cityEntry.DisplayName
                VenueName     = $newEntry.VenueName
                VenueCategory = $newEntry.VenueCategory
            }
        }
    }

    # Nominatim API call (may throw on 403)
    $raw = script:Invoke-NominatimRequest -Lat $Lat -Lon $Lon
    if ($null -eq $raw) { return $null }

    $addr        = $null
    $cityName    = ''
    $countyName  = ''
    $stateName   = ''
    $countryName = ''
    $countryCode = ''
    $nominatimVenueName     = ''
    $nominatimVenueCategory = ''
    if ($raw.PSObject.Properties.Name -contains 'address') { $addr = $raw.address }
    if ($null -ne $addr) {
        foreach ($f in @('city', 'town', 'village', 'hamlet', 'suburb', 'municipality')) {
            if ($addr.PSObject.Properties.Name -contains $f -and
                -not [string]::IsNullOrWhiteSpace($addr.$f)) {
                $cityName = $addr.$f
                break
            }
        }
        # Track county separately — never used as a city label, but cached at 1-mile radius
        # so nearby rural points don't repeatedly hit Nominatim.
        if ([string]::IsNullOrWhiteSpace($cityName) -and
            $addr.PSObject.Properties.Name -contains 'county' -and
            -not [string]::IsNullOrWhiteSpace($addr.county)) {
            $countyName = $addr.county
        }
        if ($addr.PSObject.Properties.Name -contains 'state')        { $stateName   = $addr.state }
        if ($addr.PSObject.Properties.Name -contains 'country')      { $countryName = $addr.country }
        if ($addr.PSObject.Properties.Name -contains 'country_code') { $countryCode = ([string]$addr.country_code).ToUpper() }
    }
    $display = ''
    if ($raw.PSObject.Properties.Name -contains 'display_name') { $display = $raw.display_name }

    # Extract venue name from Nominatim's top-level `name` field (present for POIs, absent for road/area geocodes)
    if ($raw.PSObject.Properties.Name -contains 'name' -and -not [string]::IsNullOrWhiteSpace($raw.name)) {
        $nominatimVenueName = $raw.name
    }
    # Extract venue category from Nominatim's `type` field when a meaningful class is present
    if ($raw.PSObject.Properties.Name -contains 'type' -and $raw.PSObject.Properties.Name -contains 'class') {
        $osmType = [string]$raw.type
        if ($script:OsmCategoryMap.ContainsKey($osmType)) {
            $nominatimVenueCategory = $script:OsmCategoryMap[$osmType]
        } elseif (-not [string]::IsNullOrWhiteSpace($osmType) -and $osmType -notin @('yes', 'road', 'residential', 'administrative', 'postcode')) {
            $nominatimVenueCategory = (Get-Culture).TextInfo.ToTitleCase($osmType.Replace('_', ' '))
        }
    }

    # When Nominatim has no venue name, try Overpass for a precise 50m POI lookup
    $finalVenueName     = $nominatimVenueName
    $finalVenueCategory = $nominatimVenueCategory
    if ([string]::IsNullOrWhiteSpace($finalVenueName)) {
        $overpassResult = Invoke-OverpassQuery -Lat $Lat -Lon $Lon
        if ($null -ne $overpassResult -and -not [string]::IsNullOrWhiteSpace($overpassResult.VenueName)) {
            $finalVenueName     = $overpassResult.VenueName
            $finalVenueCategory = $overpassResult.VenueCategory
        }
    }

    # Populate L1
    $l1Entry = [PSCustomObject]@{
        Lat           = $Lat
        Lon           = $Lon
        City          = $cityName
        State         = $stateName
        Country       = $countryName
        CountryCode   = $countryCode
        DisplayName   = $display
        VenueName     = $finalVenueName
        VenueCategory = $finalVenueCategory
    }
    script:Add-GeoCacheEntry -Entry $l1Entry
    if ($null -ne $script:GeoCacheDb) { script:Write-GeoCacheEntryToDb -Conn $script:GeoCacheDb -Entry $l1Entry }

    # Populate L2 (first time only per city/county key).
    # City results: use Nominatim bounding-box radius (capped at 25 km) so the full
    #   city footprint is covered without spilling into neighbouring cities.
    # County results (no city/town/village found): cache at 1-mile (1609 m) radius so
    #   nearby rural points skip Nominatim, but the small radius cannot swallow real
    #   cities elsewhere in the county. City label is intentionally left empty.
    $registryLabel = if (-not [string]::IsNullOrWhiteSpace($cityName)) { $cityName } else { $countyName }
    if (-not [string]::IsNullOrWhiteSpace($registryLabel)) {
        $cityKey = "$registryLabel|$stateName|$countryName".ToLowerInvariant()
        if (-not $script:CityRegistry.ContainsKey($cityKey)) {
            $isCountyResult = [string]::IsNullOrWhiteSpace($cityName)
            $radius    = if ($isCountyResult) { 1609.0 } else { 8047.0 }
            $centerLat = $Lat
            $centerLon = $Lon
            if (-not $isCountyResult) {
                if ($raw.PSObject.Properties.Name -contains 'lat') {
                    $parsed = script:Convert-GpsDmsToDecimal -Value $raw.lat
                    if ($null -ne $parsed) { $centerLat = $parsed }
                }
                if ($raw.PSObject.Properties.Name -contains 'lon') {
                    $parsed = script:Convert-GpsDmsToDecimal -Value $raw.lon
                    if ($null -ne $parsed) { $centerLon = $parsed }
                }
                if ($raw.PSObject.Properties.Name -contains 'boundingbox' -and
                    $null -ne $raw.boundingbox -and @($raw.boundingbox).Count -ge 4) {
                    try {
                        $bb   = @($raw.boundingbox)
                        $diag = Get-HaversineDistance -Lat1 ([double]$bb[0]) -Lon1 ([double]$bb[2]) `
                                                      -Lat2 ([double]$bb[1]) -Lon2 ([double]$bb[3])
                        $radius = [Math]::Min($diag / 2.0, 25000.0)
                    }
                    catch { $radius = 8047.0 }
                }
            }
            $l2Entry = [PSCustomObject]@{
                CenterLat    = $centerLat
                CenterLon    = $centerLon
                RadiusMeters = $radius
                City         = $cityName   # empty for county-only results
                State        = $stateName
                Country      = $countryName
                CountryCode  = $countryCode
                DisplayName  = $display
            }
            $script:CityRegistry[$cityKey] = $l2Entry
            if ($null -ne $script:GeoCacheDb) { script:Write-CityRegistryEntryToDb -Conn $script:GeoCacheDb -Entry $l2Entry }
        }
    }

    return [PSCustomObject]@{
        City          = $cityName
        State         = $stateName
        Country       = $countryName
        CountryCode   = $countryCode
        DisplayName   = $display
        VenueName     = $finalVenueName
        VenueCategory = $finalVenueCategory
    }
}

# ---------------------------------------------------------------------------
# Invoke-GeoPreCluster -- group GPS points into 8047m clusters and geocode
# each cluster representative, pre-populating L1/L2 caches so the per-file
# loop in Enrich-MediaMetadata is pure cache hits with no waiting.
# Input: array of [PSCustomObject]@{ Lat; Lon } (decimal degrees)
# Output: [PSCustomObject]@{ ClustersFound; Geocoded }
# ---------------------------------------------------------------------------
function Invoke-GeoPreCluster {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$GpsPoints,
        [Parameter(Mandatory = $false)][hashtable]$ProgressState = $null
    )
    $clusters = [System.Collections.ArrayList]::new()

    foreach ($pt in $GpsPoints) {
        $latV = script:Convert-GpsDmsToDecimal -Value $pt.Lat
        $lonV = script:Convert-GpsDmsToDecimal -Value $pt.Lon
        if ($null -eq $latV -or $null -eq $lonV) { continue }

        $assigned = $false
        foreach ($cl in $clusters) {
            if ((Get-HaversineDistance -Lat1 $latV -Lon1 $lonV -Lat2 $cl.CenterLat -Lon2 $cl.CenterLon) -le 8047.0) {
                $assigned = $true
                break
            }
        }
        if (-not $assigned) {
            [void]$clusters.Add([PSCustomObject]@{ CenterLat = $latV; CenterLon = $lonV })
        }
    }

    if ($ProgressState) { $ProgressState.Total = $clusters.Count; $ProgressState.Completed = 0 }

    $geocoded = 0
    foreach ($cl in $clusters) {
        $loc = Get-LocationFromGPS -Lat $cl.CenterLat -Lon $cl.CenterLon
        if ($null -ne $loc) { $geocoded++ }
        if ($ProgressState) { $ProgressState.Completed++ }
    }

    return [PSCustomObject]@{ ClustersFound = $clusters.Count; Geocoded = $geocoded }
}

# ---------------------------------------------------------------------------
# Get-GpsPointsFromFileRecords -- extract GPS points from pre-scanned records
# ---------------------------------------------------------------------------
function Get-GpsPointsFromFileRecords {
    [CmdletBinding()]
    [OutputType([object[]])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$FileRecords
    )
    $points = [System.Collections.ArrayList]::new()
    foreach ($rec in $FileRecords) {
        if ($rec.corrupt -or $rec.duplicate) { continue }
        $gps = if ($rec.PSObject.Properties.Name -contains 'gpsPreScan') { $rec.gpsPreScan } else { $null }
        if ($null -ne $gps -and $null -ne $gps.Lat -and $null -ne $gps.Lon) {
            [void]$points.Add([PSCustomObject]@{ Lat = $gps.Lat; Lon = $gps.Lon })
        }
    }
    return $points.ToArray()
}

# ---------------------------------------------------------------------------
# Get-GpsPointsFromBatchJson -- extract GPS coordinate pairs from a batch JSON
# ---------------------------------------------------------------------------
function Get-GpsPointsFromBatchJson {
    [CmdletBinding()]
    [OutputType([object[]])]
    param([Parameter(Mandatory = $true)][string]$BatchJsonPath)
    try {
        $batch = Read-BatchJson -Path $BatchJsonPath
        if (-not $batch -or -not $batch.folders) { return @() }
        $points = [System.Collections.ArrayList]::new()
        foreach ($folder in $batch.folders) {
            if (-not $folder.files) { continue }
            foreach ($rec in $folder.files) {
                if ($rec.corrupt -or $rec.duplicate) { continue }
                $meta = $rec.originalMeta
                if (-not $meta -or -not $meta.GPSLatitude -or -not $meta.GPSLongitude) { continue }
                $lat = script:Convert-GpsDmsToDecimal -Value $meta.GPSLatitude
                $lon = script:Convert-GpsDmsToDecimal -Value $meta.GPSLongitude
                if ($null -eq $lat -or $null -eq $lon) { continue }
                if ($meta.GPSLatitudeRef -and $meta.GPSLatitudeRef -match '^S') { $lat = -[Math]::Abs($lat) }
                if ($meta.GPSLongitudeRef -and $meta.GPSLongitudeRef -match '^W') { $lon = -[Math]::Abs($lon) }
                [void]$points.Add([PSCustomObject]@{ Lat = $lat; Lon = $lon })
            }
        }
        return $points.ToArray()
    }
    catch {
        Write-Verbose "Get-GpsPointsFromBatchJson: failed to extract GPS points: $_"
        return @()
    }
}

# ---------------------------------------------------------------------------
# Start-GeoPreClusterJob -- launch background thread job for geocoding
# ---------------------------------------------------------------------------
function Start-GeoPreClusterJob {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$ModulePath,
        # Pre-scanned GPS points from Read-MediaPreScan. When supplied the batch
        # JSON is not re-read for GPS extraction, saving an extra disk read and
        # allowing the job to start before per-chunk full metadata reads have run.
        [Parameter(Mandatory = $false)][AllowEmptyCollection()][object[]]$GpsPoints
    )
    try {
        $resolvedGpsPoints = if ($null -ne $GpsPoints -and $GpsPoints.Count -gt 0) {
            $GpsPoints
        }
        else {
            Get-GpsPointsFromBatchJson -BatchJsonPath $BatchJsonPath
        }
        if ($resolvedGpsPoints.Count -eq 0) {
            Write-Verbose 'Start-GeoPreClusterJob: no GPS points found; skipping background job.'
            return $null
        }
        if (-not $PSCmdlet.ShouldProcess($BatchJsonPath, 'Start background geocoding pre-cluster job')) { return $null }
        $progressState = [hashtable]::Synchronized(@{ Total = 0; Completed = 0 })
        Wait-PendingBatchWrite -Path $BatchJsonPath
        $resolvedModulePath = $ModulePath  # capture for $using: reference; also satisfies PSReviewUnusedParameter
        $job = Start-ThreadJob -ScriptBlock {
            Import-Module $using:resolvedModulePath -Force -DisableNameChecking -WarningAction SilentlyContinue
            $batch = Read-BatchJson -Path $using:BatchJsonPath
            Initialize-GeoCaches -BatchObject $batch
            Invoke-GeoPreCluster -GpsPoints $using:resolvedGpsPoints -ProgressState $using:progressState | Out-Null
            $export = [PSCustomObject]@{}
            Export-GeoCaches -BatchObject $export
            return $export
        }
        return [PSCustomObject]@{ Job = $job; ProgressState = $progressState }
    }
    catch {
        Write-Verbose "Start-GeoPreClusterJob: failed to launch background job: $_"
        return $null
    }
}

# ---------------------------------------------------------------------------
# Wait-GeoPreClusterJob -- await background geo pre-cluster job; return result
# ---------------------------------------------------------------------------
function Wait-GeoPreClusterJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$Job,
        [Parameter(Mandatory = $false)][hashtable]$ProgressState
    )
    $ok   = [PSCustomObject]@{ Success = $true;  Error403 = $false; ErrorMessage = '';  CacheData = $null }
    $fail = { param($msg, $is403) [PSCustomObject]@{ Success = $false; Error403 = $is403; ErrorMessage = $msg; CacheData = $null } }

    if ($null -eq $Job) { return $ok }

    # If still running, show progress bar while polling.
    if ($Job.State -eq 'Running' -and $null -ne $ProgressState) {
        # Spin until cluster-build phase sets Total (pure math, resolves in <1ms).
        $spinLimit = 500  # max 1 second of 2ms spins
        $spinCount = 0
        while ($ProgressState.Total -eq 0 -and $Job.State -eq 'Running' -and $spinCount -lt $spinLimit) {
            Start-Sleep -Milliseconds 2
            $spinCount++
        }
        if ($ProgressState.Total -gt 0) {
            Set-StepProgress -Label 'Geocoding (background)' -Current 0 -Total $ProgressState.Total -Unit 'clusters'
            while ($Job.State -eq 'Running') {
                Set-StepProgress -Label 'Geocoding (background)' -Current $ProgressState.Completed -Total $ProgressState.Total -Unit 'clusters'
                Start-Sleep -Milliseconds 250
            }
            Set-StepProgress -Label 'Geocoding (background)' -Current $ProgressState.Completed -Total $ProgressState.Total -Unit 'clusters'
        }
    }

    Wait-Job -Job $Job | Out-Null
    $cacheData = Receive-Job -Job $Job -ErrorAction SilentlyContinue

    $state = $Job.State
    Remove-Job -Job $Job -Force -ErrorAction SilentlyContinue

    switch ($state) {
        'Completed' {
            return [PSCustomObject]@{ Success = $true; Error403 = $false; ErrorMessage = ''; CacheData = $cacheData }
        }
        'Failed' {
            $reason = $null
            try { $reason = $Job.JobStateInfo.Reason.Message } catch { Write-Verbose "Wait-GeoPreClusterJob: could not read top-level job reason: $_" }
            if (-not $reason) {
                try { $reason = $Job.ChildJobs[0].JobStateInfo.Reason.Message } catch { Write-Verbose "Wait-GeoPreClusterJob: could not read child job reason: $_" }
            }
            if (-not $reason) { $reason = "$state" }
            $is403 = $reason -match 'Nominatim.*403|403.*Nominatim'
            return (& $fail $reason $is403)
        }
        default {
            return (& $fail "Job in unexpected state: $state" $false)
        }
    }
}
