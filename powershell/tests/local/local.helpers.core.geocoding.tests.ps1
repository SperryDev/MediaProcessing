. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
$__modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force

# region ── local.geocoding-cache.tests.ps1 ──

InModuleScope MediaProcessing {
Describe "local.helpers.core.geocoding-cache" {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 15) {
                throw "Test exceeded 15s timeout"
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context "ConvertFrom-GpsToTimezone" {
        It "returns a timezone offset when GeoTimeZone is available" {
            Mock -CommandName Test-GeoTimeZoneAvailable -ModuleName MediaProcessing -MockWith { return $true }
            Mock -CommandName Get-StandardOffsetFromGps -ModuleName MediaProcessing -MockWith {
                param([double]$Lat, [double]$Lon)
                $Lat | Should -Be 51.5074
                $Lon | Should -Be -0.1278
                return '+00:00'
            }

            $result = ConvertFrom-GpsToTimezone -Latitude 51.5074 -Longitude -0.1278
            $result | Should -Be '+00:00'
            Assert-MockCalled -CommandName Get-StandardOffsetFromGps -ModuleName MediaProcessing -Times 1 -Exactly
        }

        It "returns null when GeoTimeZone is unavailable" {
            Mock -CommandName Test-GeoTimeZoneAvailable -ModuleName MediaProcessing -MockWith { return $false }
            Mock -CommandName Get-StandardOffsetFromGps -ModuleName MediaProcessing -MockWith {
                throw 'Get-StandardOffsetFromGps should not run when GeoTimeZone is unavailable'
            }

            $result = ConvertFrom-GpsToTimezone -Latitude 51.5074 -Longitude -0.1278
            $result | Should -BeNullOrEmpty
            Assert-MockCalled -CommandName Get-StandardOffsetFromGps -ModuleName MediaProcessing -Times 0 -Exactly
        }
    }

    # ---------------------------------------------------------------------------
    Context "Get-HaversineDistance" {
        It "returns 0 for identical coordinates" {
            $d = Get-HaversineDistance -Lat1 40.0 -Lon1 -74.0 -Lat2 40.0 -Lon2 -74.0
            $d | Should -BeExactly 0.0
        }

        It "returns approximately 1609m for ~1 mile separation" {
            # 1 degree latitude ~= 111.3 km; 1/100 degree ~= 1113m; 0.0144 deg ~= 1.6km
            $d = Get-HaversineDistance -Lat1 40.0 -Lon1 -74.0 -Lat2 40.01448 -Lon2 -74.0
            $d | Should -BeGreaterThan 1500
            $d | Should -BeLessThan 1800
        }

        It "returns a positive distance for negative latitude inputs" {
            $d = Get-HaversineDistance -Lat1 -33.8688 -Lon1 151.2093 -Lat2 -33.8745 -Lon2 151.2067
            $d | Should -BeGreaterThan 0
        }

        It "returns ~111300m for 1 degree latitude difference" {
            $d = Get-HaversineDistance -Lat1 0.0 -Lon1 0.0 -Lat2 1.0 -Lon2 0.0
            $d | Should -BeGreaterThan 110000
            $d | Should -BeLessThan 112000
        }
    }

    # ---------------------------------------------------------------------------
    Context "Initialize-GeoCaches" {
        It "initializes empty state when BatchObject is null" {
            { Initialize-GeoCaches -BatchObject $null } | Should -Not -Throw
        }

        It "evicts oldest L1 entries when GeoCache reaches configured cap" {
            Initialize-GeoCaches -BatchObject $null
            $oldMax = $script:GeoCacheMaxEntries
            try {
                $script:GeoCacheMaxEntries = 3
                for ($i = 1; $i -le 5; $i++) {
                    script:Add-GeoCacheEntry -Entry ([PSCustomObject]@{
                        Lat = [double]$i
                        Lon = [double](-$i)
                        City = "City$i"
                        State = 'ST'
                        Country = 'US'
                        CountryCode = 'US'
                        DisplayName = "City$i"
                    })
                }

                $script:GeoCache.Count | Should -Be 3
                @($script:GeoCache | Select-Object -ExpandProperty City) | Should -Be @('City3', 'City4', 'City5')
            }
            finally {
                $script:GeoCacheMaxEntries = $oldMax
            }
        }

        It "loads locationCache entries from batch object" {
            $fakeBatch = [PSCustomObject]@{
                locationCache = @(
                    [PSCustomObject]@{ Lat = 40.7128; Lon = -74.0060; City = 'New York'; State = 'New York'; Country = 'United States'; DisplayName = 'New York, NY, US' }
                )
            }
            Initialize-GeoCaches -BatchObject $fakeBatch
            # A point nearby should hit L1 cache
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                throw "Should not call Nominatim when L1 cache hits"
            }
            $loc = Get-LocationFromGPS -Lat 40.715 -Lon -74.005
            $loc | Should -Not -BeNullOrEmpty
            $loc.City | Should -Be 'New York'
        }

        It "loads cityRegistry entries from batch object" {
            $fakeBatch = [PSCustomObject]@{
                cityRegistry = @(
                    [PSCustomObject]@{
                        CenterLat = 51.5074; CenterLon = -0.1278; RadiusMeters = 15000
                        City = 'London'; State = 'England'; Country = 'United Kingdom'
                        DisplayName = 'London, England, UK'
                    }
                )
            }
            Initialize-GeoCaches -BatchObject $fakeBatch
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                throw "Should not call Nominatim when L2 cache hits"
            }
            # Point within 15km of London center
            $loc = Get-LocationFromGPS -Lat 51.515 -Lon -0.1278
            $loc | Should -Not -BeNullOrEmpty
            $loc.City | Should -Be 'London'
        }

        It "skips cache entries with invalid GPS values gracefully" {
            $fakeBatch = [PSCustomObject]@{
                locationCache = @(
                    [PSCustomObject]@{ Lat = 'notanumber'; Lon = 'alsonotanumber'; City = 'Bad'; State = ''; Country = ''; DisplayName = '' }
                )
            }
            { Initialize-GeoCaches -BatchObject $fakeBatch } | Should -Not -Throw
        }
    }

    # ---------------------------------------------------------------------------
    Context "Export-GeoCaches" {
        It "writes locationCache to the batch object" {
            Initialize-GeoCaches -BatchObject $null
            # Manually seed L1 cache via a mocked API response
            $fakeResp = [PSCustomObject]@{
                Content    = '{"address":{"city":"TestCity","state":"TestState","country":"Testland"},"display_name":"TestCity","lat":"10.0","lon":"20.0","boundingbox":["9.9","10.1","19.9","20.1"]}'
                StatusCode = 200
                Headers    = @{}
            }
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith { return $fakeResp }
            [void](Get-LocationFromGPS -Lat 10.0 -Lon 20.0)

            $batchOut = [PSCustomObject]@{}
            Export-GeoCaches -BatchObject $batchOut
            $batchOut.PSObject.Properties.Name | Should -Contain 'locationCache'
            @($batchOut.locationCache).Count | Should -BeGreaterThan 0
        }

        It "writes cityRegistry to the batch object" {
            $fakeResp = [PSCustomObject]@{
                Content    = '{"address":{"city":"CacheCity","state":"CacheState","country":"Cacheland"},"display_name":"CacheCity","lat":"30.0","lon":"50.0","boundingbox":["29.9","30.1","49.9","50.1"]}'
                StatusCode = 200
                Headers    = @{}
            }
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith { return $fakeResp }
            Initialize-GeoCaches -BatchObject $null
            [void](Get-LocationFromGPS -Lat 30.0 -Lon 50.0)

            $batchOut = [PSCustomObject]@{}
            Export-GeoCaches -BatchObject $batchOut
            $batchOut.PSObject.Properties.Name | Should -Contain 'cityRegistry'
            @($batchOut.cityRegistry).Count | Should -BeGreaterThan 0
        }
    }

    # ---------------------------------------------------------------------------
    Context "Get-LocationFromGPS - L1 cache" {
        BeforeEach {
            Initialize-GeoCaches -BatchObject $null
        }

        It "returns a cached result for a point within 8047m (L1 hit)" {
            $seedBatch = [PSCustomObject]@{
                locationCache = @(
                    [PSCustomObject]@{ Lat = 48.8566; Lon = 2.3522; City = 'Paris'; State = 'Ile-de-France'; Country = 'France'; DisplayName = 'Paris, France' }
                )
            }
            Initialize-GeoCaches -BatchObject $seedBatch
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                throw "Nominatim should not be called on L1 hit"
            }
            # Point ~1km from Paris center -- should be L1 hit
            $loc = Get-LocationFromGPS -Lat 48.861 -Lon 2.355
            $loc.City | Should -Be 'Paris'
        }

        It "returns null when no cache entry exists and API is mocked to return null" {
            Initialize-GeoCaches -BatchObject $null
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                $r = [PSCustomObject]@{ Content = 'null'; StatusCode = 200; Headers = @{} }
                return $r
            }
            $loc = Get-LocationFromGPS -Lat 0.0 -Lon 0.0
            # null content parses to $null, so result is $null
            $loc | Should -BeNullOrEmpty
        }
    }

    # ---------------------------------------------------------------------------
    Context "Invoke-GeoPreCluster" {
        BeforeEach { Initialize-GeoCaches -BatchObject $null }

        It "returns ClustersFound=1 for two nearby points" {
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                [PSCustomObject]@{
                    Content    = '{"address":{"city":"NearCity","state":"St","country":"Co"},"display_name":"NearCity","lat":"40.0","lon":"-74.0","boundingbox":["39.9","40.1","-74.1","-73.9"]}'
                    StatusCode = 200
                    Headers    = @{}
                }
            }
            $pts = @(
                [PSCustomObject]@{ Lat = 40.0; Lon = -74.0 },
                [PSCustomObject]@{ Lat = 40.001; Lon = -74.001 }   # ~140m apart
            )
            $res = Invoke-GeoPreCluster -GpsPoints $pts
            $res.ClustersFound | Should -Be 1
        }

        It "returns ClustersFound=2 for two distant points (>8047m)" {
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                [PSCustomObject]@{
                    Content    = '{"address":{"city":"SomeCity","state":"St","country":"Co"},"display_name":"SomeCity","lat":"0","lon":"0","boundingbox":["-0.1","0.1","-0.1","0.1"]}'
                    StatusCode = 200
                    Headers    = @{}
                }
            }
            # ~110km apart (1 degree latitude)
            $pts = @(
                [PSCustomObject]@{ Lat = 40.0; Lon = -74.0 },
                [PSCustomObject]@{ Lat = 41.0; Lon = -74.0 }
            )
            $res = Invoke-GeoPreCluster -GpsPoints $pts
            $res.ClustersFound | Should -Be 2
        }

        It "handles empty GPS points array gracefully" {
            $res = Invoke-GeoPreCluster -GpsPoints @()
            $res.ClustersFound | Should -Be 0
            $res.Geocoded | Should -Be 0
        }

        It "skips points with invalid GPS values" {
            Mock -CommandName Invoke-WebRequest -ModuleName MediaProcessing -MockWith {
                [PSCustomObject]@{
                    Content    = '{"address":{"city":"ValidCity","state":"St","country":"Co"},"display_name":"ValidCity","lat":"10","lon":"20","boundingbox":["9","11","19","21"]}'
                    StatusCode = 200
                    Headers    = @{}
                }
            }
            $pts = @(
                [PSCustomObject]@{ Lat = 'bad'; Lon = 'bad' },
                [PSCustomObject]@{ Lat = 10.0; Lon = 20.0 }
            )
            $res = Invoke-GeoPreCluster -GpsPoints $pts
            $res.ClustersFound | Should -Be 1
        }
    }
}
} # end InModuleScope MediaProcessing

# endregion ── local.geocoding-cache.tests.ps1 ──

# region ── local.geocoding-cache.geo-precluster-job.tests.ps1 ──

Describe "local.helpers.core.geocoding-cache.geo-precluster-job" {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"
        $modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }
    }
    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) {
                throw "Test exceeded 30s timeout"
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Get-GpsPointsFromBatchJson" {

        It "returns empty array for batch with no folders" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{ folders = @() }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 0
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "returns empty array when records have no GPS fields" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{ originalFileName = 'a.jpg'; originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2024:01:01 00:00:00' } }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 0
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "returns correct Lat/Lon objects for valid GPS records" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'photo.jpg'
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude    = '40.7128'
                                        GPSLongitude   = '74.0060'
                                        GPSLatitudeRef = 'N'
                                        GPSLongitudeRef = 'W'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 1
                $result[0].Lat | Should -Be 40.7128
                $result[0].Lon | Should -Be -74.006
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "skips corrupt records" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'bad.jpg'
                                    corrupt          = $true
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude  = '40.0'
                                        GPSLongitude = '74.0'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 0
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "skips duplicate records" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'dup.jpg'
                                    duplicate        = $true
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude  = '40.0'
                                        GPSLongitude = '74.0'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 0
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "applies GPSLatitudeRef S negation" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'sydney.jpg'
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude    = '33.8688'
                                        GPSLongitude   = '151.2093'
                                        GPSLatitudeRef = 'S'
                                        GPSLongitudeRef = 'E'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $result = Get-GpsPointsFromBatchJson -BatchJsonPath $tmp
                @($result).Count | Should -Be 1
                $result[0].Lat | Should -BeLessThan 0
                $result[0].Lat | Should -Be -33.8688
                $result[0].Lon | Should -Be 151.2093
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "returns empty array without throwing when BatchJsonPath does not exist" {
            $nonExistent = Join-Path $env:TEMP "does_not_exist_$([guid]::NewGuid().ToString('N')).json"
            # Call directly (not via scriptblock) so $result is set in the current scope.
            # The function must not throw; catching here would cause test failure.
            $result = Get-GpsPointsFromBatchJson -BatchJsonPath $nonExistent
            @($result).Count | Should -Be 0
        }
    }

    # ---------------------------------------------------------------------------
    Context "Start-GeoPreClusterJob" {

        It "returns null when batch has no GPS points" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{ folders = @() }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $modPath = (Get-Module MediaProcessing).Path
                $result = Start-GeoPreClusterJob -BatchJsonPath $tmp -ModulePath $modPath
                $result | Should -BeNullOrEmpty
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "returns PSCustomObject with Job and ProgressState when GPS points exist" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            $wrapper = $null
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'photo.jpg'
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude    = '40.7128'
                                        GPSLongitude   = '74.0060'
                                        GPSLatitudeRef = 'N'
                                        GPSLongitudeRef = 'W'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                $modPath = (Get-Module MediaProcessing).Path
                $wrapper = Start-GeoPreClusterJob -BatchJsonPath $tmp -ModulePath $modPath
                $wrapper | Should -Not -BeNullOrEmpty
                $wrapper.Job | Should -Not -BeNullOrEmpty
                $wrapper.ProgressState | Should -Not -BeNullOrEmpty
                $wrapper.ProgressState.Total | Should -BeOfType [int]
            }
            finally {
                if ($null -ne $wrapper -and $null -ne $wrapper.Job) {
                    Stop-Job  -Job $wrapper.Job -ErrorAction SilentlyContinue
                    Remove-Job -Job $wrapper.Job -Force -ErrorAction SilentlyContinue
                }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        It "returns null non-fatally when job launch fails" {
            $tmp = Join-Path $env:TEMP "geo_test_$([guid]::NewGuid().ToString('N')).json"
            try {
                $batch = [PSCustomObject]@{
                    folders = @(
                        [PSCustomObject]@{
                            path  = 'TestFolder'
                            files = @(
                                [PSCustomObject]@{
                                    originalFileName = 'photo.jpg'
                                    originalMeta     = [PSCustomObject]@{
                                        GPSLatitude  = '40.7128'
                                        GPSLongitude = '74.0060'
                                    }
                                }
                            )
                        }
                    )
                }
                $batch | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $tmp
                Mock -CommandName Start-ThreadJob -ModuleName MediaProcessing -MockWith { throw 'simulated launch failure' }
                $modPath = (Get-Module MediaProcessing).Path
                $result = $null
                { $result = Start-GeoPreClusterJob -BatchJsonPath $tmp -ModulePath $modPath } | Should -Not -Throw
                $result | Should -BeNullOrEmpty
            }
            finally {
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # ---------------------------------------------------------------------------
    Context "Wait-GeoPreClusterJob" {

        It "returns Success=true immediately for null job" {
            $result = Wait-GeoPreClusterJob -Job $null
            $result.Success   | Should -BeTrue
            $result.Error403  | Should -BeFalse
            $result.CacheData | Should -BeNullOrEmpty
        }

        It "returns Success=true and CacheData after a completed job" {
            $job = Start-ThreadJob -ScriptBlock {
                Start-Sleep -Milliseconds 50
                return [PSCustomObject]@{ locationCache = @(); cityRegistry = @() }
            }
            $result = Wait-GeoPreClusterJob -Job $job
            $result.Success      | Should -BeTrue
            $result.Error403     | Should -BeFalse
            $result.ErrorMessage | Should -BeNullOrEmpty
            $result.CacheData    | Should -Not -BeNullOrEmpty
            $result.CacheData.PSObject.Properties.Name | Should -Contain 'locationCache'
            $result.CacheData.PSObject.Properties.Name | Should -Contain 'cityRegistry'
        }

        It "returns Success=false Error403=false for generic job failure" {
            $job = Start-ThreadJob -ScriptBlock { throw "something broke" }
            $result = Wait-GeoPreClusterJob -Job $job
            $result.Success  | Should -BeFalse
            $result.Error403 | Should -BeFalse
            $result.ErrorMessage | Should -Not -BeNullOrEmpty
        }

        It "returns Success=false Error403=true for 403 job failure" {
            $job = Start-ThreadJob -ScriptBlock { throw "Nominatim 403 Forbidden" }
            $result = Wait-GeoPreClusterJob -Job $job
            $result.Success  | Should -BeFalse
            $result.Error403 | Should -BeTrue
        }

        It "removes the job after completion" {
            $job = Start-ThreadJob -ScriptBlock {
                Start-Sleep -Milliseconds 50
                return [PSCustomObject]@{ locationCache = @(); cityRegistry = @() }
            }
            $jobId = $job.Id
            Wait-GeoPreClusterJob -Job $job | Out-Null
            $remaining = Get-Job -Id $jobId -ErrorAction SilentlyContinue
            $remaining | Should -BeNullOrEmpty
        }
    }
}

# endregion ── local.geocoding-cache.geo-precluster-job.tests.ps1 ──
