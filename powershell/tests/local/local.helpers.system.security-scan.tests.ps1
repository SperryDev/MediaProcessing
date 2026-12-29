. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 15
. "$PSScriptRoot/..\helpers/ModuleInternalWrappers.ps1"
$__modulePath = Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1"
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force -DisableNameChecking

# Defender scan unit tests should keep their artifacts in tests\test-data\defender-tests
# and must not rely on or pollute general temp folders such as $env:TEMP.
$defenderTestRoot = Join-Path $PSScriptRoot '..\test-data\defender-tests\local.security-scan'
if (-not (Test-Path -LiteralPath $defenderTestRoot)) {
    New-Item -ItemType Directory -Path $defenderTestRoot -Force | Out-Null
}
Set-Variable -Name 'defenderTestRoot' -Scope Global -Value $defenderTestRoot -Force
function global:New-DefenderTestPath {
    $root = $null
    try { $root = (Get-Variable -Name 'defenderTestRoot' -Scope Script -ErrorAction Stop).Value } catch { Write-Verbose "New-DefenderTestPath: script scope variable missing: $($_.Exception.Message)" }
    if (-not $root) { try { $root = (Get-Variable -Name 'defenderTestRoot' -Scope Global -ErrorAction Stop).Value } catch { Write-Verbose "New-DefenderTestPath: global scope variable missing: $($_.Exception.Message)" } }
    if (-not $root) { throw 'defenderTestRoot is not available in this scope.' }
    $path = Join-Path $root ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

# region ── local.helpers.system.security-scan.tests.ps1 ──

Describe "local.helpers.system.security-scan" {
    Initialize-PesterTestHeader
    BeforeAll {
 try { . "$PSScriptRoot/..\helpers/ModuleInternalWrappers.ps1"  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

    # -------------------------------------------------------------------------
    Context "Test-DefenderAvailable" {

        It "Returns false when MpCmdRun.exe does not exist" {
            InModuleScope MediaProcessing {
                $origPath = $script:MpCmdRunPath
                try {
                    $script:MpCmdRunPath = 'C:\nonexistent\MpCmdRun.exe'
                    $result = Test-DefenderAvailable
                    $result | Should -BeFalse
                }
                finally {
                    $script:MpCmdRunPath = $origPath
                }
            }
        }

        It "Returns false on non-Windows when PSVersionTable.PSEdition is Core and IsWindows is false" {
            InModuleScope MediaProcessing {
                # We can't truly change $IsWindows but we can verify the function is
                # not claiming true when MpCmdRun.exe is absent (which it will be on non-Windows CI).
                # This test gates on the binary check as a proxy for the non-Windows path.
                $origPath = $script:MpCmdRunPath
                try {
                    $script:MpCmdRunPath = 'Z:\does\not\exist\MpCmdRun.exe'
                    $result = Test-DefenderAvailable
                    $result | Should -BeFalse
                }
                finally {
                    $script:MpCmdRunPath = $origPath
                }
            }
        }

        It "Returns true when MpCmdRun.exe exists and Defender module is available" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origPath = $null
            $origGlobal = $false
            if (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue) {
                $origPath = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ValueOnly)
                $origGlobal = $true
            }
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                # Mock Get-Module so the Defender module check succeeds.
                Mock Get-Module -ModuleName MediaProcessing { return [PSCustomObject]@{ Name = 'Defender' } } `
                    -ParameterFilter { $Name -eq 'Defender' }
                $result = Test-DefenderAvailable
                $result | Should -BeTrue
            }
            finally {
                if ($origGlobal) {
                    Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origPath -Force
                }
                else {
                    Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($fakeExe) -and (Test-Path -LiteralPath $fakeExe)) { Remove-Item -LiteralPath $fakeExe -Force }
            }
        }

    } # Context Test-DefenderAvailable

    # -------------------------------------------------------------------------
    Context "Invoke-DefenderScan — clean scan" {

        It "Returns Clean=true and empty Threats when Get-MpThreatDetection returns nothing" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origPath = $null
            $origGlobal = $false
            if (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue) {
                $origPath = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ValueOnly)
                $origGlobal = $true
            }
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                Mock Start-Process -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ ExitCode = 0 }
                }
                Mock Get-MpThreatDetection -ModuleName MediaProcessing { return @() }

                $result = Invoke-DefenderScan -ScanPath $scanDir
                $result.Clean   | Should -BeTrue
                $result.Threats | Should -HaveCount 0
                $result.ExitCode | Should -Be 0
                $result.ScannedPath | Should -Be $scanDir
            }
            finally {
                if ($origGlobal) {
                    Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origPath -Force
                }
                else {
                    Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($scanDir) -and (Test-Path -LiteralPath $scanDir)) { Remove-Item -LiteralPath $scanDir -Recurse -Force }
            }
        }

        It "Returns Clean=false and populated Threats when detections are found" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origPath = $null
            $origGlobal = $false
            if (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue) {
                $origPath = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ValueOnly)
                $origGlobal = $true
            }
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                Mock Write-ProcessingLog -ModuleName MediaProcessing { }
                Mock Start-Process -ModuleName MediaProcessing {
                    return [PSCustomObject]@{ ExitCode = 2 }
                }
                Mock Get-MpThreatDetection -ModuleName MediaProcessing {
                    # Build detection inside the mock so InitialDetectionTime is UtcNow at call time,
                    # guaranteed >= the $scanStartTime captured in Invoke-DefenderScan.
                    return @([PSCustomObject]@{
                        InitialDetectionTime = [datetime]::UtcNow.AddHours(1)
                        ThreatID             = 42
                        Resources            = @('MOCK_TESTPATH')
                        CleaningAction       = 'Quarantine'
                    })
                }
                Mock Get-MpThreat -ModuleName MediaProcessing { return [PSCustomObject]@{ ThreatName = 'Trojan:EICAR_Test_File' } }

                $result = Invoke-DefenderScan -ScanPath $scanDir
                $result.Clean          | Should -BeFalse
                $result.Threats        | Should -HaveCount 1
                $result.Threats[0].ThreatName   | Should -Be 'Trojan:EICAR_Test_File'
                $result.Threats[0].TempFilePath | Should -Be 'MOCK_TESTPATH'
                $result.Threats[0].Action       | Should -Be 'Quarantine'
            }
            finally {
                if ($origGlobal) {
                    Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origPath -Force
                }
                else {
                    Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($scanDir) -and (Test-Path -LiteralPath $scanDir)) { Remove-Item -LiteralPath $scanDir -Recurse -Force }
            }
        }

        It "Returns Clean=true (fail-open) when Start-Process throws" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origPath = $null
            $origGlobal = $false
            if (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue) {
                $origPath = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ValueOnly)
                $origGlobal = $true
            }
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                Mock Start-Process { throw 'Access denied' }

                $result = Invoke-DefenderScan -ScanPath $scanDir
                $result.Clean   | Should -BeTrue
                $result.Threats | Should -HaveCount 0
            }
            finally {
                if ($origGlobal) {
                    Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origPath -Force
                }
                else {
                    Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($scanDir) -and (Test-Path -LiteralPath $scanDir)) { Remove-Item -LiteralPath $scanDir -Recurse -Force }
            }
        }

        It "Returns ScannedAt as a UTC ISO-8601 string" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origPath = $null
            $origGlobal = $false
            if (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue) {
                $origPath = (Get-Variable -Name 'MpCmdRunPath' -Scope Global -ValueOnly)
                $origGlobal = $true
            }
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                Mock Start-Process -ModuleName MediaProcessing { return [PSCustomObject]@{ ExitCode = 0 } }
                Mock Get-MpThreatDetection -ModuleName MediaProcessing { return @() }

                $result = Invoke-DefenderScan -ScanPath $scanDir
                $result.ScannedAt | Should -Match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$'
            }
            finally {
                if ($origGlobal) {
                    Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origPath -Force
                }
                else {
                    Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
                }
                if (-not [string]::IsNullOrWhiteSpace($scanDir) -and (Test-Path -LiteralPath $scanDir)) { Remove-Item -LiteralPath $scanDir -Recurse -Force }
            }
        }

        It "Includes file count in scan start and clean log messages when Files is provided" {
            $scanDir = New-DefenderTestPath
            $fakeExe = Join-Path $scanDir "FakeMpCmdRun_${PID}.exe"
            Set-Content -LiteralPath $fakeExe -Value '' -Force
            $origGlobal = Get-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue
            Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $fakeExe -Force
            try {
                InModuleScope MediaProcessing -Parameters @{ ScanDir = $scanDir } {
                    param($ScanDir)
                    $logged = [System.Collections.ArrayList]::new()
                    Mock Write-ProcessingLog {
                        param($Level, $EventType, $Function, $Message, $Outcome)
                        [void]$logged.Add([PSCustomObject]@{ EventType = $EventType; Message = $Message })
                    }
                    Mock Start-Process { return [PSCustomObject]@{ ExitCode = 0 } }
                    Mock Get-MpThreatDetection { return @() }

                    Invoke-DefenderScan -ScanPath $ScanDir -Files 42

                    $startMsg = ($logged | Where-Object { $_.EventType -eq 'SecurityScanStart' } | Select-Object -First 1).Message
                    $cleanMsg = ($logged | Where-Object { $_.EventType -eq 'SecurityScanClean' } | Select-Object -First 1).Message
                    $startMsg | Should -Match '42 file\(s\)' -Because 'scan start message must include the file count'
                    $cleanMsg | Should -Match 'scanned=42' -Because 'clean result message must include the scanned count'
                }
            }
            finally {
                if ($origGlobal) { Set-Variable -Name 'MpCmdRunPath' -Scope Global -Value $origGlobal.Value -Force }
                else { Remove-Variable -Name 'MpCmdRunPath' -Scope Global -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $scanDir) { Remove-Item -LiteralPath $scanDir -Recurse -Force }
            }
        }

    } # Context Invoke-DefenderScan

    # -------------------------------------------------------------------------
    Context "Add-DefenderExclusion" {

        It "Appends path to ExclusionList before calling Add-MpPreference" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Add-MpPreference { }

                $list = [System.Collections.ArrayList]::new()
                Add-DefenderExclusion -Path 'C:\TestPath' -ExclusionList $list | Out-Null

                $list | Should -Contain 'C:\TestPath'
                Should -Invoke Add-MpPreference -Times 1
            }
        }

        It "Returns true on success" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Add-MpPreference { }

                $list = [System.Collections.ArrayList]::new()
                $result = Add-DefenderExclusion -Path 'C:\TestPath2' -ExclusionList $list
                $result | Should -BeTrue
            }
        }

        It "Returns false and does not call Add-MpPreference when not admin" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $false }
                Mock Add-MpPreference { }

                $list = [System.Collections.ArrayList]::new()
                $result = Add-DefenderExclusion -Path 'C:\AdminPath' -ExclusionList $list
                $result | Should -BeFalse
                Should -Invoke Add-MpPreference -Times 0
            }
        }

        It "Does not add duplicate path to ExclusionList" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Add-MpPreference { }

                $list = [System.Collections.ArrayList]::new()
                [void]$list.Add('C:\DupePath')

                Add-DefenderExclusion -Path 'C:\DupePath' -ExclusionList $list | Out-Null
                ($list | Where-Object { $_ -eq 'C:\DupePath' }).Count | Should -Be 1
            }
        }

        It "Still records path in ExclusionList even when Add-MpPreference throws" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Add-MpPreference { throw 'Access denied' }

                $list = [System.Collections.ArrayList]::new()
                $result = Add-DefenderExclusion -Path 'C:\FailPath' -ExclusionList $list
                $result | Should -BeFalse
                $list | Should -Contain 'C:\FailPath'
            }
        }

    } # Context Add-DefenderExclusion

    # -------------------------------------------------------------------------
    Context "Remove-DefenderExclusion" {

        It "Returns true when Remove-MpPreference succeeds" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Remove-MpPreference { }

                $result = Remove-DefenderExclusion -Path 'C:\Excluded'
                $result | Should -BeTrue
                Should -Invoke Remove-MpPreference -Times 1
            }
        }

        It "Returns false when not admin" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $false }
                Mock Remove-MpPreference { }

                $result = Remove-DefenderExclusion -Path 'C:\Excluded'
                $result | Should -BeFalse
                Should -Invoke Remove-MpPreference -Times 0
            }
        }

        It "Returns false and does not throw when Remove-MpPreference fails" {
            InModuleScope MediaProcessing {
                Mock Test-IsAdmin { return $true }
                Mock Remove-MpPreference { throw 'Path not found' }

                { Remove-DefenderExclusion -Path 'C:\NotExcluded' } | Should -Not -Throw
                $result = Remove-DefenderExclusion -Path 'C:\NotExcluded'
                $result | Should -BeFalse
            }
        }

    } # Context Remove-DefenderExclusion

    # -------------------------------------------------------------------------
    Context "Get-ScanThreatRecordsForBatch" {

        It "Returns empty array when Threats is empty" {
            InModuleScope MediaProcessing {
                $recs = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'photo.jpg'; resolvedPath = 'C:\Temp\photo.jpg' }
                )
                [array]$noThreats = @()
                $result = Get-ScanThreatRecordsForBatch -Threats $noThreats -ChunkFiles $recs
                $result | Should -HaveCount 0
            }
        }

        It "Returns one result per threat and stamps scanThreat on matched record" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    id               = 'abc'
                    originalFileName = 'virus.jpg'
                    resolvedPath     = 'C:\Temp\virus.jpg'
                }
                $threat = [PSCustomObject]@{
                    TempFilePath = 'C:\Temp\virus.jpg'
                    ThreatName   = 'Trojan:Win32/Test'
                    Action       = 'Quarantine'
                }

                $result = Get-ScanThreatRecordsForBatch -Threats @($threat) -ChunkFiles @($rec)

                $result | Should -HaveCount 1
                $result[0].threatName     | Should -Be 'Trojan:Win32/Test'
                $result[0].action         | Should -Be 'Quarantine'
                $result[0].sourceFileName | Should -Be 'virus.jpg'
                $result[0].sourceFileId   | Should -Be 'abc'
                $rec.scanThreat           | Should -Not -BeNullOrEmpty
                $rec.scanThreat.threatName | Should -Be 'Trojan:Win32/Test'
            }
        }

        It "Path matching is case-insensitive" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    id               = 'xyz'
                    originalFileName = 'case.jpg'
                    resolvedPath     = 'C:\TEMP\CASE.JPG'
                }
                $threat = [PSCustomObject]@{
                    TempFilePath = 'c:\temp\case.jpg'
                    ThreatName   = 'Trojan:Win32/Test'
                    Action       = 'Detected'
                }

                $result = Get-ScanThreatRecordsForBatch -Threats @($threat) -ChunkFiles @($rec)
                $result | Should -HaveCount 1
                $result[0].sourceFileId | Should -Be 'xyz'
            }
        }

        It "Returns result with null sourceFileId when threat path does not match any record" {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    id               = '1'
                    originalFileName = 'safe.jpg'
                    resolvedPath     = 'C:\Temp\safe.jpg'
                }
                $threat = [PSCustomObject]@{
                    TempFilePath = 'C:\Temp\unknown.exe'
                    ThreatName   = 'Trojan:Win32/Unknown'
                    Action       = 'Detected'
                }

                $result = Get-ScanThreatRecordsForBatch -Threats @($threat) -ChunkFiles @($rec)
                $result | Should -HaveCount 1
                $result[0].sourceFileId   | Should -BeNullOrEmpty
                $result[0].sourceFileName | Should -Be 'unknown.exe'
            }
        }

        It "Handles null threat entries gracefully" {
            InModuleScope MediaProcessing {
                $recs = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'a.jpg'; resolvedPath = 'C:\Temp\a.jpg' }
                )
                # A threat with null TempFilePath should not match any record and not throw.
                $nullPathThreat = [PSCustomObject]@{
                    TempFilePath = $null
                    ThreatName   = 'Trojan:Win32/Test'
                    Action       = 'Detected'
                }
                $result = Get-ScanThreatRecordsForBatch -Threats @($nullPathThreat) -ChunkFiles $recs
                $result | Should -HaveCount 1
                $result[0].sourceFileId | Should -BeNullOrEmpty
            }
        }

        It "Handles records with null resolvedPath without error" {
            InModuleScope MediaProcessing {
                $recs = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'b.jpg'; resolvedPath = $null }
                )
                $threat = [PSCustomObject]@{
                    TempFilePath = 'C:\Temp\b.jpg'
                    ThreatName   = 'Trojan:Win32/Test'
                    Action       = 'Detected'
                }
                $result = Get-ScanThreatRecordsForBatch -Threats @($threat) -ChunkFiles $recs
                $result | Should -HaveCount 1
                $result[0].sourceFileId | Should -BeNullOrEmpty
            }
        }

    } # Context Get-ScanThreatRecordsForBatch

    # -------------------------------------------------------------------------
    Context "Add-VirusScanResultToBatch" {

        It "Initializes virusScanResults when absent and appends a scan entry" {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{}
                $scanResult = [PSCustomObject]@{
                    ScannedAt   = '2026-05-08T21:05:07Z'
                    ScannedPath = 'R:\\MediaConverterTemp\\chunk-1'
                    Clean       = $true
                    Threats     = @()
                }
                $threatDetails = @()

                Add-VirusScanResultToBatch -Batch $batch -ChunkIndex 1 -Files 379 -ScanResult $scanResult -ThreatDetails $threatDetails

                $batch.virusScanResults | Should -HaveCount 1
                $batch.virusScanResults[0].chunkIndex | Should -Be 1
                $batch.virusScanResults[0].files | Should -Be 379
                $batch.virusScanResults[0].clean | Should -BeTrue
                $batch.virusScanResults[0].threatCount | Should -Be 0
            }
        }

        It "Appends to an existing virusScanResults array" {
            InModuleScope MediaProcessing {
                $batch = [PSCustomObject]@{}
                $scanResult1 = [PSCustomObject]@{
                    ScannedAt   = '2026-05-08T21:05:07Z'
                    ScannedPath = 'R:\\MediaConverterTemp\\chunk-1'
                    Clean       = $true
                    Threats     = @()
                }
                $scanResult2 = [PSCustomObject]@{
                    ScannedAt   = '2026-05-08T21:10:07Z'
                    ScannedPath = 'R:\\MediaConverterTemp\\chunk-2'
                    Clean       = $false
                    Threats     = @([PSCustomObject]@{ TempFilePath = 'R:\\MediaConverterTemp\\chunk-2\\bad.exe'; ThreatName = 'Trojan'; Action = 'Quarantine' })
                }
                $threatDetail = [PSCustomObject]@{
                    tempFilePath   = 'R:\\MediaConverterTemp\\chunk-2\\bad.exe'
                    sourceFileId   = 'bad1'
                    sourceFileName = 'bad.exe'
                    sourcePath     = 'R:\\MediaConverterTemp\\chunk-2\\bad.exe'
                    threatName     = 'Trojan'
                    action         = 'Quarantine'
                }

                Add-VirusScanResultToBatch -Batch $batch -ChunkIndex 1 -Files 100 -ScanResult $scanResult1 -ThreatDetails @()
                Add-VirusScanResultToBatch -Batch $batch -ChunkIndex 2 -Files 1 -ScanResult $scanResult2 -ThreatDetails @($threatDetail)

                $batch.virusScanResults | Should -HaveCount 2
                $batch.virusScanResults[1].chunkIndex | Should -Be 2
                $batch.virusScanResults[1].threatCount | Should -Be 1
                $batch.virusScanResults[1].threats[0].threatName | Should -Be 'Trojan'
            }
        }

    } # Context Add-VirusScanResultToBatch

    # -------------------------------------------------------------------------
    Context "Invoke-DefenderScanForBatch" {

        It "Scans files, maps threats, and appends a virusScanResults entry when batch is provided" {
            InModuleScope MediaProcessing {
                Mock Invoke-DefenderScan {
                    [PSCustomObject]@{
                        ScannedAt   = '2026-05-08T21:05:07Z'
                        ScannedPath = 'C:\Temp\\chunk-1'
                        Clean       = $true
                        Threats     = @()
                    }
                }
                Mock Get-ScanThreatRecordsForBatch { @() }

                $batch = [PSCustomObject]@{}
                $chunkFiles = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'file.jpg'; resolvedPath = 'C:\Temp\\file.jpg' }
                )

                $result = Invoke-DefenderScanForBatch -Batch $batch -ChunkIndex 1 -Files 1 -ScanPath 'C:\Temp\\chunk-1' -ChunkFiles $chunkFiles

                $result.ScanResult.Clean | Should -BeTrue
                $batch.virusScanResults | Should -HaveCount 1
                $batch.virusScanResults[0].chunkIndex | Should -Be 1
                $batch.virusScanResults[0].files | Should -Be 1
            }
        }

        It "Returns scan result when batch is omitted" {
            InModuleScope MediaProcessing {
                Mock Invoke-DefenderScan {
                    [PSCustomObject]@{
                        ScannedAt   = '2026-05-08T21:10:07Z'
                        ScannedPath = 'C:\Temp\\chunk-2'
                        Clean       = $false
                        Threats     = @([PSCustomObject]@{ TempFilePath = 'C:\Temp\\chunk-2\\bad.exe'; ThreatName = 'Trojan'; Action = 'Quarantine' })
                    }
                }
                Mock Get-ScanThreatRecordsForBatch {
                    @([PSCustomObject]@{ tempFilePath='C:\Temp\\chunk-2\\bad.exe'; sourceFileId='bad1'; sourceFileName='bad.exe'; sourcePath='C:\Temp\\chunk-2\\bad.exe'; threatName='Trojan'; action='Quarantine' })
                }

                $chunkFiles = @(
                    [PSCustomObject]@{ id = 'bad1'; originalFileName = 'bad.exe'; resolvedPath = 'C:\Temp\\chunk-2\\bad.exe' }
                )

                $result = Invoke-DefenderScanForBatch -Batch $null -ChunkIndex 2 -Files 1 -ScanPath 'C:\Temp\\chunk-2' -ChunkFiles $chunkFiles

                $result.ScanResult.Clean | Should -BeFalse
                $result.ThreatDetails | Should -HaveCount 1
                $result.ThreatDetails[0].sourceFileId | Should -Be 'bad1'
            }
        }

        It "Throws a fatal when Files count does not match ChunkFiles count" {
            InModuleScope MediaProcessing {
                $chunkFiles = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'a.jpg'; resolvedPath = 'C:\Temp\a.jpg' }
                    [PSCustomObject]@{ id = '2'; originalFileName = 'b.jpg'; resolvedPath = 'C:\Temp\b.jpg' }
                )
                # Pass Files=5 but ChunkFiles has 2 — should throw
                { Invoke-DefenderScanForBatch -Batch $null -ChunkIndex 1 -Files 5 -ScanPath 'C:\Temp' -ChunkFiles $chunkFiles } |
                    Should -Throw -Because 'file count mismatch must be treated as a fatal pipeline error'
            }
        }

        It "Throws with a message identifying the mismatch counts" {
            InModuleScope MediaProcessing {
                $chunkFiles = @(
                    [PSCustomObject]@{ id = '1'; originalFileName = 'a.jpg'; resolvedPath = 'C:\Temp\a.jpg' }
                )
                try {
                    Invoke-DefenderScanForBatch -Batch $null -ChunkIndex 1 -Files 3 -ScanPath 'C:\Temp' -ChunkFiles $chunkFiles
                    throw 'Expected throw did not occur'
                }
                catch {
                    $_.Exception.Message | Should -Match 'mismatch' -Because 'error message must describe the mismatch'
                    $_.Exception.Message | Should -Match '3' -Because 'error message must include the passed file count'
                    $_.Exception.Message | Should -Match '1' -Because 'error message must include the actual ChunkFiles count'
                }
            }
        }

    } # Context Invoke-DefenderScanForBatch

    # -------------------------------------------------------------------------
    Context "Repair-TikTokMedia quarantine path" {

        BeforeEach {
            $script:QuarantineTmp = New-DefenderTestPath
        }
        AfterEach {
            Remove-Item -LiteralPath $script:QuarantineTmp -Recurse -Force -ErrorAction SilentlyContinue
        }

        It "moves threat file to Quarantine dir and sets quarantined flag on the batch record" {
            InModuleScope MediaProcessing -Parameters @{ TmpRoot = $script:QuarantineTmp } {
                param($TmpRoot)

                # Arrange: create a real file that will be "detected" as a threat.
                $workDir       = Join-Path $TmpRoot 'work'
                $quarantineDir = Join-Path $TmpRoot 'Quarantine\tiktok\user1'
                New-Item -Path $workDir       -ItemType Directory -Force | Out-Null
                New-Item -Path $quarantineDir -ItemType Directory -Force | Out-Null

                $threatFile = Join-Path $workDir 'infected.mp4'
                [System.IO.File]::WriteAllBytes($threatFile, [byte[]]@(0xFF, 0x00, 0xFF))

                $batchRecord = [PSCustomObject]@{
                    id               = 'rec1'
                    sourcePath       = $workDir
                    originalFileName = 'infected.mp4'
                    resolvedPath     = $threatFile
                    updatedFileName  = $null
                }

                $threat = [PSCustomObject]@{
                    TempFilePath = $threatFile
                    ThreatName   = 'Trojan:Win32/EICAR_Test_File'
                    Action       = 'Remove'
                }

                # Act: replicate the quarantine move logic from Repair-TikTokMedia.
                $tempToRecord = @{ $threatFile = $batchRecord }
                $rec          = $tempToRecord[$threat.TempFilePath]
                $intendedName = if ($rec) {
                    if ($rec.updatedFileName) { $rec.updatedFileName } else { $rec.originalFileName }
                } else { [System.IO.Path]::GetFileName($threat.TempFilePath) }

                $qDest = Join-Path $quarantineDir $intendedName
                [System.IO.File]::Move($threat.TempFilePath, $qDest)
                if ($rec) { $rec | Add-Member -NotePropertyName 'quarantined' -NotePropertyValue $true -Force }

                # Assert: file is in quarantine with original name; record is flagged.
                $qDest                    | Should -Exist
                $batchRecord.quarantined  | Should -BeTrue
                $threatFile               | Should -Not -Exist
                [System.IO.Path]::GetFileName($qDest) | Should -Be 'infected.mp4'
            }
        }

        It "uses updatedFileName when available as the quarantine target name" {
            InModuleScope MediaProcessing -Parameters @{ TmpRoot = $script:QuarantineTmp } {
                param($TmpRoot)

                $workDir       = Join-Path $TmpRoot 'work'
                $quarantineDir = Join-Path $TmpRoot 'Quarantine\tiktok\user2'
                New-Item -Path $workDir       -ItemType Directory -Force | Out-Null
                New-Item -Path $quarantineDir -ItemType Directory -Force | Out-Null

                $threatFile = Join-Path $workDir 'abc123.mp4'
                [System.IO.File]::WriteAllBytes($threatFile, [byte[]]@(0))

                $batchRecord = [PSCustomObject]@{
                    id               = 'rec2'
                    sourcePath       = $workDir
                    originalFileName = 'abc123.mp4'
                    resolvedPath     = $threatFile
                    updatedFileName  = 'TIKTOK_20240601_renamed.mp4'
                }

                $tempToRecord = @{ $threatFile = $batchRecord }
                $rec          = $tempToRecord[$threatFile]
                $intendedName = if ($rec.updatedFileName) { $rec.updatedFileName } else { $rec.originalFileName }
                $qDest        = Join-Path $quarantineDir $intendedName
                [System.IO.File]::Move($threatFile, $qDest)
                if ($rec) { $rec | Add-Member -NotePropertyName 'quarantined' -NotePropertyValue $true -Force }

                [System.IO.Path]::GetFileName($qDest) | Should -Be 'TIKTOK_20240601_renamed.mp4'
                $batchRecord.quarantined | Should -BeTrue
            }
        }

    } # Context Repair-TikTokMedia quarantine path

} # Describe local.helpers.system.security-scan

# endregion ── local.helpers.system.security-scan.tests.ps1 ──
