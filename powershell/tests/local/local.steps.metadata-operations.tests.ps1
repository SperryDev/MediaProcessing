. "$PSScriptRoot/..\helpers\TestTimeout.ps1"
Set-PerTestTimeout -Seconds 30

$script:TestsTempRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\temp'))
if (-not (Test-Path -LiteralPath $script:TestsTempRoot)) {
    New-Item -Path $script:TestsTempRoot -ItemType Directory -Force | Out-Null
}
$__modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
Import-Module (Resolve-Path -LiteralPath $__modulePath).Path -Force
. "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

# region ── local.metadata-schema.tests.ps1 ──

InModuleScope MediaProcessing {
    Describe 'local.helpers.core.metadata-schema' {
    Initialize-PesterTestHeader
        BeforeAll {
            try {
            $script:Schema = Get-MetadataFieldSchema
                    }
            catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
}
        BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } }
        AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } }

        Context 'correctExifDate — YYYY-first formats' {
            It 'corrects ISO 8601 with T separator: <Val>' -ForEach @(
                @{ Val = '2024-01-15T14:30:00'; Expected = '2024:01:15 14:30:00' }
                @{ Val = '2024-01-15T14:30:00Z'; Expected = '2024:01:15 14:30:00' }
                @{ Val = '2024-01-15T14:30:00+05:30'; Expected = '2024:01:15 14:30:00' }
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be $Expected
            }

            It 'corrects dash-separated YYYY-first with space: <Val>' -ForEach @(
                @{ Val = '2024-01-15 14:30:00'; Expected = '2024:01:15 14:30:00' }
                @{ Val = '2020-10-07 01:48:19'; Expected = '2020:10:07 01:48:19' }
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be $Expected
            }

            It 'corrects slash-separated YYYY-first: <Val>' -ForEach @(
                @{ Val = '2024/01/15 14:30:00'; Expected = '2024:01:15 14:30:00' }
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be $Expected
            }
        }

        Context 'correctExifDate — US locale MM/DD/YYYY (Snapchat MOV atoms)' {
            It 'corrects MM/DD/YYYY HH:MM:SS: <Val>' -ForEach @(
                @{ Val = '06/25/2021 02:15:07'; Expected = '2021:06:25 02:15:07' }
                @{ Val = '08/11/2024 04:43:14'; Expected = '2024:08:11 04:43:14' }
                @{ Val = '09/05/2021 17:34:07'; Expected = '2021:09:05 17:34:07' }
                @{ Val = '12/31/2023 23:59:59'; Expected = '2023:12:31 23:59:59' }
                @{ Val = '01/01/2000 00:00:01'; Expected = '2000:01:01 00:00:01' }
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Correctable | Should -Be $true -Because "'$Val' should be auto-correctable to EXIF format"
                $result.CorrectedValue | Should -Be $Expected
            }

            It 'applies to ModifyDate as well' {
                $result = Test-MetadataFieldCompliance -FieldName 'ModifyDate' -Value '06/25/2021 02:15:07' -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be '2021:06:25 02:15:07'
            }

            It 'applies to DateTimeOriginal as well' {
                $result = Test-MetadataFieldCompliance -FieldName 'DateTimeOriginal' -Value '08/06/2021 11:45:43' -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be '2021:08:06 11:45:43'
            }

            It 'applies to MediaCreateDate as well' {
                $result = Test-MetadataFieldCompliance -FieldName 'MediaCreateDate' -Value '09/20/2021 15:17:00' -Schema $script:Schema
                $result.Correctable | Should -Be $true
                $result.CorrectedValue | Should -Be '2021:09:20 15:17:00'
            }
        }

        Context 'correctExifDate — already valid values pass through' {
            It 'valid EXIF date is compliant and not corrected: <Val>' -ForEach @(
                @{ Val = '2024:01:15 14:30:00' }
                @{ Val = '2021:06:25 02:15:07' }
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Valid | Should -Be $true
            }
        }

        Context 'correctExifDate — uncorrectable values' {
            It 'returns Correctable=false for unrecognised formats: <Val>' -ForEach @(
                @{ Val = 'not a date' }
                @{ Val = '25-06-2021 02:15:07' }   # DD-MM-YYYY — ambiguous, not handled
            ) {
                $result = Test-MetadataFieldCompliance -FieldName 'CreateDate' -Value $Val -Schema $script:Schema
                $result.Valid | Should -Be $false
                $result.Correctable | Should -Be $false
            }
        }
    }
} # end InModuleScope

# endregion ── local.metadata-schema.tests.ps1 ──

# region ── local.pending-meta-and-naming.tests.ps1 ──

BeforeAll {
    try {
    $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\CommonFunctions.ps1'))
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\MetadataStore.ps1'))
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\MetadataWriter.ps1'))
    . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\system\MediaUpgrade.ps1'))
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
# Set-PendingMeta / Get-PendingMeta / Clear-PendingMeta
# ---------------------------------------------------------------------------

Describe 'Set-PendingMeta' {
    Initialize-PesterTestHeader

    It 'Adds fields to a fresh record' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ DateTimeOriginal = '2024:01:15 12:00:00' })
        $rec.pendingMeta['DateTimeOriginal'] | Should -Be '2024:01:15 12:00:00'
    }

    It 'Merges additional fields into existing pendingMeta' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ A = '1' })
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ B = '2' })
        $rec.pendingMeta['A'] | Should -Be '1'
        $rec.pendingMeta['B'] | Should -Be '2'
    }

    It 'Appends keywords without duplicates' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -AppendKeywords @('vacation', 'beach')
        Set-PendingMeta -Record $rec -AppendKeywords @('beach', 'sunset')
        $rec.pendingKeywords | Should -Contain 'vacation'
        $rec.pendingKeywords | Should -Contain 'sunset'
        @($rec.pendingKeywords | Where-Object { $_ -eq 'beach' }).Count | Should -Be 1
    }

    It 'Stamps metascheduled step token' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ A = '1' })
        ($rec.steps -split ',') | Should -Contain 'metascheduled'
    }

    It 'Does not duplicate metascheduled token on repeated calls' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ A = '1' })
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ B = '2' })
        @($rec.steps -split ',' | Where-Object { $_ -eq 'metascheduled' }).Count | Should -Be 1
    }

    It 'Converts PSCustomObject pendingMeta (from JSON deserialization) to OrderedDictionary' {
        $rec = [PSCustomObject]@{ pendingMeta = [PSCustomObject]@{ ExistingTag = 'old' } }
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ NewTag = 'new' })
        $rec.pendingMeta | Should -BeOfType [System.Collections.IDictionary]
        $rec.pendingMeta['ExistingTag'] | Should -Be 'old'
        $rec.pendingMeta['NewTag'] | Should -Be 'new'
    }

    It 'Appends people into pendingPeopleInImage without duplicates' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -AppendPeopleInImage @('Alice', 'Bob')
        Set-PendingMeta -Record $rec -AppendPeopleInImage @('Bob', 'Carol')
        $rec.pendingPeopleInImage | Should -Contain 'Alice'
        $rec.pendingPeopleInImage | Should -Contain 'Carol'
        @($rec.pendingPeopleInImage | Where-Object { $_ -eq 'Bob' }).Count | Should -Be 1
    }
}

Describe 'Get-PendingMeta' {
    Initialize-PesterTestHeader

    It 'Returns empty OrderedDictionary when no pendingMeta exists' {
        $rec = [PSCustomObject]@{}
        $result = Get-PendingMeta -Record $rec
        $result | Should -BeOfType [System.Collections.Specialized.OrderedDictionary]
        $result.Count | Should -Be 0
    }

    It 'Returns a copy of pendingMeta without mutating the record' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ Tag = 'value' })
        $copy = Get-PendingMeta -Record $rec
        $copy['Tag'] | Should -Be 'value'
        # Mutating the copy does not affect the record
        $copy['Tag'] = 'changed'
        $rec.pendingMeta['Tag'] | Should -Be 'value'
    }
}

Describe 'Clear-PendingMeta' {
    Initialize-PesterTestHeader

    It 'Promotes pendingMeta to updatedMeta' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ DateTimeOriginal = '2024:01:15 12:00:00' })
        Clear-PendingMeta -Record $rec
        $rec.updatedMeta['DateTimeOriginal'] | Should -Be '2024:01:15 12:00:00'
    }

    It 'Promotes pendingKeywords into updatedMeta._keywords' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -AppendKeywords @('vacation')
        Clear-PendingMeta -Record $rec
        $rec.updatedMeta['_keywords'] | Should -Contain 'vacation'
    }

    It 'Zeros the pending queues after flush' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ Tag = 'v' }) -AppendKeywords @('kw')
        Clear-PendingMeta -Record $rec
        $rec.pendingMeta | Should -BeNullOrEmpty
        $rec.pendingKeywords | Should -BeNullOrEmpty
    }

    It 'Replaces metascheduled with metawritten in steps' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ Tag = 'v' })
        Clear-PendingMeta -Record $rec
        ($rec.steps -split ',') | Should -Contain 'metawritten'
        ($rec.steps -split ',') | Should -Not -Contain 'metascheduled'
    }

    It 'Merges into existing updatedMeta without overwriting prior keys' {
        $rec = [PSCustomObject]@{ updatedMeta = [ordered]@{ ExistingTag = 'prior' } }
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ NewTag = 'new' })
        Clear-PendingMeta -Record $rec
        $rec.updatedMeta['ExistingTag'] | Should -Be 'prior'
        $rec.updatedMeta['NewTag'] | Should -Be 'new'
    }

    It 'Deduplicates keywords when merging with pre-existing _keywords in updatedMeta' {
        $rec = [PSCustomObject]@{ updatedMeta = [ordered]@{ '_keywords' = @('vacation') } }
        Set-PendingMeta -Record $rec -AppendKeywords @('vacation', 'beach')
        Clear-PendingMeta -Record $rec
        @($rec.updatedMeta['_keywords'] | Where-Object { $_ -eq 'vacation' }).Count | Should -Be 1
        $rec.updatedMeta['_keywords'] | Should -Contain 'beach'
    }
}

# ---------------------------------------------------------------------------
# Test-CapCutExport
# ---------------------------------------------------------------------------

Describe 'Test-CapCutExport' {
    Initialize-PesterTestHeader

    It 'Returns true for string containing TEEditor' {
        Test-CapCutExport -Software 'TEEditor=1.0' | Should -BeTrue
    }

    It 'Returns true for string containing publicMode' {
        Test-CapCutExport -Software '{"publicMode":true}' | Should -BeTrue
    }

    It 'Returns true for PSCustomObject with TEEditor property' {
        $sw = [PSCustomObject]@{ TEEditor = '1.0'; version = '12' }
        Test-CapCutExport -Software $sw | Should -BeTrue
    }

    It 'Returns true for PSCustomObject with publicMode property' {
        $sw = [PSCustomObject]@{ publicMode = $true }
        Test-CapCutExport -Software $sw | Should -BeTrue
    }

    It 'Returns false for null' {
        Test-CapCutExport -Software $null | Should -BeFalse
    }

    It 'Returns false for unrelated string' {
        Test-CapCutExport -Software 'Adobe Photoshop' | Should -BeFalse
    }

    It 'Returns false for PSCustomObject with neither TEEditor nor publicMode' {
        $sw = [PSCustomObject]@{ version = '1.0' }
        Test-CapCutExport -Software $sw | Should -BeFalse
    }
}

# ---------------------------------------------------------------------------
# Get-MediaFilePrefix
# ---------------------------------------------------------------------------

Describe 'Get-MediaFilePrefix' {
    Initialize-PesterTestHeader

    Context 'Image prefixes' {
        It 'Returns RAW for .dng regardless of source' {
            Get-MediaFilePrefix -FileType image -Extension '.dng' -Source 'Apple' | Should -Be 'RAW'
        }

        It 'Returns WEBP for .webp' {
            Get-MediaFilePrefix -FileType image -Extension '.webp' | Should -Be 'WEBP'
        }

        It 'Returns SNAP_WEBP for Snapchat .webp images' {
            Get-MediaFilePrefix -FileType image -Extension '.webp' -Source 'Snapchat' | Should -Be 'SNAP_WEBP'
        }

        It 'Returns SNAP_CHAT_WEBP for SnapchatChat .webp images' {
            Get-MediaFilePrefix -FileType image -Extension '.webp' -Source 'SnapchatChat' | Should -Be 'SNAP_CHAT_WEBP'
        }

        It 'Returns SNAP_CHAT_WEBP_UNK for SnapchatChatUnknown .webp images' {
            Get-MediaFilePrefix -FileType image -Extension '.webp' -Source 'SnapchatChatUnknown' | Should -Be 'SNAP_CHAT_WEBP_UNK'
        }

        It 'Returns SNAP_IMG for Snapchat images' {
            Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source 'Snapchat' | Should -Be 'SNAP_IMG'
        }

        It 'Returns INSTA_IMG for Instagram images' {
            Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source 'Instagram' | Should -Be 'INSTA_IMG'
        }

        It 'Returns CAM_IMG for Apple images' {
            Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source 'Apple' | Should -Be 'CAM_IMG'
        }

        It 'Returns CAM_IMG for unknown source when Make is set' {
            Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source '' -Make 'Samsung' | Should -Be 'CAM_IMG'
        }

        It 'Returns IMG for unknown source with no Make' {
            Get-MediaFilePrefix -FileType image -Extension '.jpg' -Source '' -Make '' | Should -Be 'IMG'
        }
    }

    Context 'Video prefixes' {
        It 'Returns SNAP_VID for Snapchat videos' {
            Get-MediaFilePrefix -FileType video -Source 'Snapchat' | Should -Be 'SNAP_VID'
        }

        It 'Returns CAM_VID for Apple videos' {
            Get-MediaFilePrefix -FileType video -Source 'Apple' | Should -Be 'CAM_VID'
        }

        It 'Returns TIKTOK for CapCut videos via Source' {
            Get-MediaFilePrefix -FileType video -Source 'CapCut' | Should -Be 'TIKTOK'
        }

        It 'Returns TIKTOK for CapCut videos via Software fallback (no Source match)' {
            $sw = [PSCustomObject]@{ TEEditor = '1.0' }
            Get-MediaFilePrefix -FileType video -Source '' -Software $sw | Should -Be 'TIKTOK'
        }

        It 'Returns VID for unknown source with no CapCut Software' {
            Get-MediaFilePrefix -FileType video -Source '' | Should -Be 'VID'
        }
    }
}

# ---------------------------------------------------------------------------
# New-MediaFileName
# ---------------------------------------------------------------------------

Describe 'New-MediaFileName' {
    Initialize-PesterTestHeader

    It 'Produces PREFIX_DATE_SEQ format' {
        New-MediaFileName -Prefix 'SNAP_IMG' -DateString '2024-01-15' -Sequence 1 | Should -Be 'SNAP_IMG_2024-01-15_001'
    }

    It 'Zero-pads sequence to 3 digits by default' {
        New-MediaFileName -Prefix 'IMG' -DateString '2024-06-01' -Sequence 42 | Should -Be 'IMG_2024-06-01_042'
    }

    It 'Respects custom SeqDigits' {
        New-MediaFileName -Prefix 'VID' -DateString '2023-12-31' -Sequence 5 -SeqDigits 4 | Should -Be 'VID_2023-12-31_0005'
    }

    It 'Handles sequence >= 1000 without truncation' {
        New-MediaFileName -Prefix 'IMG' -DateString '2024-01-01' -Sequence 1234 | Should -Be 'IMG_2024-01-01_1234'
    }
}

# ---------------------------------------------------------------------------
# Write-PendingMeta
# ---------------------------------------------------------------------------

Describe 'Write-PendingMeta' {
    Initialize-PesterTestHeader

    It 'Returns zero counts immediately when no records have pending meta' {
        $recs = @(
            [PSCustomObject]@{ id = '1'; resolvedPath = 'fake/a.jpg' },
            [PSCustomObject]@{ id = '2'; resolvedPath = 'fake/b.jpg' }
        )
        $result = Write-PendingMeta -Records $recs
        $result.Written | Should -Be 0
        $result.Errors | Should -Be 0
        $result.ErrorDetails | Should -BeNullOrEmpty
    }

    It 'Returns the correct result shape (Written, Errors, ErrorDetails)' {
        $rec = [PSCustomObject]@{ resolvedPath = 'fake/a.jpg' }
        $result = Write-PendingMeta -Records @($rec)
        $result.PSObject.Properties.Name | Should -Contain 'Written'
        $result.PSObject.Properties.Name | Should -Contain 'Errors'
        $result.PSObject.Properties.Name | Should -Contain 'ErrorDetails'
    }

    It 'Uses file-based writes for multiline pending values' {
        $tmp = Join-Path $env:TEMP "wpm_multiline_$PID"
        New-Item -ItemType Directory -Path $tmp | Out-Null
        try {
            $file = Join-Path $tmp 'test.jpg'
            New-Item -ItemType File -Path $file -Force | Out-Null
            $rec = [PSCustomObject]@{ resolvedPath = $file; originalFileName = 'test.jpg'; updatedMeta = $null; steps = '' }
            Set-PendingMeta -Record $rec -Fields ([ordered]@{
                'XMP:Description' = "Line1`nLine2"
                'AllDates'         = '2024:01:01 10:00:00'
            })

            $script:_pendingArgContent = $null
            function Invoke-ExifTool {
                if ($args.Count -ge 2 -and $args[0] -eq '-@' -and (Test-Path -LiteralPath $args[1])) {
                    $script:_pendingArgContent = Get-Content -LiteralPath $args[1] -Raw
                    $global:LASTEXITCODE = 0
                }
            }

            $result = Write-PendingMeta -Records @($rec)
            $result.Errors | Should -Be 0
            $script:_pendingArgContent | Should -Match '-XMP:Description<='
            $script:_pendingArgContent | Should -Match '-AllDates='
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# ---------------------------------------------------------------------------
# Invoke-MediaConvert
# ---------------------------------------------------------------------------

Describe 'Invoke-MediaConvert' {
    Initialize-PesterTestHeader

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        # Invoke-MediaConvert calls Invoke-FFmpegWithFallback which lives inside the
        # module scope.  Since MediaUpgrade.ps1 is dot-sourced directly, mock the
        # wrapper so the test can exercise the result-shape contract.
        function Invoke-FFmpegWithFallback {
            [PSCustomObject]@{ Success = $false; ExitCode = 1; Strategy = 'direct'; Recovered = $false; Error = 'mock failure' }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    It 'Returns Success=false and the correct result shape when ffmpeg fails' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ creation_time = '2024-01-01T00:00:00Z' })
        $tmpIn = Join-Path $env:TEMP "mediaconvert_in_$PID.mov"
        $tmpOut = Join-Path $env:TEMP "mediaconvert_out_$PID.mp4"
        $result = Invoke-MediaConvert -Record $rec -InputPath $tmpIn -OutputPath $tmpOut
        $result.Success | Should -BeFalse
        $result.PSObject.Properties.Name | Should -Contain 'ExitCode'
        $result.PSObject.Properties.Name | Should -Contain 'Strategy'
        $result.PSObject.Properties.Name | Should -Contain 'Recovered'
        $result.PSObject.Properties.Name | Should -Contain 'Error'
    }

    It 'Separates ffmpeg-native tag (creation_time) from exiftool-only tag (DateTimeOriginal)' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{
                creation_time    = '2024-01-01T00:00:00Z'
                DateTimeOriginal = '2024:01:01 00:00:00'
            })
        $tmpIn = Join-Path $env:TEMP "mc_part_in_$PID.mov"
        $tmpOut = Join-Path $env:TEMP "mc_part_out_$PID.mp4"
        New-Item -Path $tmpIn -ItemType File -Force | Out-Null
        $script:_mcArgContent = $null
        Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Strategy = 'direct'; Recovered = $false; Error = $null }
        }
        function Invoke-ExifTool {
            # args[0] = '-@', args[1] = argfile path
            if ($args.Count -ge 2 -and $args[0] -eq '-@' -and (Test-Path -LiteralPath $args[1])) {
                $script:_mcArgContent = Get-Content -LiteralPath $args[1] -Raw
            }
        }
        try {
            Invoke-MediaConvert -Record $rec -InputPath $tmpIn -OutputPath $tmpOut | Out-Null
            $script:_mcArgContent | Should -Match '-DateTimeOriginal='
            $script:_mcArgContent | Should -Not -Match '-creation_time='
        }
        finally {
            Remove-Item -LiteralPath $tmpIn -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Returns Success=true and clears pending meta when ffmpeg succeeds' {
        $rec = [PSCustomObject]@{}
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ DateTimeOriginal = '2024:01:01 00:00:00' })
        $tmpIn = Join-Path $env:TEMP "mc_succ_in_$PID.mov"
        $tmpOut = Join-Path $env:TEMP "mc_succ_out_$PID.mp4"
        New-Item -Path $tmpIn -ItemType File -Force | Out-Null
        Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Strategy = 'direct'; Recovered = $false; Error = $null }
        }
        function Invoke-ExifTool { }
        try {
            $result = Invoke-MediaConvert -Record $rec -InputPath $tmpIn -OutputPath $tmpOut
            $result.Success | Should -BeTrue
            (Get-PendingMeta -Record $rec).Count | Should -Be 0
        }
        finally {
            Remove-Item -LiteralPath $tmpIn -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Writes pendingKeywords with += syntax into the exiftool argfile' {
        $rec = [PSCustomObject]@{ pendingKeywords = [System.Collections.ArrayList]@('vacation', 'summer') }
        Set-PendingMeta -Record $rec -Fields ([ordered]@{ DateTimeOriginal = '2024:01:01 00:00:00' })
        $tmpIn = Join-Path $env:TEMP "mc_kw_in_$PID.mov"
        $tmpOut = Join-Path $env:TEMP "mc_kw_out_$PID.mp4"
        New-Item -Path $tmpIn -ItemType File -Force | Out-Null
        $script:_mcKwContent = $null
        Mock -CommandName Invoke-FFmpegWithFallback -MockWith {
            [PSCustomObject]@{ Success = $true; ExitCode = 0; Strategy = 'direct'; Recovered = $false; Error = $null }
        }
        function Invoke-ExifTool {
            if ($args.Count -ge 2 -and $args[0] -eq '-@' -and (Test-Path -LiteralPath $args[1])) {
                $script:_mcKwContent = Get-Content -LiteralPath $args[1] -Raw
            }
        }
        try {
            Invoke-MediaConvert -Record $rec -InputPath $tmpIn -OutputPath $tmpOut | Out-Null
            $script:_mcKwContent | Should -Match 'IPTC:Keywords\+='
            $script:_mcKwContent | Should -Match 'XMP:Subject\+='
        }
        finally {
            Remove-Item -LiteralPath $tmpIn -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath $tmpOut -Force -ErrorAction SilentlyContinue
        }
    }
}

# ---------------------------------------------------------------------------
# Invoke-ImageConvert
# ---------------------------------------------------------------------------

Describe 'Invoke-ImageConvert' {
    Initialize-PesterTestHeader

    It 'Returns Success=false when the output file is not produced by the converter' {
        $tmp = [System.IO.Path]::Combine($env:TEMP, "imgconv_test_$PID")
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'source.jpg'
            $outPath = Join-Path $tmp 'output.jpg'
            # Minimal stub input so the converter doesn't crash out of the module
            [System.IO.File]::WriteAllBytes($inPath, (New-Object byte[] 10))
            # Output must not exist — regardless of exit code, missing output → Success=false
            if (Test-Path -LiteralPath $outPath) { Remove-Item -LiteralPath $outPath -Force }
            $rec = [PSCustomObject]@{}
            $result = Invoke-ImageConvert -Record $rec -InputPath $inPath -OutputPath $outPath -ConvertArgs @('-invalid_flag_for_test')
            $result.Success | Should -BeFalse
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'Returns Success=true, writes exiftool argfile, and clears pending meta when converter succeeds' {
        $tmp = [System.IO.Path]::Combine($env:TEMP, "imgconv_succ_$PID")
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'src.heic'
            $outPath = Join-Path $tmp 'out.jpg'
            New-Item -Path $inPath -ItemType File -Force | Out-Null
            # Pre-create output so Test-Path passes even though the real converter is mocked
            New-Item -Path $outPath -ItemType File -Force | Out-Null

            $rec = [PSCustomObject]@{}
            Set-PendingMeta -Record $rec -Fields ([ordered]@{ DateTimeOriginal = '2024:06:01 10:00:00' })

            # Mock both possible converters — Pester mock functions are PS functions and do not
            # update $LASTEXITCODE. Pre-seed it via a real native call before the mock intercepts.
            Mock -CommandName magick -MockWith {}
            Mock -CommandName ffmpeg -MockWith {}
            $script:_icArgContent = $null
            function Invoke-ExifTool {
                if ($args.Count -ge 2 -and $args[0] -eq '-@' -and (Test-Path -LiteralPath $args[1])) {
                    $script:_icArgContent = Get-Content -LiteralPath $args[1] -Raw
                }
            }

            # Ensure $LASTEXITCODE=0 via a native call before the mocked converter runs
            $null = & cmd.exe /c exit 0
            $result = Invoke-ImageConvert -Record $rec -InputPath $inPath -OutputPath $outPath
            $result.Success | Should -BeTrue
            $script:_icArgContent | Should -Match '-DateTimeOriginal='
            (Get-PendingMeta -Record $rec).Count | Should -Be 0
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Does not call exiftool when there is no pending metadata or keywords' {
        $tmp = [System.IO.Path]::Combine($env:TEMP, "imgconv_nopend_$PID")
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'src.jpg'
            $outPath = Join-Path $tmp 'out.jpg'
            New-Item -Path $inPath -ItemType File -Force | Out-Null
            New-Item -Path $outPath -ItemType File -Force | Out-Null

            $rec = [PSCustomObject]@{}  # no pending meta, no keywords

            Mock -CommandName magick -MockWith {}
            Mock -CommandName ffmpeg -MockWith {}
            $script:_icExifCalls = 0
            function Invoke-ExifTool { $script:_icExifCalls++ }

            $null = & cmd.exe /c exit 0
            $result = Invoke-ImageConvert -Record $rec -InputPath $inPath -OutputPath $outPath
            $result.Success | Should -BeTrue
            $script:_icExifCalls | Should -Be 0
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Writes pendingKeywords with += syntax into the exiftool argfile' {
        $tmp = [System.IO.Path]::Combine($env:TEMP, "imgconv_kw_$PID")
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $inPath = Join-Path $tmp 'src.jpg'
            $outPath = Join-Path $tmp 'out.jpg'
            New-Item -Path $inPath -ItemType File -Force | Out-Null
            New-Item -Path $outPath -ItemType File -Force | Out-Null

            $rec = [PSCustomObject]@{ pendingKeywords = [System.Collections.ArrayList]@('trip', 'family') }

            Mock -CommandName magick -MockWith {}
            Mock -CommandName ffmpeg -MockWith {}
            $script:_icKwContent = $null
            function Invoke-ExifTool {
                if ($args.Count -ge 2 -and $args[0] -eq '-@' -and (Test-Path -LiteralPath $args[1])) {
                    $script:_icKwContent = Get-Content -LiteralPath $args[1] -Raw
                }
            }

            $null = & cmd.exe /c exit 0
            Invoke-ImageConvert -Record $rec -InputPath $inPath -OutputPath $outPath | Out-Null
            $script:_icKwContent | Should -Match 'IPTC:Keywords\+='
            $script:_icKwContent | Should -Match 'XMP:Subject\+='
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# endregion ── local.pending-meta-and-naming.tests.ps1 ──

# region ── local.write-mediametadata.tests.ps1 ──

Describe 'local.steps.write-media-metadata.batch-workflow' {
    Initialize-PesterTestHeader
    BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } else { $script:__TestStart = Get-Date } }
    AfterEach { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } else { $start = $script:__TestStart -as [datetime]; if ($null -ne $start -and (New-TimeSpan -Start $start -End (Get-Date)).TotalSeconds -gt 30) { throw 'Test exceeded 30s timeout' } } }

    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking

        $script:ExifToolAvailable = [bool](Get-Command exiftool -ErrorAction SilentlyContinue)
        # Use a real JPEG (not a stub) so exiftool can write metadata to it.
        $script:SourceJpeg = Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\tests\test-data\media\SNAP_2021-09-22_b~EiQSFVBvQ3pNRng4ZGE0U0xLTGtTakpKaRoAGgAyAQFIAlAEYAE.jpg') -ErrorAction SilentlyContinue

        # Suppress the auto-init file sink so Write-ProcessingLog never creates a log file
        # in the current working directory (repo root) during test runs.
        Initialize-ProcessingLogging -BatchJsonPath $null -BasePath $env:TEMP `
            -Logging ([PSCustomObject]@{ fileEnabled = $false; consoleLevel = 'Info' }) | Out-Null

        # Helper: build a batch JSON on disk and return its path.
        # $files is an array of hashtables: @{ FileName; metaDate; steps; corrupt; duplicate }
        function script:New-WmmBatch {
            param(
                [string]$Dir,
                [hashtable[]]$Files = @()
            )
            $folderFiles = [System.Collections.ArrayList]::new()
            foreach ($f in $Files) {
                $filePath = Join-Path $Dir $f.FileName
                if (-not (Test-Path -LiteralPath $filePath)) {
                    Set-Content -Path $filePath -Value 'stub' -NoNewline
                }
                $rec = [PSCustomObject]@{
                    id               = [guid]::NewGuid().ToString()
                    originalFileName = $f.FileName
                    resolvedPath     = (Resolve-Path -LiteralPath $filePath).Path
                    fileType         = 'image'
                    fileSizeInKb     = 0
                    metaDate         = if ($f.ContainsKey('metaDate')) { $f.metaDate }      else { '2024:01:15 10:00:00' }
                    corrupt          = if ($f.ContainsKey('corrupt')) { [bool]$f.corrupt }   else { $false }
                    duplicate        = if ($f.ContainsKey('duplicate')) { [bool]$f.duplicate } else { $false }
                    steps            = if ($f.ContainsKey('steps')) { $f.steps }           else { '' }
                    originalMeta     = if ($f.ContainsKey('originalMeta')) { $f.originalMeta }    else { $null }
                    updatedMeta      = if ($f.ContainsKey('updatedMeta')) { $f.updatedMeta }     else { $null }
                    pendingMeta      = if ($f.ContainsKey('pendingMeta')) { $f.pendingMeta }     else { $null }
                }
                [void]$folderFiles.Add($rec)
            }
            $batch = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                logging       = [PSCustomObject]@{ consoleLevel = 'Info'; fileLevel = 'Error'; fileEnabled = $false; filePath = $null }
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = $folderFiles.Count
                        files          = $folderFiles.ToArray()
                    })
            }
            $batchPath = Join-Path $Dir "MediaProcessing-Batch_$([guid]::NewGuid().ToString('N').Substring(0,8)).json"
            $batch | ConvertTo-Json -Depth 10 | Out-File -FilePath $batchPath -Encoding UTF8 -Force
            return $batchPath
        }

        # Helper: create a temp directory, run a script block, clean up.
        function script:Invoke-WithTempDir {
            param([scriptblock]$Test)
            $tmp = Join-Path $env:TEMP "wmm_test_${PID}_$([System.IO.Path]::GetRandomFileName())"
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try { & $Test $tmp }
            finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    # -------------------------------------------------------------------------
    Context 'Parameter validation' {

        It 'Throws when Path does not exist' {
            { Write-MediaMetadata -Path 'C:\___nonexistent___\wmm_test' } | Should -Throw
        }

        It 'Throws when BatchJsonPath does not exist' {
            $fakeBatch = Join-Path $env:TEMP "wmm_missing_batch_$PID.json"
            { Write-MediaMetadata -Path $env:TEMP -BatchJsonPath $fakeBatch } | Should -Throw
        }
    }

    # -------------------------------------------------------------------------
    Context 'Idempotency — records already written are skipped' {

        It 'Skips files that already carry the metawritten step token' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'already.jpg'; metaDate = '2024:01:15 10:00:00'; steps = 'metawritten' }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Skipped | Should -Be 1
                $result.Written | Should -Be 0
            }
        }

        It 'Returns zeroed Written count when all records are skipped' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'a.jpg'; steps = 'metawritten' }
                    @{ FileName = 'b.jpg'; steps = 'metawritten' }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
            }
        }
    }

    # -------------------------------------------------------------------------
    Context 'Corrupt and duplicate record skipping' {

        It 'Skips corrupt records' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'corrupt.jpg'; corrupt = $true }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                # corrupt records are excluded from TotalFiles count
                $result.TotalFiles | Should -Be 0
            }
        }

        It 'Skips duplicate records' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'dup.jpg'; duplicate = $true }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                $result.TotalFiles | Should -Be 0
            }
        }
    }

    # -------------------------------------------------------------------------
    Context 'Invalid or absent metaDate' {

        It 'Skips records with a null or empty metaDate' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'nodate.jpg'; metaDate = '' }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                $result.Skipped | Should -Be 1
            }
        }

        It 'Skips records with a sentinel 0000 metaDate' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @(
                    @{ FileName = 'zero.jpg'; metaDate = '0000:00:00 00:00:00' }
                )
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.Written | Should -Be 0
                $result.Skipped | Should -Be 1
            }
        }
    }

    # -------------------------------------------------------------------------
    Context 'Return object shape' {

        It 'Result includes TotalFiles, Written, Skipped, Errors, and BatchJsonPath' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @()
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                $result.PSObject.Properties.Name | Should -Contain 'TotalFiles'
                $result.PSObject.Properties.Name | Should -Contain 'Written'
                $result.PSObject.Properties.Name | Should -Contain 'Skipped'
                $result.PSObject.Properties.Name | Should -Contain 'Errors'
                $result.PSObject.Properties.Name | Should -Contain 'BatchJsonPath'
            }
        }

        It 'BatchJsonPath in result is an absolute path' {
            script:Invoke-WithTempDir {
                param($tmp)
                $batchPath = script:New-WmmBatch -Dir $tmp -Files @()
                $result = Write-MediaMetadata -Path $tmp -BatchJsonPath $batchPath
                [System.IO.Path]::IsPathRooted($result.BatchJsonPath) | Should -BeTrue
            }
        }
    }

}

# endregion ── local.write-mediametadata.tests.ps1 ──

# region ── local.sidecar-generation.tests.ps1 ──

Describe 'local.helpers.core.sidecar-generation' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module -Name MediaProcessing -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    Context 'Write-JsonSidecars' {
        It 'Writes a <filename>.json sidecar alongside the media file' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        metaDate     = '2023:06:15 14:30:00'
                        originalMeta = [PSCustomObject]@{}
                    }
                    Write-JsonSidecars -Records @($rec)
                    $sidecarPath = Join-Path $tmp 'photo.jpg.json'
                    Test-Path -LiteralPath $sidecarPath | Should -BeTrue
                    $doc = Get-Content -LiteralPath $sidecarPath -Raw | ConvertFrom-Json
                    $doc.title | Should -Be 'photo.jpg'
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Writes photoTakenTime block when metaDate is valid' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        metaDate     = '2023:06:15 14:30:00'
                        originalMeta = [PSCustomObject]@{}
                    }
                    Write-JsonSidecars -Records @($rec)
                    $doc = Get-Content -LiteralPath (Join-Path $tmp 'photo.jpg.json') -Raw | ConvertFrom-Json
                    $doc.photoTakenTime | Should -Not -BeNullOrEmpty
                    $doc.photoTakenTime.timestamp | Should -Not -BeNullOrEmpty
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Omits photoTakenTime when metaDate is absent' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        originalMeta = [PSCustomObject]@{}
                    }
                    Write-JsonSidecars -Records @($rec)
                    $doc = Get-Content -LiteralPath (Join-Path $tmp 'photo.jpg.json') -Raw | ConvertFrom-Json
                    $doc.PSObject.Properties.Name | Should -Not -Contain 'photoTakenTime'
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Writes geoData when GPS fields are in updatedMeta' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        metaDate     = '2023:06:15 14:30:00'
                        updatedMeta  = [PSCustomObject]@{
                            GPSLatitude     = 51.5074
                            GPSLongitude    = 0.1278
                            GPSLatitudeRef  = 'N'
                            GPSLongitudeRef = 'E'
                        }
                    }
                    Write-JsonSidecars -Records @($rec)
                    $doc = Get-Content -LiteralPath (Join-Path $tmp 'photo.jpg.json') -Raw | ConvertFrom-Json
                    $doc.geoData | Should -Not -BeNullOrEmpty
                    $doc.geoData.latitude | Should -Be 51.5074
                    $doc.geoData.longitude | Should -Be 0.1278
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Applies West ref to negate longitude in geoData' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        updatedMeta  = [PSCustomObject]@{
                            GPSLatitude     = 40.7128
                            GPSLongitude    = 74.006
                            GPSLatitudeRef  = 'N'
                            GPSLongitudeRef = 'W'
                        }
                    }
                    Write-JsonSidecars -Records @($rec)
                    $doc = Get-Content -LiteralPath (Join-Path $tmp 'photo.jpg.json') -Raw | ConvertFrom-Json
                    $doc.geoData.longitude | Should -BeLessThan 0
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Writes people array from XMP-iptcExt:PersonInImage' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('sidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    $rec = [PSCustomObject]@{
                        resolvedPath = $imgPath
                        updatedMeta  = [PSCustomObject]@{
                            'XMP-iptcExt:PersonInImage' = @('Alice', 'Bob')
                        }
                    }
                    Write-JsonSidecars -Records @($rec)
                    $doc = Get-Content -LiteralPath (Join-Path $tmp 'photo.jpg.json') -Raw | ConvertFrom-Json
                    $doc.people | Should -Not -BeNullOrEmpty
                    ($doc.people | ForEach-Object { $_.name }) | Should -Contain 'Alice'
                    ($doc.people | ForEach-Object { $_.name }) | Should -Contain 'Bob'
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Skips records whose resolvedPath does not exist' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{
                    resolvedPath = 'C:\NoSuch\phantom.jpg'
                    originalMeta = [PSCustomObject]@{}
                }
                { Write-JsonSidecars -Records @($rec) } | Should -Not -Throw
            }
        }

        It 'Skips records with no valid resolvedPath without throwing' {
            InModuleScope MediaProcessing {
                $rec = [PSCustomObject]@{ resolvedPath = 'C:\NoSuch\phantom.jpg'; originalMeta = [PSCustomObject]@{} }
                { Write-JsonSidecars -Records @($rec) } | Should -Not -Throw
            }
        }
    }

    Context 'Write-XmpSidecars' {
        It 'Calls exiftool exactly once for valid paths' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('xmpsidecar_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                        $global:LASTEXITCODE = 0
                    }
                    $rec = [PSCustomObject]@{ resolvedPath = $imgPath }
                    Write-XmpSidecars -Records @($rec)
                    Assert-MockCalled -CommandName 'exiftool' -ModuleName MediaProcessing -Times 1 -Exactly
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Skips records whose resolvedPath does not exist' {
            InModuleScope MediaProcessing {
                Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0 }
                $rec = [PSCustomObject]@{ resolvedPath = 'C:\NoSuch\phantom.jpg' }
                { Write-XmpSidecars -Records @($rec) } | Should -Not -Throw
                # No valid paths → exiftool never called
                Assert-MockCalled -CommandName 'exiftool' -ModuleName MediaProcessing -Times 0 -Exactly
            }
        }
    }

    Context 'Write-ExifToolJsonSidecars' {
        It 'Calls exiftool exactly once for valid paths' {
            InModuleScope MediaProcessing {
                $tmp = Join-Path $env:TEMP ('etjson_{0}' -f [System.Guid]::NewGuid().ToString('N'))
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                try {
                    $imgPath = Join-Path $tmp 'photo.jpg'
                    [System.IO.File]::WriteAllBytes($imgPath, [byte[]]@(0xFF, 0xD8))
                    Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith {
                        $global:LASTEXITCODE = 0
                    }
                    $rec = [PSCustomObject]@{ resolvedPath = $imgPath }
                    Write-ExifToolJsonSidecars -Records @($rec)
                    Assert-MockCalled -CommandName 'exiftool' -ModuleName MediaProcessing -Times 1 -Exactly
                }
                finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }

        It 'Skips records whose resolvedPath does not exist without calling exiftool' {
            InModuleScope MediaProcessing {
                Mock -CommandName 'exiftool' -ModuleName MediaProcessing -MockWith { $global:LASTEXITCODE = 0 }
                $rec = [PSCustomObject]@{ resolvedPath = 'C:\NoSuch\phantom.jpg' }
                { Write-ExifToolJsonSidecars -Records @($rec) } | Should -Not -Throw
                Assert-MockCalled -CommandName 'exiftool' -ModuleName MediaProcessing -Times 0 -Exactly
            }
        }
    }
}

# endregion ── local.sidecar-generation.tests.ps1 ──

# region -- local.invoke-output-layout.tests.ps1 --

Describe 'local.steps.invoke-output-layout' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))
        . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
        . "$PSScriptRoot\..\helpers\ModuleInternalWrappers.ps1"

        function global:New-OutputLayoutBatch {
            param([string]$Dir, [string]$FileName = 'photo.jpg', [string]$MetaDate = '2024:06:01 12:00:00')
            $filePath = Join-Path $Dir $FileName
            if (-not (Test-Path -LiteralPath $filePath)) {
                [System.IO.File]::WriteAllBytes($filePath, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))
            }
            $batchPath = Join-Path $Dir 'MediaProcessing-Batch.json'
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @([PSCustomObject]@{
                                id               = [System.Guid]::NewGuid().ToString()
                                originalFileName = $FileName
                                originalFolder   = '.'
                                fileType         = 'image'
                                fileSizeInKb     = 1
                                originalFileDate = (Get-Date).ToString('o')
                                metaDate         = $MetaDate
                                originalMeta     = $null
                                updatedMeta      = $null
                                steps            = $null
                                corrupt          = $false
                                duplicate        = $false
                                sourcePath       = $Dir
                                resolvedPath     = $filePath
                            })
                    })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach {
        Clear-BatchCache
    }

    AfterEach {
        Clear-BatchCache
    }

    It 'Returns SidecarsWritten=0 when BatchJsonPath does not exist' {
        InModuleScope MediaProcessing {
            $result = Invoke-OutputLayout -BatchJsonPath 'C:\NoSuch\phantom-batch.json'
            $result.SidecarsWritten | Should -Be 0
        }
    }

    It 'Returns SidecarFormat=None and skips generation for OutputLayout=None' {
        $tmp = Join-Path $env:TEMP ('layout_none_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-ExifToolJsonSidecars -MockWith {}
                Mock -CommandName Write-JsonSidecars -MockWith {}
                Mock -CommandName Write-XmpSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'None'
                $result.SidecarFormat | Should -Be 'None'
                $result.SidecarsWritten | Should -Be 0
                Assert-MockCalled Write-ExifToolJsonSidecars -Times 0 -Exactly
                Assert-MockCalled Write-JsonSidecars -Times 0 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Calls Write-XmpSidecars for OutputLayout=PhotoPrism' {
        $tmp = Join-Path $env:TEMP ('layout_pp_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-XmpSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'PhotoPrism'
                $result.SidecarFormat | Should -Be 'Xmp'
                Assert-MockCalled Write-XmpSidecars -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Calls Write-XmpSidecars for OutputLayout=Flat' {
        $tmp = Join-Path $env:TEMP ('layout_flat_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-XmpSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'Flat'
                $result.SidecarFormat | Should -Be 'Xmp'
                Assert-MockCalled Write-XmpSidecars -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Calls Write-XmpSidecars and Write-JsonSidecars for OutputLayout=Lightroom' {
        $tmp = Join-Path $env:TEMP ('layout_lr_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-XmpSidecars -MockWith {}
                Mock -CommandName Write-JsonSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'Lightroom'
                $result.SidecarFormat | Should -Be 'XmpAndGoogleJson'
                Assert-MockCalled Write-XmpSidecars -Times 1 -Exactly
                Assert-MockCalled Write-JsonSidecars -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Calls Write-JsonSidecars for OutputLayout=GooglePhotos' {
        $tmp = Join-Path $env:TEMP ('layout_gp_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-JsonSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'GooglePhotos'
                $result.SidecarFormat | Should -Be 'GooglePhotosJson'
                Assert-MockCalled Write-JsonSidecars -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Parameter OutputLayout overrides batch settings.outputLayout' {
        $tmp = Join-Path $env:TEMP ('layout_override_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            # Batch says GooglePhotos but param says None — param wins
            $batchPath = New-OutputLayoutBatch -Dir $tmp
            $batchJson = Get-Content -LiteralPath $batchPath -Raw | ConvertFrom-Json
            $batchJson | Add-Member -NotePropertyName 'settings' `
                -NotePropertyValue ([PSCustomObject]@{ outputLayout = 'GooglePhotos' }) -Force
            $batchJson | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8

            InModuleScope MediaProcessing -ArgumentList $batchPath {
                param($bp)
                Mock -CommandName Write-JsonSidecars -MockWith {}
                $result = Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'None'
                $result.SidecarFormat | Should -Be 'None'
                $result.SidecarsWritten | Should -Be 0
                Assert-MockCalled Write-JsonSidecars -Times 0 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    Context 'console-correctness — Invoke-OutputLayout' {
        It 'emits FunctionStart and FunctionSummary when OutputLayout is None' {
            $logPath = New-LogCapturePath
            $tmp = New-TestTempPath -Prefix 'layout_contract'
            New-Item -Path $tmp -ItemType Directory -Force | Out-Null
            try {
                $batchPath = New-OutputLayoutBatch -Dir $tmp
                Initialize-LogCapture -LogPath $logPath

                InModuleScope MediaProcessing -ArgumentList $batchPath {
                    param($bp)
                    Invoke-OutputLayout -BatchJsonPath $bp -OutputLayout 'None' | Out-Null
                }

                $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                $content | Should -Match 'event=FunctionStart'
                $content | Should -Match 'event=FunctionSummary'
                $content | Should -Match 'function=Invoke-OutputLayout'
                $content | Should -Match 'outcome=success'
            }
            finally {
                if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
            }
        }
    }
}

# endregion -- local.invoke-output-layout.tests.ps1 --

# region -- local.write-media-metadata.tests.ps1 --

Describe 'local.steps.write-media-metadata' {
    Initialize-PesterTestHeader
    BeforeAll {
        try {
        $env:TEMP = (Join-Path $PSScriptRoot '..\temp') | ForEach-Object { if (-not (Test-Path -LiteralPath $_)) { New-Item -Path $_ -ItemType Directory -Force | Out-Null }; (Resolve-Path -LiteralPath $_).Path }
        $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
        Remove-Module MediaProcessing -Force -ErrorAction SilentlyContinue
        Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force
        . (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..\src\helpers\core\BatchJson.ps1'))

        function global:New-WmmBatch {
            param(
                [string]$Dir,
                [string]$FileName = 'photo.jpg',
                [string]$MetaDate = '2024:06:01 12:00:00',
                [string]$Steps = '',
                [bool]  $Corrupt = $false,
                [bool]  $Duplicate = $false,
                [hashtable]$Pending = $null
            )
            $filePath = Join-Path $Dir $FileName
            $batchPath = Join-Path $Dir 'MediaProcessing-Batch.json'
            $fileObj = [PSCustomObject]@{
                id               = [System.Guid]::NewGuid().ToString()
                originalFileName = $FileName
                originalFolder   = '.'
                fileType         = 'image'
                fileSizeInKb     = 1
                originalFileDate = (Get-Date).ToString('o')
                metaDate         = $MetaDate
                originalMeta     = $null
                updatedMeta      = $null
                steps            = $Steps
                corrupt          = $Corrupt
                duplicate        = $Duplicate
                sourcePath       = $Dir
                resolvedPath     = $filePath
            }
            if ($Pending) {
                $fileObj | Add-Member -NotePropertyName 'pendingMeta' -NotePropertyValue $Pending -Force
            }
            $batchObj = [PSCustomObject]@{
                schemaVersion = '2.0'
                generatedAt   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
                sourcePath    = $Dir
                folders       = @([PSCustomObject]@{
                        relativePath   = '.'
                        mediaFileCount = 1
                        files          = @($fileObj)
                    })
            }
            $batchObj | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $batchPath -Encoding UTF8
            return $batchPath
        }
            }
        catch {
            Write-Host "BeforeAll exception: $($_.Exception.Message)"
            throw
        }
}

    BeforeEach { Clear-BatchCache }
    AfterEach { Clear-BatchCache }

    It 'Skips file not found on disk and returns Skipped count' {
        $tmp = Join-Path $env:TEMP ('wmm_notfound_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            # Do NOT create the physical file — resolvedPath will not exist
            $batchPath = global:New-WmmBatch -Dir $tmp -FileName 'missing.jpg'
            InModuleScope MediaProcessing -ArgumentList $tmp, $batchPath {
                param($p, $bp)
                Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 0; Errors = 0 } }
                Mock -CommandName Write-ExifToolJsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-JsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-XmpSidecars -ModuleName MediaProcessing -MockWith {}
                $result = Write-MediaMetadata -Path $p -BatchJsonPath $bp -BuildSidecar $false
                $result.Skipped | Should -BeGreaterOrEqual 1
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Skips file already marked metawritten with no pending changes' {
        $tmp = Join-Path $env:TEMP ('wmm_skip_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpg = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpg, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))
            $batchPath = global:New-WmmBatch -Dir $tmp -FileName 'photo.jpg' -Steps 'metawritten'
            InModuleScope MediaProcessing -ArgumentList $tmp, $batchPath {
                param($p, $bp)
                Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 0; Errors = 0 } }
                Mock -CommandName Write-ExifToolJsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-JsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-XmpSidecars -ModuleName MediaProcessing -MockWith {}
                $result = Write-MediaMetadata -Path $p -BatchJsonPath $bp -BuildSidecar $false
                $result.Skipped | Should -BeGreaterOrEqual 1
                Assert-MockCalled Write-PendingMeta -Times 0 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Queues baseline write and calls Write-PendingMeta for a valid record with metaDate' {
        $tmp = Join-Path $env:TEMP ('wmm_write_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpg = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpg, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))
            $batchPath = global:New-WmmBatch -Dir $tmp -FileName 'photo.jpg' -MetaDate '2024:06:01 12:00:00'
            InModuleScope MediaProcessing -ArgumentList $tmp, $batchPath {
                param($p, $bp)
                Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 1; Errors = 0; ErrorDetails = @() } }
                Mock -CommandName Write-ExifToolJsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-JsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-XmpSidecars -ModuleName MediaProcessing -MockWith {}
                $result = Write-MediaMetadata -Path $p -BatchJsonPath $bp -BuildSidecar $false
                $result.Written | Should -Be 1
                Assert-MockCalled Write-PendingMeta -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'Processes record with pendingMeta even when metawritten step is set' {
        $tmp = Join-Path $env:TEMP ('wmm_pending_{0}' -f [System.Guid]::NewGuid().ToString('N'))
        New-Item -Path $tmp -ItemType Directory -Force | Out-Null
        try {
            $jpg = Join-Path $tmp 'photo.jpg'
            [System.IO.File]::WriteAllBytes($jpg, [byte[]]@(0xFF, 0xD8, 0xFF, 0xE0))
            $batchPath = global:New-WmmBatch -Dir $tmp -FileName 'photo.jpg' -Steps 'metawritten' `
                -Pending @{ 'XMP:Creator' = 'TestUser' }
            InModuleScope MediaProcessing -ArgumentList $tmp, $batchPath {
                param($p, $bp)
                Mock -CommandName Write-PendingMeta -ModuleName MediaProcessing -MockWith { [pscustomobject]@{ Written = 1; Errors = 0; ErrorDetails = @() } }
                Mock -CommandName Write-ExifToolJsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-JsonSidecars -ModuleName MediaProcessing -MockWith {}
                Mock -CommandName Write-XmpSidecars -ModuleName MediaProcessing -MockWith {}
                $result = Write-MediaMetadata -Path $p -BatchJsonPath $bp -BuildSidecar $false
                # pending meta means the file SHOULD be processed despite metawritten
                Assert-MockCalled Write-PendingMeta -Times 1 -Exactly
            }
        }
        finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# endregion -- local.write-media-metadata.tests.ps1 --

# region ── local.steps.repair-exif-metadata.exiftool-guard ──

InModuleScope MediaProcessing {
    Describe 'local.steps.repair-exif-metadata.exiftool-guard' {
        Initialize-PesterTestHeader
        BeforeAll {
            try {
                . "$PSScriptRoot\..\helpers\TestDataHelpers.ps1"
            } catch {
                Write-Host "BeforeAll exception: $($_.Exception.Message)"
                throw
            }
        }
        BeforeEach { if (Get-Command -Name Start-PerTestTimer -ErrorAction SilentlyContinue) { Start-PerTestTimer } }
        AfterEach  { if (Get-Command -Name Assert-PerTestTimer -ErrorAction SilentlyContinue) { Assert-PerTestTimer } }

        It 'Throws immediately when exiftool is not available' {
            Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $false }
            { Repair-ExifMetadata -Path '.' } | Should -Throw -ExpectedMessage '*ExifTool is not available*'
        }

        Context 'console-correctness — Repair-ExifMetadata' {
            It 'emits FunctionStart and FunctionSummary for an empty batch' {
                $logPath = New-LogCapturePath
                $tmp = New-TestTempPath -Prefix 'repair_exif'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $batchPath = New-EmptyLogContractBatch -SourcePath $tmp

                try {
                    Initialize-LogCapture -LogPath $logPath
                    Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
                    Repair-ExifMetadata -Path $tmp -BatchJsonPath $batchPath | Out-Null

                    $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                    $content | Should -Match 'event=FunctionStart'
                    $content | Should -Match 'event=FunctionSummary'
                    $content | Should -Match 'function=Repair-ExifMetadata'
                    $content | Should -Match 'outcome=success'
                }
                finally {
                    if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }

            It 'emits FunctionStart with file count when batch contains files' {
                $logPath = New-LogCapturePath
                $tmp = New-TestTempPath -Prefix 'repair_exif_n'
                New-Item -Path $tmp -ItemType Directory -Force | Out-Null
                $fileName = 'test_file_01.jpg'
                Set-Content -LiteralPath (Join-Path $tmp $fileName) -Value 'fake' -NoNewline
                $batchPath = New-MinimalLogContractBatch -SourcePath $tmp -FileCount 1

                try {
                    Initialize-LogCapture -LogPath $logPath
                    Mock -CommandName Test-ExifToolAvailable -ModuleName MediaProcessing -MockWith { $true }
                    Mock -CommandName Invoke-BulkExifWrite -ModuleName MediaProcessing -MockWith { }
                    Repair-ExifMetadata -Path $tmp -BatchJsonPath $batchPath | Out-Null

                    $content = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
                    $content | Should -Match 'event=FunctionStart'
                    $content | Should -Match 'Checking 1 file\(s\) for EXIF issues\.'
                    $content | Should -Match 'event=FunctionSummary'
                    $content | Should -Match 'function=Repair-ExifMetadata'
                    $content | Should -Match 'outcome=success'
                }
                finally {
                    if (Test-Path -LiteralPath $logPath) { Remove-Item -LiteralPath $logPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $batchPath) { Remove-Item -LiteralPath $batchPath -Force -ErrorAction SilentlyContinue }
                    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
                }
            }
        }
    }
}

# endregion -- local.steps.repair-exif-metadata.exiftool-guard --
