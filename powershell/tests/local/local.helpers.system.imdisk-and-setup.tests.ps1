. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 10

# region ── local.imdisk-resolution.tests.ps1 ──

Describe 'local.helpers.system.imdisk.resolution' {
    Initialize-PesterTestHeader
    BeforeAll {
 try { Import-Module (Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1") -DisableNameChecking -Force ; . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\ProcessingTemp.ps1'))  }
 catch {
     Write-Host "BeforeAll exception: $($_.Exception.Message)"
     throw
 }
}

    It 'Prefers imdisk.exe when available (does not call module/session stub)' {
        $imcmd = Get-Command imdisk -ErrorAction SilentlyContinue
        if (-not $imcmd -or $imcmd.CommandType -ne 'Application') { Write-Verbose 'Skipping: imdisk.exe not present' ; return }

        # Install a module-scoped stub that would fail if invoked
        $script:StubCalled = $false
        Set-Item -Path Function:\MediaProcessing\imdisk -Value { param($ArgList) $script:StubCalled = $true; throw 'stub-called' } -Force
        try {
            $all = Invoke-ImDisk -Args @('-l') -Verbose 4>&1
            $script:StubCalled | Should -BeFalse -Because 'External imdisk.exe should be preferred when present'
            ($all -ne $null) | Should -BeTrue

            # Normalize all output items to text (handle VerboseRecord objects when 4>&1 is used)
            $allText = ($all | ForEach-Object { if ($_ -is [System.Management.Automation.VerboseRecord]) { $_.Message } else { $_.ToString() } }) -join "`n"
            # Confirm the module stub was not called and that the external imdisk output is present
            $allText | Should -Match '(Device:\s*R: backing:|\\Device\\ImDisk|Control program for the ImDisk Virtual Disk Driver)' -Because 'Expected imdisk.exe output when system imdisk is available'

            $cmd = Get-Command imdisk -ErrorAction SilentlyContinue
            if ($cmd -and $cmd.CommandType -eq 'Application') {
                # Real executable detected — accept device-listing or help banner as evidence
                ($allText -match '(Device:\s*R: backing:|\\Device\\ImDisk|Control program for the ImDisk Virtual Disk Driver)') | Should -BeTrue -Because 'Expected output from system imdisk.exe'
            }
        }
        finally { Remove-Item -Path Function:\MediaProcessing\imdisk -ErrorAction SilentlyContinue }
    }

    It 'Respects FORCE_IMDISK_TESTS and prefers module stub when set' {
        # Skip when a real system imdisk is present — injected stubs are unreliable in that environment
        if (Get-Command imdisk -ErrorAction SilentlyContinue) { Write-Verbose 'Skipping: system imdisk present; cannot assert FORCE_IMDISK_TESTS behavior reliably' ; return }
        # Use module-scoped stub and set FORCE_IMDISK_TESTS so stubbing behavior is exercised
        $env:FORCE_IMDISK_TESTS = '1'
        # Install both module-scoped and session-scoped stubs to ensure the module picks up the test stub in all environments
        Set-Item -Path Function:\MediaProcessing\imdisk -Value { param($ArgList) 'FORCE-STUB' } -Force
        Set-Item -Path Function:\imdisk -Value { param($ArgList) $script:StubHit = $true; 'FORCE-STUB' } -Force
        try {
            # Sanity-check that stubs are visible
            (Get-Command -Name 'MediaProcessing\imdisk' -ErrorAction SilentlyContinue).CommandType | Should -Be 'Function'
            (Get-Command -Name 'imdisk' -ErrorAction SilentlyContinue).CommandType | Should -Be 'Function'
            # Also assert the ScriptBlock is present for both (helps detect runspace/scope issues)
            (Get-Command -Name 'MediaProcessing\imdisk' -ErrorAction SilentlyContinue).ScriptBlock | Should -Not -BeNullOrEmpty -Because 'Module-scoped stub should expose a ScriptBlock in this runspace'
            (Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'imdisk' } | Select-Object -First 1).ScriptBlock | Should -Not -BeNullOrEmpty -Because 'Session-level stub should expose a ScriptBlock in this runspace'

            $all = Invoke-ImDisk -Args @('-l') -Verbose 4>&1
            $allText = ($all | ForEach-Object { if ($_ -is [System.Management.Automation.VerboseRecord]) { $_.Message } else { $_.ToString() } }) -join "`n"
            Write-Host "DEBUG Invoke-ImDisk output:`n$allText"
            $allText | Should -Match 'FORCE-STUB' -Because 'Invoke-ImDisk must call the module/session stub when FORCE_IMDISK_TESTS is set'
        }
        finally {
            Remove-Item -Path Function:\MediaProcessing\imdisk -ErrorAction SilentlyContinue
            Remove-Item -Path Function:\imdisk -ErrorAction SilentlyContinue
            Remove-Item Env:FORCE_IMDISK_TESTS -ErrorAction SilentlyContinue
        }
    }
}

# endregion ── local.imdisk-resolution.tests.ps1 ──

# region ── local.test-imdisk-backing.tests.ps1 ──

Describe "local.helpers.system.test-imdisk-backing" {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt ($script:PerTestTimeoutSeconds -or 10)) { throw "Test exceeded ${($script:PerTestTimeoutSeconds -or 10)}s timeout" } } }

    BeforeAll {
        try {
        Import-Module (Join-Path $PSScriptRoot "..\..\src\MediaProcessing.psm1") -DisableNameChecking -Force
        # Ensure ProcessingTemp helpers (Test-ImDiskBackingUsesPagefile, Invoke-ImDisk, New-RamDiskForConvert) are visible to these tests
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\ProcessingTemp.ps1'))
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It "Detects pagefile backing (pagefile.sys present)" {
        $create = "Using pagefile backing: pagefile.sys"
        $list = "Device: R: backing: pagefile.sys"
        Test-ImDiskBackingUsesPagefile -CreateOut $create -ImDiskList $list | Should -BeTrue
    }

    It "Detects virtual memory mention" {
        $create = "Created device; using Virtual Memory"
        $list = ""
        Test-ImDiskBackingUsesPagefile -CreateOut $create -ImDiskList $list | Should -BeTrue
    }

    It "Detects swap mention" {
        $create = "Created; backing: swap"
        $list = ""
        Test-ImDiskBackingUsesPagefile -CreateOut $create -ImDiskList $list | Should -BeTrue
    }

    It "Does not detect pagefile for normal success output" {
        $create = "Created device: R:"
        $list = "Device: R: backing: physical memory"
        Test-ImDiskBackingUsesPagefile -CreateOut $create -ImDiskList $list | Should -BeFalse
    }
}

# endregion ── local.test-imdisk-backing.tests.ps1 ──

# region ── local.test-setup.tests.ps1 ──

Describe 'local.helpers.system.test-setup' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw "Test exceeded 10s timeout" } } }

    BeforeEach {
        $guid = [guid]::NewGuid().ToString()
        $TestRoot = Join-Path $script:TestsTempRoot "test-setup-test-$guid"
        New-Item -Path $TestRoot -ItemType Directory -Force | Out-Null

        $raw = Join-Path $TestRoot 'test-data\raw-data'
        $media = Join-Path $TestRoot 'test-data\media'
        $unzipped = Join-Path $raw 'unzipped'
        New-Item -Path (Join-Path $TestRoot 'test-data') -ItemType Directory -Force | Out-Null
        New-Item -Path $raw -ItemType Directory -Force | Out-Null
        New-Item -Path $media -ItemType Directory -Force | Out-Null

        $staging = Join-Path $TestRoot 'staging'
        New-Item -Path $staging -ItemType Directory -Force | Out-Null
        1..3 | ForEach-Object { Set-Content -LiteralPath (Join-Path $staging "file$_.txt") -Value ("content $_") }
        $zipPath = Join-Path $raw 'sample.zip'
        Compress-Archive -Path (Join-Path $staging '*') -DestinationPath $zipPath -Force

        New-Item -Path $unzipped -ItemType Directory -Force | Out-Null
        1..3 | ForEach-Object { Set-Content -LiteralPath (Join-Path $unzipped "file$_.txt") -Value ("existing $_") }

        $origSetup = Join-Path $PSScriptRoot '..\helpers\test-setup.ps1'
        # Place the copied setup into a helpers subfolder so the script's internal relative paths resolve to the local test-data folder
        $helpersDest = Join-Path $TestRoot 'helpers'
        New-Item -Path $helpersDest -ItemType Directory -Force | Out-Null
        Copy-Item -LiteralPath $origSetup -Destination (Join-Path $helpersDest 'test-setup.ps1') -Force

        $script:TestRoot = $TestRoot
        $script:Raw = $raw
        $script:Media = $media
        $script:Unzipped = $unzipped
        $script:ZipPath = $zipPath

        (Get-ChildItem -LiteralPath $unzipped -File -Recurse -ErrorAction Stop).Count | Should -Be 3
    }

    AfterEach {
        if (Test-Path $script:TestRoot) { Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Context 'When unzipped exists with same file count as zip entries' {
        It 'Skips unzipping and copies existing unzipped files to media' {
            $setupScript = Join-Path $script:TestRoot 'helpers\test-setup.ps1'
            Push-Location $script:TestRoot | Out-Null
            try {
                $cmds = 'New-Item', 'Copy-Item', 'Set-Content', 'Get-ChildItem', 'Compress-Archive', 'Expand-Archive', 'Compress-Archive'
                foreach ($c in $cmds) {
                    $cmd = Get-Command -Name $c -ErrorAction SilentlyContinue
                    if ($cmd) { Write-Verbose ("Command {0}: Type={1} Source={2}" -f $c, $cmd.CommandType, $cmd.Source) }
                    else { Write-Verbose ("Command {0}: NotFound" -f $c) }
                }

                $oldEAP = $ErrorActionPreference
                $ErrorActionPreference = 'Stop'
                try {
                    Set-PSDebug -Trace 2
                    try { $null = & $setupScript 2>&1 } finally { Set-PSDebug -Off }
                }
                catch {
                    Write-Verbose "Debug: exception while running test-setup in test context: $($_ | Out-String)"
                    throw
                }
                finally { $ErrorActionPreference = $oldEAP }
            }
            finally { Pop-Location | Out-Null }

            $mediaFiles = Get-ChildItem -LiteralPath $script:Media -File -Recurse -ErrorAction Stop
            if ($mediaFiles.Count -lt 3) { throw "Expected at least 3 media files, got $($mediaFiles.Count)" }

            $unzFiles = Get-ChildItem -LiteralPath $script:Unzipped -File -Recurse -ErrorAction Stop
            if ($unzFiles.Count -ne 3) { throw "Expected 3 unzipped files, got $($unzFiles.Count)" }

            foreach ($f in $unzFiles) { $content = (Get-Content -LiteralPath $f.FullName -ErrorAction Stop) -join "`n"; if ($content -notmatch '^existing ') { throw "Unzipped file $($f.Name) content mismatch: $content" } }

            Push-Location $script:TestRoot | Out-Null
            try { $quietOut = & $setupScript -Quiet 3>&1 4>&1 5>&1 6>&1 2>&1 } finally { Pop-Location | Out-Null }
            if (($quietOut -join "`n") -match '(Created zip|Test data setup complete|Found raw-data)') { throw 'Quiet run emitted informational messages' }
        }
    }

    Context 'Reset-TestData quiet mode' {
        It 'Reset-TestData -Quiet does not emit test-setup informational output' {
            $helpersDir = Join-Path $script:TestRoot 'helpers'
            New-Item -Path $helpersDir -ItemType Directory -Force | Out-Null
            # Mirror the test-data under the helpers folder so Reset-TestData running from $PSScriptRoot (helpers) finds local test-data
            Copy-Item -Path (Join-Path $script:TestRoot 'test-data') -Destination (Join-Path $helpersDir 'test-data') -Recurse -Force
            # Copy helper + setup into the helpers subfolder so $PSScriptRoot resolves to $TestRoot\helpers and Reset-TestData will run the local setup script
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\helpers\TestDataHelpers.ps1') -Destination (Join-Path $script:TestRoot 'helpers\TestDataHelpers.ps1') -Force
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\helpers\test-setup.ps1') -Destination (Join-Path $script:TestRoot 'helpers\test-setup.ps1') -Force
            # Also copy into the test root for compatibility with legacy callers
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\helpers\test-setup.ps1') -Destination (Join-Path $script:TestRoot 'test-setup.ps1') -Force
            . (Join-Path $script:TestRoot 'helpers\TestDataHelpers.ps1')

            $oldVerbose = $VerbosePreference
            try {
                $VerbosePreference = 'Continue'
                $output = & { Reset-TestData -TestDataPath $script:Media -Quiet } *>&1
            }
            finally {
                $VerbosePreference = $oldVerbose
            }

            ($output -join "`n") | Should -Not -Match '(Created zip|Test data setup complete|Found raw-data)'
            (Get-ChildItem -LiteralPath $script:Media -File -Recurse -ErrorAction Stop).Count | Should -BeGreaterThan 0
        }

        It 'Refuses to run when executed outside the tests folder (prevents repo-root creation)' {
            $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("test-setup-outside-{0}" -f ([guid]::NewGuid().ToString()))
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\helpers\test-setup.ps1') -Destination (Join-Path $tmp 'test-setup.ps1') -Force

            try {
                $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
                $proc = Start-Process -FilePath $pwsh -ArgumentList @('-NoProfile','-NoLogo','-ExecutionPolicy','Bypass','-File',(Join-Path $tmp 'test-setup.ps1'),'-Quiet') -PassThru -Wait
                $exit = $proc.ExitCode
            }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

            $exit | Should -Not -Be 0
        }
    }
}

# endregion ── local.test-setup.tests.ps1 ──

# region ── local.testdata-availability.tests.ps1 ──

Describe 'local.helpers.system.testdata-availability' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) { throw "Test exceeded 10s timeout" } } }

    BeforeAll {
        try {
        . "$PSScriptRoot/..\helpers/TestDataHelpers.ps1"
        Reset-TestData -Quiet | Out-Null
        $script:MediaPath = Join-Path $PSScriptRoot '..\test-data\media'
        $script:ZipPath = Join-Path $PSScriptRoot '..\test-data\zip'
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Media folder exists' {
        Test-Path -LiteralPath $script:MediaPath | Should -BeTrue
    }

    It 'Contains at least one image file' {
        $images = Get-ChildItem -LiteralPath $script:MediaPath -File -Recurse -ErrorAction Stop | Where-Object { $_.Extension -match '(?i)\.(jpg|jpeg|png|heic)$' }
        $images.Count | Should -BeGreaterThan 0
    }

    It 'Contains at least one video file' {
        $videos = Get-ChildItem -LiteralPath $script:MediaPath -File -Recurse -ErrorAction Stop | Where-Object { $_.Extension -match '(?i)\.(mp4|mov)$' }
        $videos.Count | Should -BeGreaterThan 0
    }

    It 'Contains at least one image/video pair by base name' {
        $files = Get-ChildItem -LiteralPath $script:MediaPath -File -Recurse -ErrorAction Stop
        $imageExts = '(?i)\.(jpg|jpeg|png|heic)$'
        $videoExts = '(?i)\.(mp4|mov)$'

        $getBase = {
            param($name)
            return ($name -replace '\s*\(\d+\)$', '')
        }

        $imageBases = @{}
        $videoBases = @{}
        foreach ($f in $files) {
            $base = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
            $baseClean = & $getBase $base
            if ($f.Extension -match $imageExts) { $imageBases[$baseClean] = $true }
            if ($f.Extension -match $videoExts) { $videoBases[$baseClean] = $true }
        }

        $pairs = ($imageBases.Keys | Where-Object { $videoBases.ContainsKey($_) })
        $pairs.Count | Should -BeGreaterThan 0
    }

    It 'Zip folder contains at least one zip' {
        Test-Path -LiteralPath $script:ZipPath | Should -BeTrue
        (Get-ChildItem -LiteralPath $script:ZipPath -Filter '*.zip' -File -ErrorAction SilentlyContinue).Count | Should -BeGreaterThan 0
    }
}

# endregion ── local.testdata-availability.tests.ps1 ──

# region ── local.cleanup-ramdisks.tests.ps1 ──

Describe 'local.helpers.system.cleanup-ramdisks' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}
    BeforeEach {
        if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer }
        else { $script:__TestStart = Get-Date }

        $script:TestRoot = Join-Path $script:TestsTempRoot ("cleanup-ramdisks-test-{0}" -f ([guid]::NewGuid().ToString()))
        $script:ToolsDir = Join-Path $script:TestRoot 'tools'
        $script:HelpersDir = Join-Path $script:TestRoot 'src\helpers'
        $script:TempDir = Join-Path $script:TestRoot 'temp'
        $script:CallLog = Join-Path $script:TestRoot 'remove-calls.log'

        New-Item -Path $script:ToolsDir -ItemType Directory -Force | Out-Null
        New-Item -Path $script:HelpersDir -ItemType Directory -Force | Out-Null
        New-Item -Path $script:TempDir -ItemType Directory -Force | Out-Null

        Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\..\tools\cleanup-ramdisks.ps1') -Destination (Join-Path $script:ToolsDir 'cleanup-ramdisks.ps1') -Force

        @'
function Invoke-ImDisk {
    $flatArgs = foreach ($arg in $args) {
        if ($arg -is [System.Array]) {
            foreach ($nested in $arg) { $nested }
        }
        else {
            $arg
        }
    }

    if ($flatArgs -contains '-l' -or $flatArgs -contains 'l') {
        return @(
            'Device: R: backing: physical memory',
            'Device: S: backing: physical memory'
        )
    }

    return ''
}

function Remove-RamDiskForConvert {
    param([string]$DriveLetter)

    Add-Content -LiteralPath $env:CLEANUP_RAMDISKS_CALL_LOG -Value $DriveLetter

    if ($DriveLetter -eq 'R:') {
        return [pscustomobject]@{ Success = $true; Error = $null; Diagnostics = @('removed R:') }
    }

    return [pscustomobject]@{ Success = $false; Error = 'busy'; Diagnostics = @('failed S:') }
}
'@ | Set-Content -LiteralPath (Join-Path $script:HelpersDir 'ProcessingTemp.ps1') -Encoding UTF8

        New-Item -Path (Join-Path $script:TempDir 'MediaConverterTemp_old') -ItemType Directory -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:TempDir 'MediaConverterTemp_old\marker.txt') -Value 'stale'
    }

    AfterEach {
        if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer }
        else {
            $start = $script:__TestStart -as [datetime]
            if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 10) {
                throw 'Test exceeded 10s timeout'
            }
        }

        if (Test-Path -LiteralPath $script:TestRoot) {
            Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'detects all ImDisk drives, reports real status, and removes temp directories' {
        $cleanupScript = Join-Path $script:ToolsDir 'cleanup-ramdisks.ps1'
        $oldTemp = $env:TEMP
        $oldLog = $env:CLEANUP_RAMDISKS_CALL_LOG

        try {
            $env:TEMP = $script:TempDir
            $env:CLEANUP_RAMDISKS_CALL_LOG = $script:CallLog

            $output = & pwsh -NoProfile -ExecutionPolicy Bypass -File $cleanupScript 2>&1 | Out-String

            $output | Should -Match 'Removed RAM disk R:'
            $output | Should -Match 'Failed to remove RAM disk S:: busy'
            $output | Should -Match 'Removed 1 temporary directory under %TEMP%'
            $output | Should -Match 'Removed 1 RAM disk\(s\)'

            (Test-Path -LiteralPath (Join-Path $script:TempDir 'MediaConverterTemp_old')) | Should -BeFalse

            $calls = Get-Content -LiteralPath $script:CallLog -ErrorAction Stop
            @($calls) | Should -Contain 'R:'
            @($calls) | Should -Contain 'S:'
        }
        finally {
            if ($null -ne $oldTemp) { $env:TEMP = $oldTemp } else { Remove-Item Env:TEMP -ErrorAction SilentlyContinue }
            if ($null -ne $oldLog) { $env:CLEANUP_RAMDISKS_CALL_LOG = $oldLog } else { Remove-Item Env:CLEANUP_RAMDISKS_CALL_LOG -ErrorAction SilentlyContinue }
        }
    }
}

# endregion ── local.cleanup-ramdisks.tests.ps1 ──

# region ── local.preferred-onnx-package.tests.ps1 ──

Describe 'local.helpers.system.preferred-onnx-package' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        Import-Module (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1') -DisableNameChecking -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Get-PreferredOnnxPackage is available inside module scope' {
        InModuleScope MediaProcessing {
            (Get-Command Get-PreferredOnnxPackage -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'Get-PreferredOnnxTier is available inside module scope' {
        InModuleScope MediaProcessing {
            (Get-Command Get-PreferredOnnxTier -ErrorAction SilentlyContinue) | Should -Not -BeNullOrEmpty
        }
    }

    It 'Get-PreferredOnnxPackage returns one of the three expected package names' {
        InModuleScope MediaProcessing {
            $valid = @('Microsoft.ML.OnnxRuntime', 'Microsoft.ML.OnnxRuntime.Gpu', 'Microsoft.ML.OnnxRuntime.DirectML')
            $result = Get-PreferredOnnxPackage
            $result | Should -BeIn $valid
        }
    }

    It 'Get-PreferredOnnxTier returns one of the three expected tier names' {
        InModuleScope MediaProcessing {
            $valid = @('cpu', 'gpu', 'directml')
            $result = Get-PreferredOnnxTier
            $result | Should -BeIn $valid
        }
    }

    It 'Get-PreferredOnnxPackage returns a non-empty string' {
        InModuleScope MediaProcessing {
            $result = Get-PreferredOnnxPackage
            $result | Should -Not -BeNullOrEmpty
            $result | Should -BeOfType 'System.String'
        }
    }

    It 'returns cpu tier / CPU package when CIM query is mocked to fail' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { throw 'CIM unavailable' }
            Get-PreferredOnnxTier    | Should -Be 'cpu'
            Get-PreferredOnnxPackage | Should -Be 'Microsoft.ML.OnnxRuntime'
        }
    }

    It 'returns gpu tier / GPU package when an NVIDIA GPU is mocked' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith {
                [pscustomobject]@{ Name = 'NVIDIA GeForce RTX 4090'; DriverVersion = '31.0.15.4575' }
            }
            Get-PreferredOnnxTier    | Should -Be 'gpu'
            Get-PreferredOnnxPackage | Should -Be 'Microsoft.ML.OnnxRuntime.Gpu'
        }
    }

    It 'returns directml tier / DirectML package when a DX12-capable non-NVIDIA GPU is mocked' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith {
                [pscustomobject]@{ Name = 'AMD Radeon RX 7900'; DriverVersion = '31.0.12001.1003' }
            }
            Get-PreferredOnnxTier    | Should -Be 'directml'
            Get-PreferredOnnxPackage | Should -Be 'Microsoft.ML.OnnxRuntime.DirectML'
        }
    }

    It 'returns cpu tier / CPU package when GPU driver version is below DX12 threshold' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith {
                [pscustomobject]@{ Name = 'Intel HD Graphics 3000'; DriverVersion = '8.15.10.2906' }
            }
            Get-PreferredOnnxTier    | Should -Be 'cpu'
            Get-PreferredOnnxPackage | Should -Be 'Microsoft.ML.OnnxRuntime'
        }
    }
}

# endregion ── local.preferred-onnx-package.tests.ps1 ──

# region ── local.onnx-lib-current.tests.ps1 ──

Describe 'local.helpers.system.onnx-lib-current' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        Import-Module (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1') -DisableNameChecking -Force
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Test-OnnxLibCurrent returns true when manifest has no onnxPackages key' {
        InModuleScope MediaProcessing {
            $manifest = @{ models = @{} }
            Test-OnnxLibCurrent -Manifest $manifest | Should -Be $true
        }
    }

    It 'Test-OnnxLibCurrent returns true when manifest is null' {
        InModuleScope MediaProcessing {
            Test-OnnxLibCurrent -Manifest $null | Should -Be $true
        }
    }

    It 'Test-OnnxLibCurrent returns false when managed DLL hash does not match manifest' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { throw 'CIM unavailable' }
            Mock -CommandName Get-FileHash -ModuleName MediaProcessing -MockWith {
                [pscustomobject]@{ Hash = 'AABBCCDD' }
            }

            $manifest = @{
                onnxPackages = @{
                    tiers = @{
                        cpu = @{
                            sha256ManagedDll = 'deadbeef'
                            sha256NativeDll  = 'cafebabe'
                        }
                    }
                }
            }
            Test-OnnxLibCurrent -Manifest $manifest | Should -Be $false
        }
    }

    It 'Test-OnnxLibCurrent returns true when both DLL hashes match manifest for detected tier' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { throw 'CIM unavailable' }
            Mock -CommandName Test-Path -ModuleName MediaProcessing -MockWith { $true }
            $script:callCount = 0
            Mock -CommandName Get-FileHash -ModuleName MediaProcessing -MockWith {
                $script:callCount++
                if ($script:callCount -eq 1) { [pscustomobject]@{ Hash = 'AABBCCDD' } }
                else                         { [pscustomobject]@{ Hash = 'EEFF0011' } }
            }

            $manifest = @{
                onnxPackages = @{
                    tiers = @{
                        cpu = @{
                            sha256ManagedDll = 'aabbccdd'
                            sha256NativeDll  = 'eeff0011'
                        }
                    }
                }
            }
            Test-OnnxLibCurrent -Manifest $manifest | Should -Be $true
        }
    }

    It 'Test-OnnxLibCurrent returns false when managed DLL file is missing' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-CimInstance -ModuleName MediaProcessing -MockWith { throw 'CIM unavailable' }
            Mock -CommandName Test-Path -ModuleName MediaProcessing -MockWith { $false }

            $manifest = @{
                onnxPackages = @{
                    tiers = @{
                        cpu = @{
                            sha256ManagedDll = 'aabbccdd'
                            sha256NativeDll  = 'eeff0011'
                        }
                    }
                }
            }
            Test-OnnxLibCurrent -Manifest $manifest | Should -Be $false
        }
    }
}

# endregion ── local.onnx-lib-current.tests.ps1 ──

# region ── local.onnx-lib-update-job.tests.ps1 ──

Describe 'local.helpers.system.onnx-lib-update-job' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        Import-Module (Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1') -DisableNameChecking -Force
        $script:TestsTempRoot = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Invoke-OnnxLibUpdateJob returns a job object' {
        InModuleScope MediaProcessing -Parameters @{ LibDir = $script:TestsTempRoot } {
            $tier = 'cpu'
            $tierEntry = @{
                packages = @(
                    @{
                        id          = 'Microsoft.ML.OnnxRuntime.Managed'
                        version     = '1.26.0'
                        downloadUrl = 'https://example.invalid/fake.nupkg'
                        sha256      = 'deadbeef'
                        extractFiles = @()
                    }
                )
            }
            $job = Invoke-OnnxLibUpdateJob -Tier $tier -TierEntry $tierEntry -LibDir $LibDir
            $job | Should -Not -BeNullOrEmpty
            Stop-Job  -Job $job -ErrorAction SilentlyContinue
            Remove-Job -Job $job -ErrorAction SilentlyContinue
        }
    }

    It 'Invoke-OnnxLibUpdateJob returns failure result when download URL is unreachable' {
        InModuleScope MediaProcessing -Parameters @{ LibDir = $script:TestsTempRoot } {
            $tier = 'cpu'
            $tierEntry = @{
                packages = @(
                    @{
                        id          = 'Microsoft.ML.OnnxRuntime.Managed'
                        version     = '1.26.0'
                        downloadUrl = 'https://example.invalid/fake.nupkg'
                        sha256      = 'deadbeef'
                        extractFiles = @()
                    }
                )
            }
            $job    = Invoke-OnnxLibUpdateJob -Tier $tier -TierEntry $tierEntry -LibDir $LibDir
            $result = Wait-Job -Job $job -Timeout 30 | Receive-Job
            Remove-Job -Job $job -ErrorAction SilentlyContinue
            $result.Success | Should -Be $false
            $result.Error   | Should -Not -BeNullOrEmpty
        }
    }

    It 'Invoke-OnnxLibUpdateJob returns failure when manifest packages key is missing' {
        InModuleScope MediaProcessing -Parameters @{ LibDir = $script:TestsTempRoot } {
            $tierEntry = @{}
            $job    = Invoke-OnnxLibUpdateJob -Tier 'cpu' -TierEntry $tierEntry -LibDir $LibDir
            $result = Wait-Job -Job $job -Timeout 15 | Receive-Job
            Remove-Job -Job $job -ErrorAction SilentlyContinue
            $result.Success | Should -Be $false
        }
    }
}

# endregion ── local.onnx-lib-update-job.tests.ps1 ──

