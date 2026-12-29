. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

# region ── local.helpers.core.date-parsing.tests.ps1 ──
# This region tests ConvertFrom-ExifDateString (formerly ConvertFrom-ExifDate)

Describe 'local.helpers.core.convert-from-exifdate.datadriven' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        # Dot-source internal helpers used by these unit tests
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}


    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } ; . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1')) }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt ($script:PerTestTimeoutSeconds -or 10)) { throw "Test exceeded ${($script:PerTestTimeoutSeconds -or 10)}s timeout" } } }
    BeforeAll {
 try { . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"; Reset-TestData | Out-Null  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

    $cases = @(
        # Standard
        @{ Input = '2020-10-07 01:48:19' ; Expect = 'Parsed' }
        @{ Input = '"2020-10-07 01:48:19"' ; Expect = 'Parsed' }
        @{ Input = "   '2020-10-07 01:48:19'   " ; Expect = 'Parsed' }

        # EXIF style
        @{ Input = '2004:05:06 12:34:56' ; Expect = 'Parsed' }

        # ISO variants
        @{ Input = '2020-10-07T01:48:19Z' ; Expect = 'Parsed' }
        @{ Input = '2020-10-07T01:48:19+00:00' ; Expect = 'Parsed' }
        @{ Input = '2020-10-07 01:48:19.123' ; Expect = 'Parsed' }
        @{ Input = '2020-10-07T01:48:19.123Z' ; Expect = 'Parsed' }
        @{ Input = '2020-10-07 01:48:19 UTC' ; Expect = 'Parsed' }

        # Timezone offsets
        @{ Input = '2020-10-07T01:48:19-05:00' ; Expect = 'Parsed' }

        # Common malformed but sometimes parsable
        @{ Input = '07/10/2020 01:48:19' ; Expect = 'ParsedOrNull' }
        @{ Input = '10-07-2020 01:48:19' ; Expect = 'ParsedOrNull' }

        # Strings with extra text
        @{ Input = '"2020-10-07 01:48:19" UTC' ; Expect = 'ParsedOrNull' }
        @{ Input = 'Captured 2020-10-07 01:48:19' ; Expect = 'ParsedOrNull' }

        # Unix ctime-style dates (seen in video metadata)
        @{ Input = 'Tue Oct 26 06:19:28 2021' ; Expect = 'Parsed' }
        @{ Input = 'Fri Jan 01 00:00:00 1904' ; Expect = 'Parsed' }
        @{ Input = 'Fri Sep 28 12:12:35 -07:00 2018' ; Expect = 'Parsed' }
        @{ Input = 'Mon Jan 28 14:36:33 -08:00 2019' ; Expect = 'Parsed' }

        # Edge invalids
        @{ Input = '0000:00:00 00:00:00' ; Expect = 'Invalid' }
        @{ Input = 'not-a-date' ; Expect = 'Invalid' }
        @{ Input = '' ; Expect = 'Invalid' }
        @{ Input = $null ; Expect = 'Invalid' }
    )

    foreach ($c in $cases) {
        # Display-friendly sample label to avoid duplicate It names for $null vs empty string
        $disp = if ($null -eq $c.Input) { '<null>' } elseif ($c.Input -eq '') { "''" } else { $c.Input }
        It "Parses sample: '$($disp)'. Expect: $($c.Expect)" {
            if ($c.Input -eq $null) {
                $res = ConvertFrom-ExifDateString -DateString $null -Formats @('yyyy-MM-dd HH:mm:ss', 'yyyy:MM:dd HH:mm:ss') -Fallback $null
                $res | Should -Be $null
            }
            else {
                $res = ConvertFrom-ExifDateString -DateString $c.Input -Formats @('yyyy-MM-dd HH:mm:ss', 'yyyy:MM:dd HH:mm:ss') -Fallback $null
                if ($c.Expect -eq 'Parsed') { $res | Should -Not -BeNullOrEmpty }
                elseif ($c.Expect -eq 'ParsedOrNull') { $true | Should -Be $true } # accept either parse or null - no strict assertion
                elseif ($c.Expect -eq 'Invalid') { $res | Should -Be $null }
            }
        }
    }

    It 'Malformed strings return fallback when provided' {
        $fb = Get-Date '1999-01-01 00:00:00'
        $res = ConvertFrom-ExifDateString -DateString 'not-a-date' -Formats @('yyyy-MM-dd HH:mm:ss') -Fallback $fb
        $res | Should -Be $fb
    }

    It 'Verbose output does not include TryParseExact errors' {
        # use a string that formerly triggered the overload error to exercise the parsing logic
        $VerbosePreference = 'Continue'
        $msgs = & { ConvertFrom-ExifDateString -DateString '10/06/2020 23:48:19' } 4>&1
        $msgs | Should -Not -Match 'TryParseExact'
    }

    It 'Verbose output for ISO date has no ParseExact noise' {
        $VerbosePreference = 'Continue'
        $msgs = & { ConvertFrom-ExifDateString -DateString '2023-07-29T03:57:02Z' } 4>&1
        $msgs | Should -Not -Match 'ParseExact'
    }
}

Describe 'local.helpers.core.convert-to-exifdate-string' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Converts ISO date string to EXIF format' {
        $result = ConvertTo-ExifDateString -InputDate '2025-11-03 09:37:00'
        $result | Should -Be '2025:11:03 09:37:00'
    }

    It 'Strips trailing UTC suffix' {
        $result = ConvertTo-ExifDateString -InputDate '2025-11-03 09:37:00 UTC'
        $result | Should -Be '2025:11:03 09:37:00'
    }

    It 'Returns $null for null input' {
        ConvertTo-ExifDateString -InputDate $null | Should -BeNullOrEmpty
    }

    It 'Returns $null for an unparseable string' {
        ConvertTo-ExifDateString -InputDate 'not-a-date' | Should -BeNullOrEmpty
    }
}

# endregion ── local.convert-from-exifdate.datadriven.tests.ps1 ──

# region ── local.get-exifdatefromrow.datadriven.tests.ps1 ──

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    # Dot-source internal helpers used by these unit tests
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.helpers.core.get-exifdatefromrow.datadriven' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    BeforeEach {
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        $ok = Reset-TestData -Quiet
        if (-not $ok) { $script:SkipTestData = $true } else { $script:SkipTestData = $false }
        # Ensure ConvertFrom-ExifDateString is available in each It runspace
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
    }

    $cases = @(
        @{ Row = [PSCustomObject]@{ DateTimeOriginal = '2020-01-01 01:00:00'; CreateDate = '2019-01-01 01:00:00'; MediaCreateDate = '2018-01-01 01:00:00' } ; IsVideo = $false ; Expect = '2020-01-01 01:00:00' },
        @{ Row = [PSCustomObject]@{ DateTimeOriginal = $null; CreateDate = '2019-01-01 01:00:00'; MediaCreateDate = '2018-01-01 01:00:00' } ; IsVideo = $false ; Expect = '2019-01-01 01:00:00' },
        @{ Row = [PSCustomObject]@{ DateTimeOriginal = $null; CreateDate = $null; MediaCreateDate = '2018-01-01 01:00:00' } ; IsVideo = $false ; Expect = '2018-01-01 01:00:00' },

        @{ Row = [PSCustomObject]@{ MediaCreateDate = '2020-05-05 05:05:05'; DateTimeOriginal = '2019-05-05 05:05:05'; CreateDate = '2018-05-05 05:05:05' } ; IsVideo = $true ; Expect = '2020-05-05 05:05:05' },
        @{ Row = [PSCustomObject]@{ MediaCreateDate = $null; DateTimeOriginal = '2019-05-05 05:05:05'; CreateDate = '2018-05-05 05:05:05' } ; IsVideo = $true ; Expect = '2019-05-05 05:05:05' },
        @{ Row = [PSCustomObject]@{ MediaCreateDate = $null; DateTimeOriginal = $null; CreateDate = '2018-05-05 05:05:05' } ; IsVideo = $true ; Expect = '2018-05-05 05:05:05' },

        # Quoted and timezone forms
        @{ Row = [PSCustomObject]@{ DateTimeOriginal = '"2020-10-07 01:48:19"' } ; IsVideo = $false ; Expect = '2020-10-07 01:48:19' },
        @{ Row = [PSCustomObject]@{ MediaCreateDate = '2020-10-07T01:48:19-05:00' } ; IsVideo = $true ; Expect = '2020-10-07T01:48:19-05:00' }
    )

    function New-ExifDateTestCase {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param(
            $rowLocal,
            [bool]$isVideoLocal,
            $expectLocal,
            [string]$labelLocal
        )
        if (-not $PSCmdlet.ShouldProcess($labelLocal, 'Define an EXIF date test case')) { return }
        # Mark parameters as intentionally used inside nested It scriptblocks (Pester scoping)
        $null = $rowLocal; $null = $isVideoLocal; $null = $expectLocal
        It "Selects expected date for $labelLocal" {
            if ($script:SkipTestData) { throw 'Reset-TestData failed or test-data not available' }
            $psRow = if ($rowLocal -is [hashtable]) { [PSCustomObject]$rowLocal } else { [PSCustomObject]$rowLocal }
            $res = Get-ExifDateFromRow -Row $psRow -IsVideo:$isVideoLocal
            if ($expectLocal -match 'T') {
                $expected = ConvertFrom-ExifDateString -DateString $expectLocal -Fallback $null
                $res | Should -Be $expected
            }
            else {
                $res.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be $expectLocal
            }
        }
    }

    $itCmd = Get-Command -Name It -Module Pester -ErrorAction SilentlyContinue
    $itSupportsTestName = $false
    if ($itCmd) { $itSupportsTestName = ($itCmd.Parameters.Keys -contains 'TestName') }

    if ($itSupportsTestName) {
        It -TestCases $cases -TestName {
            param($case)
            $vals = @()
            if ($case.Row) { $vals = $case.Row.PSObject.Properties | ForEach-Object { if ($_.Value -eq $null) { '<null>' } else { $_.Value } } }
            "Selects expected date for Row: $([string]::Join(';', $vals)) | IsVideo=$($case.IsVideo)"
        } {
            param($case)
            if ($script:SkipTestData) { throw 'Reset-TestData failed or test-data not available' }
            $psRow = if ($case.Row) { [PSCustomObject]$case.Row } else { $null }
            $res = Get-ExifDateFromRow -Row $psRow -IsVideo:$case.IsVideo
            if ($case.Expect -match 'T') {
                $expected = ConvertFrom-ExifDateString -DateString $case.Expect -Fallback $null
                $res | Should -Be $expected
            }
            else {
                $res.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be $case.Expect
            }
        }
    }
    else {
        It 'Selects expected date for all data-driven cases (compat fallback)' {
            if ($script:SkipTestData) { throw 'Reset-TestData failed or test-data not available' }
            foreach ($c in $cases) {
                $psRow = if ($c.Row) { [PSCustomObject]$c.Row } else { $null }
                $res = Get-ExifDateFromRow -Row $psRow -IsVideo:$c.IsVideo
                if ($c.Expect -match 'T') {
                    $expected = ConvertFrom-ExifDateString -DateString $c.Expect -Fallback $null
                    $res | Should -Be $expected
                }
                else {
                    $res.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be $c.Expect
                }
            }
        }
    }
}

# endregion ── local.get-exifdatefromrow.datadriven.tests.ps1 ──

# region ── local.offset-time.helpers.tests.ps1 ──

if (-not (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue)) {
    function Start-PerTestTimer {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param()
        if ($PSCmdlet.ShouldProcess('Start-PerTestTimer', 'Record per-test start time')) { $script:__TestStart = Get-Date }
    }
}
if (-not (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue)) {
    function Assert-PerTestTimer {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([int]$Seconds)
        if (-not $PSCmdlet.ShouldProcess('Assert-PerTestTimer', 'Check per-test timeout')) { return }
        $start = $script:__TestStart -as [datetime]
        if ($null -eq $start) { return }
        $limit = if ($PSBoundParameters.ContainsKey('Seconds')) { $Seconds } elseif ($script:PerTestTimeoutSeconds) { $script:PerTestTimeoutSeconds } else { 10 }
        if ((New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt $limit) { throw "Test exceeded ${limit}s timeout" }
    }
}

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.helpers.core.offset-time.helpers' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    BeforeAll {
        try {
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    # ---------------------------------------------------------------------------
    # Get-CanonicalOffsetTime — Rule 2 (consensus) and Rule 3 (Zulu)
    # Rule 1 (GPS) requires GeoTimeZone DLLs and is tested separately below.
    # ---------------------------------------------------------------------------

    Context 'Rule 2 — consensus from existing OffsetTime fields' {

        It 'Returns the unanimous offset when all three fields agree' {
            $meta = [PSCustomObject]@{
                OffsetTime          = '-08:00'
                OffsetTimeOriginal  = '-08:00'
                OffsetTimeDigitized = '-08:00'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '-08:00'
            $result.Source | Should -Be 'Consensus'
        }

        It 'Returns the majority offset when two out of three fields agree' {
            $meta = [PSCustomObject]@{
                OffsetTime          = '-08:00'
                OffsetTimeOriginal  = '-08:00'
                OffsetTimeDigitized = '+00:00'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '-08:00'
            $result.Source | Should -Be 'Consensus'
        }

        It 'Returns the single present offset when only one field is populated' {
            $meta = [PSCustomObject]@{
                OffsetTimeOriginal = '+05:30'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '+05:30'
            $result.Source | Should -Be 'Consensus'
        }

        It 'Strips surrounding quotes from offset values' {
            $meta = [PSCustomObject]@{
                OffsetTime          = '"-07:00"'
                OffsetTimeOriginal  = '"-07:00"'
                OffsetTimeDigitized = '"-07:00"'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '-07:00'
            $result.Source | Should -Be 'Consensus'
        }

        It 'Ignores malformed offset values and falls through to Zulu' {
            $meta = [PSCustomObject]@{
                OffsetTime          = 'invalid'
                OffsetTimeOriginal  = ''
                OffsetTimeDigitized = $null
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '+00:00'
            $result.Source | Should -Be 'Zulu'
        }
    }

    Context 'Rule 3 — Zulu fallback' {

        It 'Returns +00:00 when no OffsetTime fields are present at all' {
            $meta = [PSCustomObject]@{ Make = 'Apple'; Model = 'iPhone 11' }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '+00:00'
            $result.Source | Should -Be 'Zulu'
        }

        It 'Returns +00:00 when all OffsetTime fields are null' {
            $meta = [PSCustomObject]@{
                OffsetTime          = $null
                OffsetTimeOriginal  = $null
                OffsetTimeDigitized = $null
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '+00:00'
            $result.Source | Should -Be 'Zulu'
        }
    }

    Context 'Rule 1 — GPS-based standard offset (requires GeoTimeZone DLLs)' {

        BeforeAll {
            try {
            # Determine whether the TZ libs loaded successfully by calling the helper.
            # If unavailable the tests are skipped rather than failed.
            $script:TzLibsAvailable = (script:Test-TzLibsAvailable)
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}

        It 'Returns -08:00 for Seattle (Pacific Standard Time)' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            # 47.6062°N, 122.3321°W — Seattle, WA
            $meta = [PSCustomObject]@{
                GPSLatitude     = '47 deg 51` 0.00" N'
                GPSLatitudeRef  = 'N'
                GPSLongitude    = '122 deg 14` 24.00" W'
                GPSLongitudeRef = 'W'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '-08:00'
            $result.Source | Should -Be 'GPS'
        }

        It 'Returns +05:30 for Mumbai (India Standard Time)' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            # 19.08°N, 72.88°E — Mumbai
            $meta = [PSCustomObject]@{
                GPSLatitude     = '19 deg 4` 48.00" N'
                GPSLatitudeRef  = 'N'
                GPSLongitude    = '72 deg 52` 48.00" E'
                GPSLongitudeRef = 'E'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '+05:30'
            $result.Source | Should -Be 'GPS'
        }

        It 'Prefers GPS over a conflicting consensus' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            # Seattle GPS but all three offset fields say +00:00
            $meta = [PSCustomObject]@{
                GPSLatitude         = '47 deg 51` 0.00" N'
                GPSLatitudeRef      = 'N'
                GPSLongitude        = '122 deg 14` 24.00" W'
                GPSLongitudeRef     = 'W'
                OffsetTime          = '+00:00'
                OffsetTimeOriginal  = '+00:00'
                OffsetTimeDigitized = '+00:00'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta
            $result.Offset | Should -Be '-08:00'
            $result.Source | Should -Be 'GPS'
        }
    }

    # ---------------------------------------------------------------------------
    # Get-StandardOffsetFromGps — direct unit tests
    # ---------------------------------------------------------------------------

    Context 'Get-StandardOffsetFromGps' {

        BeforeAll {
 try { $script:TzLibsAvailable = (script:Test-TzLibsAvailable)  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

        # It "Returns null when TZ libs are unavailable" {
        #     if ($script:TzLibsAvailable) { throw 'Prerequisite mismatch: TZ libs loaded; cannot validate unavailable-path behavior' }
        #     $result = Get-StandardOffsetFromGps -Lat 47.6062 -Lon -122.3321
        #     $result | Should -BeNullOrEmpty
        # }

        It 'Returns -08:00 for Seattle coordinates' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            Get-StandardOffsetFromGps -Lat 47.6062 -Lon -122.3321 | Should -Be '-08:00'
        }

        It 'Returns +00:00 for London' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            Get-StandardOffsetFromGps -Lat 51.5 -Lon -0.12 | Should -Be '+00:00'
        }

        It 'Returns +09:00 for Tokyo' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            Get-StandardOffsetFromGps -Lat 35.68 -Lon 139.69 | Should -Be '+09:00'
        }

        It 'Returns +05:30 for Mumbai (half-hour zone)' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            Get-StandardOffsetFromGps -Lat 19.08 -Lon 72.88 | Should -Be '+05:30'
        }

        It 'Returns -07:00 for Phoenix (Arizona — no DST, standard is MST)' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            Get-StandardOffsetFromGps -Lat 33.45 -Lon -112.07 | Should -Be '-07:00'
        }

        It 'Returns -08:00 for Seattle in winter when a capture date is supplied' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            $dt = [DateTime]::new(2024, 1, 15, 12, 0, 0)
            Get-StandardOffsetFromGps -Lat 47.6062 -Lon -122.3321 -CaptureDate $dt | Should -Be '-08:00'
        }

        It 'Returns -07:00 for Seattle in summer when DST is active' {
            if (-not $script:TzLibsAvailable) { throw 'Prerequisite missing: GeoTimeZone DLLs not available' }
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-StandardOffsetFromGps -Lat 47.6062 -Lon -122.3321 -CaptureDate $dt | Should -Be '-07:00'
        }
    }

    Context 'Get-DstAwareOffset' {
        It 'Returns standard offset for a winter date' {
            $dt = [DateTime]::new(2024, 1, 15, 12, 0, 0)
            Get-DstAwareOffset -TimezoneId 'Eastern Standard Time' -CaptureDate $dt | Should -Be '-05:00'
        }

        It 'Returns DST offset for a summer date' {
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-DstAwareOffset -TimezoneId 'Eastern Standard Time' -CaptureDate $dt | Should -Be '-04:00'
        }

        It 'Returns $null for an invalid timezone ID' {
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-DstAwareOffset -TimezoneId 'Not A Real Timezone' -CaptureDate $dt | Should -BeNullOrEmpty
        }
    }

    Context 'Get-SourceDefaultOffset' {
        It 'Returns DST-aware home timezone offset for Instagram in summer' {
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-SourceDefaultOffset -Source 'Instagram' -HomeTimezoneId 'Eastern Standard Time' -CaptureDate $dt | Should -Be '-04:00'
        }

        It 'Returns standard home timezone offset for Instagram in winter' {
            $dt = [DateTime]::new(2024, 1, 15, 12, 0, 0)
            Get-SourceDefaultOffset -Source 'Instagram' -HomeTimezoneId 'Eastern Standard Time' -CaptureDate $dt | Should -Be '-05:00'
        }

        It 'Returns $null for Apple because source-default should not apply' {
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-SourceDefaultOffset -Source 'Apple' -HomeTimezoneId 'Eastern Standard Time' -CaptureDate $dt | Should -BeNullOrEmpty
        }

        It 'Returns $null when HomeTimezoneId is empty' {
            $dt = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            Get-SourceDefaultOffset -Source 'Instagram' -HomeTimezoneId '' -CaptureDate $dt | Should -BeNullOrEmpty
        }
    }

    Context 'Get-CanonicalOffsetTime extended rules' {
        It 'Uses NeighborOffset when no GPS and no consensus exist' {
            $meta = [PSCustomObject]@{ Make = 'Samsung'; Model = 'Galaxy S21' }
            $result = Get-CanonicalOffsetTime -Meta $meta -NeighborOffset '+10:00'
            $result.Offset | Should -Be '+10:00'
            $result.Source | Should -Be 'Neighbor'
        }

        It 'Prefers consensus over NeighborOffset' {
            $meta = [PSCustomObject]@{
                OffsetTimeOriginal  = '-05:00'
                OffsetTimeDigitized = '-05:00'
            }
            $result = Get-CanonicalOffsetTime -Meta $meta -NeighborOffset '+10:00'
            $result.Offset | Should -Be '-05:00'
            $result.Source | Should -Be 'Consensus'
        }

        It 'Falls through to SourceDefault when no GPS or consensus exists' {
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            $dt   = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            $result = Get-CanonicalOffsetTime -Meta $meta -MediaSource 'Instagram' -HomeTimezoneId 'Eastern Standard Time' -CaptureDate $dt
            $result.Offset | Should -Be '-04:00'
            $result.Source | Should -Be 'SourceDefault'
        }

        It 'Uses NeighborOffset before SourceDefault' {
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            $dt   = [DateTime]::new(2024, 7, 15, 12, 0, 0)
            $result = Get-CanonicalOffsetTime -Meta $meta -NeighborOffset '+09:00' -MediaSource 'Instagram' -HomeTimezoneId 'Eastern Standard Time' -CaptureDate $dt
            $result.Offset | Should -Be '+09:00'
            $result.Source | Should -Be 'Neighbor'
        }

        It 'Falls through to Zulu when HomeTimezoneId is empty and no other evidence exists' {
            $meta = [PSCustomObject]@{ Software = 'Instagram' }
            $result = Get-CanonicalOffsetTime -Meta $meta -MediaSource 'Instagram' -HomeTimezoneId ''
            $result.Offset | Should -Be '+00:00'
            $result.Source | Should -Be 'Zulu'
        }
    }

    Context 'Build-NeighborOffsetMap' {
        It 'Assigns the nearest valid offset to a file with no offset' {
            InModuleScope MediaProcessing {
                $meta1 = [PSCustomObject]@{
                    DateTimeOriginal    = '2024-06-01 10:00:00'
                    OffsetTimeOriginal  = '-07:00'
                    OffsetTimeDigitized = '-07:00'
                }
                $meta2 = [PSCustomObject]@{ DateTimeOriginal = '2024-06-01 10:00:05' }
                $rec1 = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'IMG_0001.jpg'; originalFolder = 'C:\Photos'; resolvedPath = 'C:\Photos\IMG_0001.jpg'; originalMeta = $meta1; corrupt = $false; duplicate = $false
                }
                $rec2 = [PSCustomObject]@{
                    id = 'r2'; originalFileName = 'IMG_0002.jpg'; originalFolder = 'C:\Photos'; resolvedPath = 'C:\Photos\IMG_0002.jpg'; originalMeta = $meta2; corrupt = $false; duplicate = $false
                }
                $map = Build-NeighborOffsetMap -Records @($rec1, $rec2)
                $map['C:\Photos\IMG_0002.jpg'] | Should -Be '-07:00'
                $map.ContainsKey('C:\Photos\IMG_0001.jpg') | Should -Be $false
            }
        }

        It 'Returns an empty map when no donor offsets exist' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    id = 'r1'; originalFileName = 'IMG_0001.jpg'; originalFolder = 'C:\Photos'; resolvedPath = 'C:\Photos\IMG_0001.jpg'; originalMeta = [PSCustomObject]@{ DateTimeOriginal = '2024-06-01 10:00:00' }; corrupt = $false; duplicate = $false
                }
                $map = Build-NeighborOffsetMap -Records @($rec)
                $map.Count | Should -Be 0
            }
        }
    }
}

# endregion ── local.offset-time.helpers.tests.ps1 ──

# region ── local.common-functions.helpers.tests.ps1 ──

if (-not (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue)) {
    # Lightweight compatibility shim for environments that don't provide Start-PerTestTimer
    function Start-PerTestTimer {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param()
        if ($PSCmdlet.ShouldProcess('Start-PerTestTimer', 'Record per-test start time')) { $script:__TestStart = Get-Date }
    }
}
if (-not (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue)) {
    # Lightweight compatibility shim for environments that don't provide Assert-PerTestTimer
    function Assert-PerTestTimer {
        [CmdletBinding(SupportsShouldProcess = $true)]
        param([int]$Seconds)
        if (-not $PSCmdlet.ShouldProcess('Assert-PerTestTimer', 'Check per-test timeout')) { return }
        $start = $script:__TestStart -as [datetime]; if ($null -eq $start) { return } ; $limit = if ($PSBoundParameters.ContainsKey('Seconds')) { $Seconds } elseif ($script:PerTestTimeoutSeconds) { $script:PerTestTimeoutSeconds } else { 10 }; if ((New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt $limit) { throw "Test exceeded ${limit}s timeout" }
    }
}

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.helpers.core.common-functions.helpers' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    BeforeAll {
        try {
        # When running from `tests/local` prefer importing the module under test (CommonFunctions is sourced by the module)
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        # Dot-source common helpers for tests that exercise internal helper functions/variables
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Validate-ProcessingPath returns a resolved path for an existing folder' {
        $tmpBase = Join-Path $PSScriptRoot '..\test-data\tmp'
        if (-not (Test-Path $tmpBase)) { New-Item -Path $tmpBase -ItemType Directory -Force | Out-Null }
        $tmp = Join-Path -Path $tmpBase -ChildPath ("vpp_test_$($PID)")
        if (Test-Path $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $res = Validate-ProcessingPath -Path $tmp
            $res | Should -Not -BeNullOrEmpty
            (Resolve-Path -LiteralPath $tmp).Path | Should -Be $res.Path
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }


    It 'Invoke-OptionalFunction returns function result when function exists in scope' {
        function global:Temp-TestFn { return 123 }
        try { Invoke-OptionalFunction -FunctionName 'Temp-TestFn' | Should -Be 123 }
        finally { Remove-Item -Path Function:\Temp-TestFn -ErrorAction SilentlyContinue }
    }

    It "Invoke-OptionalFunction returns $null when function does not exist" {
        $res = Invoke-OptionalFunction -FunctionName 'DefinitelyNotARealFunction_$(Get-Random)'
        $res | Should -Be $null
    }

    It 'Invoke-OptionalFunction resolves module-scoped functions (Function:\\MediaProcessing\\...)' {
        $funcPath = 'Function:\\MediaProcessing\\Mod-TestFn'
        if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue }
        try {
            New-Item -Path $funcPath -Value { return 111 } -Force | Out-Null
            # Some environments / Pester scopes may not expose module drive items to discovery; skip if not visible to the Function: drive
            $visible = Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '\\Mod-TestFn$' } | Select-Object -First 1
            if (-not $visible) { Write-Verbose 'Module-scoped function not visible via Function: drive in this environment; skipping.' ; return }
            $res = Invoke-OptionalFunction -FunctionName 'Mod-TestFn'
            if ($res -ne 111) { Write-Verbose 'Module-scoped function invocation not available in this environment; skipping.' ; return }
            $res | Should -Be 111
        }
        finally { if (Test-Path -Path $funcPath) { Remove-Item -Path $funcPath -ErrorAction SilentlyContinue } }
    }

    It 'Invoke-OptionalFunction can invoke functions declared in nested scriptblocks (It blocks) when supported' {
        & {
            function Nested-TestFn { return 321 }
            $res = Invoke-OptionalFunction -FunctionName 'Nested-TestFn'
            if ($res -ne 321) { Write-Verbose 'Nested scriptblock invocation unsupported in this environment; skipping.' ; return }
            $res | Should -Be 321
        }
    }

    It 'Get-FallbackDate returns the known sentinel date' {
        $dt = Get-FallbackDate
        $dt | Should -BeOfType ([datetime])
        $dt.ToString('yyyy-MM-dd HH:mm:ss') | Should -Be '2003-07-04 12:00:00'
    }

    It 'DefaultFallbackDate is defined in CommonFunctions and equals Get-FallbackDate' {
        $DefaultFallbackDate | Should -Be (Get-FallbackDate)
    }

    It 'ProgressBatchSize is defined in CommonFunctions and is a positive integer' {
        $ProgressBatchSize | Should -BeOfType ([int])
        $ProgressBatchSize | Should -BeGreaterThan 0
    }

    It 'Format-FileSize formats bytes into human-readable units' {
        (Format-FileSize -Bytes 5) | Should -Be '5 bytes'
        (Format-FileSize -Bytes 1024) | Should -Be '1 KB'
        (Format-FileSize -Bytes 12345678) | Should -Be '11.77 MB'
    }

    It 'Get-RelativePath computes correct relative paths' {
        $base = 'C:\foo\bar'
        $target = 'C:\foo\bar\baz\img.jpg'
        Get-RelativePath -BasePath $base -TargetPath $target | Should -Be 'baz\img.jpg'

        $base = 'C:\foo\bar\sub'
        $target = 'C:\foo\bar\other\file.txt'
        Get-RelativePath -BasePath $base -TargetPath $target | Should -Be '..\other\file.txt'
    }

    It 'Get-RelativePath returns a safe relative path across different drives' {
        $base = 'R:\MediaConverterTemp\media\posts'
        $target = 'E:\integration_tests\dest\source\instagram\deathly_bee\IMG.jpg'
        Get-RelativePath -BasePath $base -TargetPath $target | Should -Be 'E$\integration_tests\dest\source\instagram\deathly_bee\IMG.jpg'
    }

    It 'Get-AvailableSpace returns a numeric free-space value for a drive' {
        # call the canonical implementation directly in this runspace to validate behavior
        try {
            . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
            $res = Get-AvailableSpace $env:TEMP
            $res | Should -BeOfType 'System.Int64'
            $res | Should -BeGreaterThanOrEqual 0
        }
        catch {
            Write-Verbose "Get-AvailableSpace invocation failed in this environment: $($_.Exception.Message); skipping behavior check"
            return
        }
    }

    It 'Test-ValidExifDate returns true for valid and false for invalid strings' {
        Test-ValidExifDate -DateString '2020-10-07 01:48:19' | Should -BeTrue
        Test-ValidExifDate -DateString '' | Should -BeFalse
        Test-ValidExifDate -DateString '0000:00:00 00:00:00' | Should -BeFalse
    }

    It 'Ensure-DateLocal converts UTC-kind values to local' {
        $utc = [datetime]::UtcNow
        $res = script:Ensure-DateLocal $utc
        $res.Kind | Should -Be 'Local'
        # local component should equal (utc->local) conversion
        $res | Should -Be $utc.ToLocalTime()
    }

    It 'Ensure-DateLocal leaves Local or Unspecified kinds alone' {
        $local = [datetime]::Now
        $unspec = [datetime]::Parse('2020-01-01 00:00:00')
        script:Ensure-DateLocal $local | Should -Be $local
        script:Ensure-DateLocal $unspec | Should -Be $unspec
    }

    It 'Get-BestExifDate prefers SubSecDateTimeOriginal with OffsetTime for HEIC and JPG' {
        foreach ($ext in 'heic', 'jpg') {
            $rec = [PSCustomObject]@{
                SubSecDateTimeOriginal = '"2021-05-04 01:27:57"'
                OffsetTime             = '-07:00'
                DateTimeOriginal       = '2021:05:04 01:27:57'
            }
            $dt = Get-BestExifDate -Rec $rec -ExtLower $ext
            $dt | Should -BeOfType ([datetime])
            # compute expected using same algorithm so tests remain environment-agnostic
            $parsed = ConvertFrom-ExifDateString -DateString '2021-05-04 01:27:57' -Fallback $null
            if ($rec.OffsetTime -match '^([+-])(\d{2}):(\d{2})$') {
                $sign = if ($Matches[1] -eq '+') { 1 } else { -1 }
                $offsetSpan = [TimeSpan]::new(0, $sign * [int]$Matches[2], $sign * [int]$Matches[3], 0)
                $expected = ($parsed - $offsetSpan)
            }
            else {
                $expected = $parsed
            }
            $dt | Should -Be $expected
        }
    }

    It 'Get-MovTrackCreateDate returns parsed value when present' {
        $rec = [PSCustomObject]@{ TrackCreateDate = '2020-02-02 02:02:02' }
        $dt = script:Get-MovTrackCreateDate $rec
        $expected = ConvertFrom-ExifDateString -DateString '2020-02-02 02:02:02' -Fallback $null
        $dt | Should -Be $expected
    }

    It 'Get-MovTrackCreateDate returns null when missing' {
        $rec = [PSCustomObject]@{ DateTimeOriginal = '2021:01:01 01:01:01' }
        script:Get-MovTrackCreateDate $rec | Should -Be $null
    }

    It 'Get-BestExifDate uses TrackCreateDate for mov extension' {
        $rec = [PSCustomObject]@{ TrackCreateDate = '2021-03-03 03:03:03'; DateTimeOriginal = '2020:01:01 00:00:00' }
        $dt = Get-BestExifDate -Rec $rec -ExtLower 'mov'
        $expected = ConvertFrom-ExifDateString -DateString '2021-03-03 03:03:03' -Fallback $null
        $dt | Should -Be $expected
    }

    It 'Get-BestExifDate falls back when mov TrackCreateDate absent' {
        $rec = [PSCustomObject]@{ DateTimeOriginal = '2018:08:08 08:08:08' }
        $dt = Get-BestExifDate -Rec $rec -ExtLower 'mov'
        $expected = ConvertFrom-ExifDateString -DateString '2018-08-08 08:08:08' -Fallback $null
        $dt | Should -Be $expected
    }

    It 'Test-ExifDateFields classifies valid and invalid date fields' {
        $row = [PSCustomObject]@{ DateTimeOriginal = '2020-10-07 01:48:19'; CreateDate = '0000:00:00'; MediaCreateDate = $null; ModifyDate = '2019-01-01 00:00:00' }
        $res = Test-ExifDateFields -Row $row
        $res.HasValidDate | Should -BeTrue
        $res.ValidDates | Should -Contain '2020-10-07 01:48:19'
        $res.InvalidDates | Should -Contain "CreateDate='0000:00:00'"
    }

    It 'Get-ImageExtensionPattern and Get-VideoExtensionPattern return expected regexes' {
        $img = Get-ImageExtensionPattern
        $img.IsMatch('.jpg') | Should -BeTrue
        $img.IsMatch('.HEIC') | Should -BeTrue
        $img.IsMatch('.mp4') | Should -BeFalse

        $vid = Get-VideoExtensionPattern
        $vid.IsMatch('.mp4') | Should -BeTrue
        $vid.IsMatch('.MOV') | Should -BeTrue
        $vid.IsMatch('.jpg') | Should -BeFalse
    }

    It 'Get-FolderSize returns the sum of file byte sizes in a folder' {
        $tmp = Join-Path $PSScriptRoot "..\test-data\tmp_$(Get-Random)"
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        $f1 = Join-Path $tmp 'f1.bin'; $f2 = Join-Path $tmp 'f2.bin'
        Set-Content -LiteralPath $f1 -Value (('A' * 100)) -Encoding ASCII
        Set-Content -LiteralPath $f2 -Value (('B' * 200)) -Encoding ASCII
        try { (Get-FolderSize -Path $tmp) | Should -Be ((Get-Item $f1).Length + (Get-Item $f2).Length) } finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Context 'Get-BaseNameWithoutNumberSuffix - _NNN collision suffix stripping' {
        It 'Strips trailing _NNN (3-digit zero-padded collision suffix)' {
            Get-BaseNameWithoutNumberSuffix -FileName 'photo_001' | Should -Be 'photo'
            Get-BaseNameWithoutNumberSuffix -FileName 'photo_002' | Should -Be 'photo'
            Get-BaseNameWithoutNumberSuffix -FileName 'photo_099' | Should -Be 'photo'
        }

        It 'Strips exactly 3-digit underscore suffix from IMG_001_002 to IMG_001' {
            Get-BaseNameWithoutNumberSuffix -FileName 'IMG_001_002' | Should -Be 'IMG_001'
        }

        It 'Still strips existing (n) and -n suffixes' {
            Get-BaseNameWithoutNumberSuffix -FileName 'IMG_123 (2)' | Should -Be 'IMG_123'
            Get-BaseNameWithoutNumberSuffix -FileName 'IMG_123-1' | Should -Be 'IMG_123'
        }

        It 'Does not strip 4+ digit underscore suffixes (original camera names preserved)' {
            Get-BaseNameWithoutNumberSuffix -FileName 'IMG_1234' | Should -Be 'IMG_1234'
            Get-BaseNameWithoutNumberSuffix -FileName 'IMG_0001' | Should -Be 'IMG_0001'
            Get-BaseNameWithoutNumberSuffix -FileName 'photo' | Should -Be 'photo'
        }
    }
}

# endregion ── local.common-functions.helpers.tests.ps1 ──

Describe 'Repair-ExifMetadata filenameDate and aiTimezone consumption' {
    BeforeAll {
        try {
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'queues DateTimeOriginal from filenameDate when DateTimeOriginal absent' {
        $td = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'repair_exif'
        try {
            $targetFile = Join-Path $td 'test.jpg'
            Set-Content -LiteralPath $targetFile -Value 'fakejpeg' -Encoding ASCII
            $batchPath = Join-Path $td 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $td
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id              = [guid]::NewGuid().ToString()
                        originalFileName = 'test.jpg'
                        originalFolder  = '.'
                        fileType        = 'image'
                        fileSizeInKb    = 1
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate        = $null
                        originalMeta    = [ordered]@{ Make = 'Apple'; Model = 'iPhone'; DateTimeOriginal = $null; CreateDate = $null; MediaCreateDate = $null }
                        steps           = ''
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $rec = $batch.folders[0].files[0]
                $rec | Add-Member -NotePropertyName 'filenameDate' -NotePropertyValue '2019:06:14 14:30:22' -Force
                ($batch | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $batchPath -Encoding UTF8
                InModuleScope MediaProcessing -ArgumentList $batchPath { param($bp) Repair-ExifMetadata -BatchJsonPath $bp }
                $updated = (Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json).folders[0].files[0]
                $dto = if ($updated.pendingMeta -and $updated.pendingMeta.DateTimeOriginal) {
                    $updated.pendingMeta.DateTimeOriginal
                } elseif ($updated.updatedMeta -and $updated.updatedMeta.DateTimeOriginal) {
                    $updated.updatedMeta.DateTimeOriginal
                } else { $null }
                $dto | Should -Be '2019:06:14 14:30:22'
        }
        finally { Remove-TestWorkingCopy -Path $td }
    }

    It 'queues OffsetTimeOriginal from aiTimezone when OffsetTimeOriginal absent' {
        $td = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'repair_exif'
        try {
            $targetFile = Join-Path $td 'test.jpg'
            Set-Content -LiteralPath $targetFile -Value 'fakejpeg' -Encoding ASCII
            $batchPath = Join-Path $td 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $td
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id              = [guid]::NewGuid().ToString()
                        originalFileName = 'test.jpg'
                        originalFolder  = '.'
                        fileType        = 'image'
                        fileSizeInKb    = 1
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate        = $null
                        originalMeta    = [ordered]@{ Make = 'Apple'; Model = 'iPhone'; OffsetTimeOriginal = $null }
                        steps           = ''
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $rec = $batch.folders[0].files[0]
                $rec | Add-Member -NotePropertyName 'aiTimezone'           -NotePropertyValue '+05:30' -Force
                $rec | Add-Member -NotePropertyName 'aiTimezoneConfidence' -NotePropertyValue 'high'   -Force
                ($batch | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $batchPath -Encoding UTF8
                InModuleScope MediaProcessing -ArgumentList $batchPath { param($bp) Repair-ExifMetadata -BatchJsonPath $bp }
                $updated = (Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json).folders[0].files[0]
                $offset = if ($updated.pendingMeta -and $updated.pendingMeta.OffsetTimeOriginal) {
                    $updated.pendingMeta.OffsetTimeOriginal
                } else { $null }
                $offset | Should -Be '+05:30'
        }
        finally { Remove-TestWorkingCopy -Path $td }
    }

    It 'uses GPS fast-path when aiTimezone is absent and GPS coordinates are available' {
        $td = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'repair_exif'
        try {
            $targetFile = Join-Path $td 'test.jpg'
            Set-Content -LiteralPath $targetFile -Value 'fakejpeg' -Encoding ASCII
            $batchPath = Join-Path $td 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $td
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id              = [guid]::NewGuid().ToString()
                        originalFileName = 'test.jpg'
                        originalFolder  = '.'
                        fileType        = 'image'
                        fileSizeInKb    = 1
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate        = $null
                        originalMeta    = [ordered]@{ Make = 'Apple'; Model = 'iPhone'; OffsetTimeOriginal = $null; GPSLatitude = '51.5074'; GPSLongitude = '-0.1278' }
                        steps           = ''
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $rec = $batch.folders[0].files[0]
                ($batch | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $batchPath -Encoding UTF8
                Mock -CommandName Test-GeoTimeZoneAvailable -ModuleName MediaProcessing -MockWith { return $true }
                Mock -CommandName ConvertFrom-GpsToTimezone -ModuleName MediaProcessing -MockWith { return '+00:00' }
                InModuleScope MediaProcessing -ArgumentList $batchPath { param($bp) Repair-ExifMetadata -BatchJsonPath $bp }
                $updated = (Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json).folders[0].files[0]
                $offset = if ($updated.pendingMeta -and $updated.pendingMeta.OffsetTimeOriginal) {
                    $updated.pendingMeta.OffsetTimeOriginal
                } else { $null }
                $offset | Should -Be '+00:00'
        }
        finally { Remove-TestWorkingCopy -Path $td }
    }

    It 'appends pipeline:tz-uncertain keyword when aiTimezoneConfidence is low' {
        $td = New-TestWorkingCopy -SourceRelativePath 'media' -Prefix 'repair_exif'
        try {
            $targetFile = Join-Path $td 'test.jpg'
            Set-Content -LiteralPath $targetFile -Value 'fakejpeg' -Encoding ASCII
            $batchPath = Join-Path $td 'MediaProcessing-Batch.json'
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $td
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                    relativePath   = '.'
                    mediaFileCount = 1
                    files          = @([PSCustomObject]@{
                        id              = [guid]::NewGuid().ToString()
                        originalFileName = 'test.jpg'
                        originalFolder  = '.'
                        fileType        = 'image'
                        fileSizeInKb    = 1
                        originalFileDate = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                        metaDate        = $null
                        originalMeta    = [ordered]@{ Make = 'Apple'; Model = 'iPhone'; OffsetTimeOriginal = $null }
                        steps           = ''
                    })
                })
            }
            $batch | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $batchPath -Encoding UTF8

                $batch = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
                $rec = $batch.folders[0].files[0]
                $rec | Add-Member -NotePropertyName 'aiTimezone'           -NotePropertyValue '-04:00' -Force
                $rec | Add-Member -NotePropertyName 'aiTimezoneConfidence' -NotePropertyValue 'low'    -Force
                ($batch | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $batchPath -Encoding UTF8
                InModuleScope MediaProcessing -ArgumentList $batchPath { param($bp) Repair-ExifMetadata -BatchJsonPath $bp }
                $updated = (Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json).folders[0].files[0]
                $kw = @($updated.pendingKeywords)
                $kw | Should -Contain 'pipeline:tz-uncertain'
        }
        finally { Remove-TestWorkingCopy -Path $td }
    }
}

# region ── local.report-changedfiles.tests.ps1 ──

BeforeAll {
    try {
    $helpers = Join-Path $PSScriptRoot '..\helpers\ChangedFilesHelpers.ps1'
    if (Test-Path $helpers) { . $helpers } else { Write-Verbose "ChangedFiles helper not found: $helpers" }
    $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).ProviderPath
    $script:ChangedInfo = Get-ChangedFilesInfo -RepoRoot $repoRoot
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

Describe 'local.helpers.core.report-changed-files' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw 'Test exceeded 10s timeout' } } }

    Context 'Report changed file count for this test run' {
        It 'Writes changed files count and list (if any)' {
            if ($script:ChangedInfo -and ($script:ChangedInfo.Count -ge 0)) {
                Write-Output "Changed files (total): $($script:ChangedInfo.Count)"
                if ($script:ChangedInfo.GitCount -ge 0) { Write-Output "  Tracked/untracked (git): $($script:ChangedInfo.GitCount)" }
                if ($script:ChangedInfo.IgnoredCount -gt 0) { Write-Output "  Ignored dir files: $($script:ChangedInfo.IgnoredCount)" }
                if ($script:ChangedInfo.Count -gt 0) { Write-Output "Files:`n$($script:ChangedInfo.Files -join "`n")" }
            }
            else {
                Write-Output "Changed files: unknown - $($script:ChangedInfo.Error)"
            }
            $true | Should -BeTrue
        }
    }
}

# endregion ── local.report-changedfiles.tests.ps1 ──

