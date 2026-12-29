#Requires -Modules Pester
<#
.SYNOPSIS
    Unit tests for Instagram-specific processing helpers:
    Read-InstagramJsonFiles, ConvertFrom-InstagramTimestamp,
    Get-InstagramHashtags, Get-InstagramExifData, Add-InstagramMediaMetadata.

    These tests cover only pure-logic (no exiftool / ffmpeg required).
#>

BeforeAll {
    try {
    $modulePath = Join-Path $PSScriptRoot '..\..\src\MediaProcessing.psm1'
    Import-Module (Resolve-Path -LiteralPath $modulePath).Path -Force -DisableNameChecking
    }
    catch {
        Write-Host "BeforeAll exception: $($_.Exception.Message)"
        throw
    }
}

# ---------------------------------------------------------------------------
Describe 'Read-InstagramJsonFiles' {

    It 'returns an empty hashtable when ActivityPath folder does not exist' {
        InModuleScope MediaProcessing {
            $result = Read-InstagramJsonFiles -ActivityPath 'TestDrive:\nonexistent'
            $result | Should -BeOfType [hashtable]
            $result.Count | Should -Be 0
        }
    }

    It 'parses posts_1.json with ig_posts wrapper and maps uri to record' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_posts'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_posts":[{"media":[{"uri":"media/posts/img1.jpg","creation_timestamp":1706169600}],"title":"Hello world"}]}'
            Set-Content -LiteralPath (Join-Path $dir 'posts_1.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result.ContainsKey('media/posts/img1.jpg') | Should -BeTrue
            $result['media/posts/img1.jpg'].PostTitle | Should -Be 'Hello world'
        }
    }

    It 'parses a bare array (no wrapper key) from posts_1.json' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_bare'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '[{"media":[{"uri":"media/posts/img2.jpg","creation_timestamp":1706169700}],"title":"Bare array"}]'
            Set-Content -LiteralPath (Join-Path $dir 'posts_1.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result.ContainsKey('media/posts/img2.jpg') | Should -BeTrue
        }
    }

    It 'handles story direct-uri variant (ig_stories: record has uri but no media key)' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_story'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_stories":[{"uri":"media/stories/story1.jpg","title":"My Story","creation_timestamp":1706169800}]}'
            Set-Content -LiteralPath (Join-Path $dir 'stories.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result.ContainsKey('media/stories/story1.jpg') | Should -BeTrue
        }
    }

    It 'parses photo_exif_data from Instagram story still image JSON' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_story_photo_exif'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_stories":[{"uri":"media/stories/photo1.jpg","title":"Still photo","creation_timestamp":1754692630,"media_metadata":{"photo_exif_data":[{"date_time_original":"2025:07:09 17:16:48","latitude":12.34,"longitude":56.78}]}}]}'
            Set-Content -LiteralPath (Join-Path $dir 'stories.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result.ContainsKey('media/stories/photo1.jpg') | Should -BeTrue
            $result['media/stories/photo1.jpg'].ExifData | Should -Not -BeNullOrEmpty
            $result['media/stories/photo1.jpg'].ExifData[0].date_time_original | Should -Be '2025:07:09 17:16:48'
        }
    }

    It 'parses video_metadata.exif_data from Instagram story JSON' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_story_video_exif'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_stories":[{"uri":"media/stories/18064359893233802.mp4","title":"The old enclosure","creation_timestamp":1754692630,"media_metadata":{"video_metadata":{"exif_data":[{"date_time_original":"2025:07:09 17:16:48","latitude":12.34,"longitude":56.78}]}}}]}'
            Set-Content -LiteralPath (Join-Path $dir 'stories.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result.ContainsKey('media/stories/18064359893233802.mp4') | Should -BeTrue
            $result['media/stories/18064359893233802.mp4'].ExifData | Should -Not -BeNullOrEmpty
            $result['media/stories/18064359893233802.mp4'].ExifData[0].date_time_original | Should -Be '2025:07:09 17:16:48'
        }
    }

    It 'skips malformed JSON gracefully and returns empty map' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_malformed'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $dir 'posts_1.json') -Value 'NOT VALID JSON {{{{' -Encoding UTF8

            { Read-InstagramJsonFiles -ActivityPath $dir } | Should -Not -Throw
            $result = Read-InstagramJsonFiles -ActivityPath $dir
            $result.Count | Should -Be 0
        }
    }

    It 'first-seen wins when the same URI appears in two files' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_firstseen'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json1 = '{"ig_posts":[{"media":[{"uri":"media/posts/dup.jpg","creation_timestamp":1000}],"title":"First"}]}'
            $json2 = '{"ig_posts":[{"media":[{"uri":"media/posts/dup.jpg","creation_timestamp":2000}],"title":"Second"}]}'
            # posts_1.json is sorted before posts_2.json, so "First" will be seen first.
            Set-Content -LiteralPath (Join-Path $dir 'posts_1.json') -Value $json1 -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $dir 'posts_2.json') -Value $json2 -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.Count | Should -Be 1
            $result['media/posts/dup.jpg'].PostTitle | Should -Be 'First'
        }
    }

    It 'URL-decodes percent-encoded URIs to plaintext keys' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_urldecode'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_posts":[{"media":[{"uri":"media/posts/hello%20world.jpg"}],"title":"Encoded"}]}'
            Set-Content -LiteralPath (Join-Path $dir 'posts_1.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.ContainsKey('media/posts/hello world.jpg') | Should -BeTrue
        }
    }

    It 'parses reels.json with ig_reels_media wrapper' {
        InModuleScope MediaProcessing {
            $dir = Join-Path $TestDrive 'rij_reels'
            New-Item -Path $dir -ItemType Directory -Force | Out-Null
            $json = '{"ig_reels_media":[{"media":[{"uri":"media/reels/reel1.mp4","creation_timestamp":1706200000}],"title":"My Reel"}]}'
            Set-Content -LiteralPath (Join-Path $dir 'reels.json') -Value $json -Encoding UTF8

            $result = Read-InstagramJsonFiles -ActivityPath $dir

            $result.ContainsKey('media/reels/reel1.mp4') | Should -BeTrue
            $result['media/reels/reel1.mp4'].MediaTimestamp | Should -Be 1706200000
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'ConvertFrom-InstagramTimestamp' {

    It 'returns null for null input' {
        InModuleScope MediaProcessing {
            ConvertFrom-InstagramTimestamp -Timestamp $null | Should -BeNullOrEmpty
        }
    }

    It 'returns null for a zero timestamp' {
        InModuleScope MediaProcessing {
            ConvertFrom-InstagramTimestamp -Timestamp 0 | Should -BeNullOrEmpty
        }
    }

    It 'returns null for a negative timestamp' {
        InModuleScope MediaProcessing {
            ConvertFrom-InstagramTimestamp -Timestamp -1 | Should -BeNullOrEmpty
        }
    }

    It 'returns null for a non-numeric string' {
        InModuleScope MediaProcessing {
            ConvertFrom-InstagramTimestamp -Timestamp 'not a number' | Should -BeNullOrEmpty
        }
    }

    It 'converts a valid positive epoch to a DateTime' {
        InModuleScope MediaProcessing {
            $result = ConvertFrom-InstagramTimestamp -Timestamp 1706169600
            $result | Should -BeOfType [datetime]
        }
    }

    It 'returns a local time (Kind is Local or Unspecified, not UTC)' {
        InModuleScope MediaProcessing {
            $result = ConvertFrom-InstagramTimestamp -Timestamp 1706169600
            $result.Kind | Should -Not -Be ([System.DateTimeKind]::Utc)
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Get-InstagramHashtags' {

    It 'returns empty array for null caption' {
        InModuleScope MediaProcessing {
            $r = @(Get-InstagramHashtags -Caption $null)
            $r.Count | Should -Be 0
        }
    }

    It 'returns empty array for caption with no hashtags' {
        InModuleScope MediaProcessing {
            $r = Get-InstagramHashtags -Caption 'Hello world, no tags here'
            $r.Count | Should -Be 0
        }
    }

    It 'extracts a single hashtag without the # sign' {
        InModuleScope MediaProcessing {
            $r = Get-InstagramHashtags -Caption 'Look at #sunset today'
            $r | Should -Contain 'sunset'
            '#sunset' | Should -Not -BeIn $r
        }
    }

    It 'extracts multiple unique hashtags' {
        InModuleScope MediaProcessing {
            $r = Get-InstagramHashtags -Caption '#Travel is great #food and more travel'
            $r.Count | Should -Be 2
            $r | Should -Contain 'Travel'
            $r | Should -Contain 'food'
        }
    }

    It 'deduplicates the same tag appearing multiple times (case-insensitive)' {
        InModuleScope MediaProcessing {
            $r = Get-InstagramHashtags -Caption '#travel and more #TRAVEL'
            $r.Count | Should -Be 1
        }
    }

    It 'does not extract hash-like patterns embedded inside words' {
        InModuleScope MediaProcessing {
            # The lookbehind (?<!\w) ensures at-sign or mid-word # are ignored
            $r = Get-InstagramHashtags -Caption 'user@domain.com has no#tag here'
            $r.Count | Should -Be 0
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Get-InstagramSectionDefinitions' {

    It 'returns all expected Instagram section definitions' {
        InModuleScope MediaProcessing {
            $sections = Get-InstagramSectionDefinitions
            $sections.Count | Should -Be 6
            ($sections | Where-Object { $_.Name -eq 'posts' }).Count | Should -Be 1
            ($sections | Where-Object { $_.Name -eq 'other' }).Count | Should -Be 1
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Get-ActiveInstagramSections' {

    It 'returns only sections whose media folders exist' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'instagram_active_sections'
            New-Item -Path (Join-Path $root 'media/posts') -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $root 'media/other') -ItemType Directory -Force | Out-Null

            $active = Get-ActiveInstagramSections -MediaRoot (Join-Path $root 'media')
            $active.Count | Should -Be 2
            ($active | Where-Object { $_.Name -eq 'posts' }).Count | Should -Be 1
            ($active | Where-Object { $_.Name -eq 'other' }).Count | Should -Be 1
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Get-InstagramUsernameFromExport' {

    It 'returns folder name when personal_information.json is missing' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'instagram_username_fallback'
            New-Item -Path $root -ItemType Directory -Force | Out-Null

            $result = Get-InstagramUsernameFromExport -ExportPath $root
            $result | Should -Be 'instagram_username_fallback'
        }
    }

    It 'extracts username from personal_information.json when present' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'instagram_username_json'
            New-Item -Path (Join-Path $root 'personal_information') -ItemType Directory -Force | Out-Null
            $json = '{"profile_user":[{"string_map_data":{"Username":{"value":"test_user"}}}]}'
            Set-Content -LiteralPath (Join-Path $root 'personal_information\personal_information.json') -Value $json -Encoding UTF8

            $result = Get-InstagramUsernameFromExport -ExportPath $root
            $result | Should -Be 'test_user'
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Copy-InstagramSectionFilesToTemp' {

    It 'copies referenced files to the temp working directory and updates resolvedPath' {
        InModuleScope MediaProcessing {
            $src = Join-Path $TestDrive 'instagram_copy_temp/src'
            $temp = Join-Path $TestDrive 'instagram_copy_temp/temp'
            New-Item -Path (Join-Path $src 'posts') -ItemType Directory -Force | Out-Null
            New-Item -Path $temp -ItemType Directory -Force | Out-Null
            $file = Join-Path $src 'posts\img1.jpg'
            Set-Content -LiteralPath $file -Value 'test'

            $record = [PSCustomObject]@{ resolvedPath = $file; originalFileName = 'img1.jpg' }
            $records = @($record)
            $origPaths = @{}
            $origPaths[[object]$record] = $file

            Copy-InstagramSectionFilesToTemp -BatchFiles $records -SrcDir $src -TempWorkDir $temp -OrigPaths $origPaths

            $expected = Join-Path $temp 'posts\img1.jpg'
            Test-Path -LiteralPath $expected | Should -BeTrue
            $records[0].resolvedPath | Should -Be $expected
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Get-InstagramExifData' {

    It 'rejects null-island GPS coordinates (0,0 within 10 m)' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = 'Null island test'
                MediaTimestamp = 1706169600
                PostTimestamp  = $null
                ExifData       = @([PSCustomObject]@{
                        date_time_original = $null
                        latitude           = 0.0
                        longitude          = 0.0
                    })
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.Latitude | Should -BeNullOrEmpty
            $result.Longitude | Should -BeNullOrEmpty
        }
    }

    It 'returns valid GPS coordinates that are clearly not null-island' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = 'NYC'
                MediaTimestamp = 1706169600
                PostTimestamp  = $null
                ExifData       = @([PSCustomObject]@{
                        date_time_original = $null
                        latitude           = 40.7128
                        longitude          = -74.0060
                    })
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.Latitude | Should -Be 40.7128
            $result.Longitude | Should -Be -74.006
        }
    }

    It 'derives a date string from MediaTimestamp when no EXIF DTO is present' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = $null
                MediaTimestamp = 1706169600
                PostTimestamp  = $null
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.DateFromEpoch | Should -Not -BeNullOrEmpty
            $result.DateFromEpoch | Should -Match '^\d{4}:\d{2}:\d{2} \d{2}:\d{2}:\d{2}$'
        }
    }

    It 'falls back to PostTimestamp when MediaTimestamp is null' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = $null
                MediaTimestamp = $null
                PostTimestamp  = 1706169600
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.DateFromEpoch | Should -Not -BeNullOrEmpty
        }
    }

    It 'returns null DateFromEpoch when both timestamps are absent' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = $null
                MediaTimestamp = $null
                PostTimestamp  = $null
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.DateFromEpoch | Should -BeNullOrEmpty
        }
    }

    It 'uses date_time_digitized when date_time_original is missing' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = $null
                MediaTimestamp = $null
                PostTimestamp  = $null
                ExifData       = @([PSCustomObject]@{
                        date_time_original  = $null
                        date_time_digitized = '2025:07:09 17:16:48'
                        latitude            = $null
                        longitude           = $null
                    })
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.DateTimeOriginal | Should -Be '2025:07:09 17:16:48'
        }
    }

    It 'extracts hashtags from the PostTitle caption' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = 'Beautiful #sunset over #NYC'
                MediaTimestamp = $null
                PostTimestamp  = $null
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.Hashtags | Should -Contain 'sunset'
            $result.Hashtags | Should -Contain 'NYC'
        }
    }

    It 'exposes the PostTitle as Caption' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = 'My test caption'
                MediaTimestamp = $null
                PostTimestamp  = $null
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.Caption | Should -Be 'My test caption'
        }
    }

    It 'normalizes mojibake caption text before writing metadata' {
        InModuleScope MediaProcessing {
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img.jpg'
                PostTitle      = 'Clown outfitâ¨ #costume'
                MediaTimestamp = $null
                PostTimestamp  = $null
                ExifData       = $null
            }
            $result = Get-InstagramExifData -InstaRec $instaRec
            $result.Caption | Should -Be 'Clown outfit✨ #costume'
            $result.Hashtags | Should -Contain 'costume'
        }
    }
}

# ---------------------------------------------------------------------------
Describe 'Add-InstagramMediaMetadata' {

    It 'marks orphan records (InstaRec=$null) as unmatched without queuing metadata' {
        InModuleScope MediaProcessing {
            $bFile = [PSCustomObject]@{
                originalFileName = 'photo.jpg'
                resolvedPath     = 'TestDrive:\photo.jpg'
                pendingMeta      = $null
            }
            $gps = [System.Collections.ArrayList]::new()
            $stats = @{ MetadataEnriched = 0; GPSEmbedded = 0 }

            Add-InstagramMediaMetadata -InstaRec $null -BFile $bFile `
                -GpsPoints $gps -Stats $stats

            $bFile.source | Should -Be 'Instagram'
            $bFile.instagramData.matched | Should -BeFalse
            $stats['MetadataEnriched'] | Should -Be 0
            $gps.Count | Should -Be 0
        }
    }

    It 'sets source=Instagram on orphan records' {
        InModuleScope MediaProcessing {
            $bFile = [PSCustomObject]@{
                originalFileName = 'orphan.jpg'
                resolvedPath     = 'TestDrive:\orphan.jpg'
                pendingMeta      = $null
            }
            $gps = [System.Collections.ArrayList]::new()
            $stats = @{ MetadataEnriched = 0; GPSEmbedded = 0 }

            Add-InstagramMediaMetadata -InstaRec $null -BFile $bFile `
                -GpsPoints $gps -Stats $stats

            $bFile.source | Should -Be 'Instagram'
        }
    }

    It 'marks matched records, increments MetadataEnriched, and annotates instagramData' {
        InModuleScope MediaProcessing {
            $bFile = [PSCustomObject]@{
                originalFileName = 'photo.jpg'
                resolvedPath     = 'TestDrive:\photo.jpg'
                pendingMeta      = $null
            }
            $gps = [System.Collections.ArrayList]::new()
            $stats = @{ MetadataEnriched = 0; GPSEmbedded = 0 }

            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/photo.jpg'
                PostTitle      = 'Test caption #travel'
                MediaTimestamp = 1706169600
                PostTimestamp  = $null
                SourceFile     = 'posts_1.json'
                ExifData       = $null
            }

            Add-InstagramMediaMetadata -InstaRec $instaRec -BFile $bFile `
                -GpsPoints $gps -Stats $stats

            $bFile.source | Should -Be 'Instagram'
            $bFile.instagramData.matched | Should -BeTrue
            $stats['MetadataEnriched'] | Should -Be 1
        }
    }

    It 'accumulates GPS into GpsPoints and increments GPSEmbedded for a matched record with GPS' {
        InModuleScope MediaProcessing {
            $bFile = [PSCustomObject]@{
                originalFileName = 'gps_photo.jpg'
                resolvedPath     = 'TestDrive:\gps_photo.jpg'
                pendingMeta      = $null
            }
            $gps = [System.Collections.ArrayList]::new()
            $stats = @{ MetadataEnriched = 0; GPSEmbedded = 0 }

            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/gps_photo.jpg'
                PostTitle      = $null
                MediaTimestamp = 1706169600
                PostTimestamp  = $null
                SourceFile     = 'posts_1.json'
                ExifData       = @([PSCustomObject]@{
                        date_time_original = $null
                        latitude           = 48.8566
                        longitude          = 2.3522
                    })
            }

            Add-InstagramMediaMetadata -InstaRec $instaRec -BFile $bFile `
                -GpsPoints $gps -Stats $stats

            $stats['GPSEmbedded'] | Should -Be 1
            $gps.Count | Should -Be 1
            $gps[0].Latitude | Should -Be 48.8566
        }
    }

    It 'writes Instagram exif_data lens/device fields to pendingMeta when present' {
        InModuleScope MediaProcessing {
            Mock -CommandName Get-LocationFromGPS -ModuleName MediaProcessing -MockWith { $null }

            $exifArr = @([PSCustomObject]@{
                date_time_original = '2024:01:09 19:59:24'
                device_id          = 'AC81B7D4-9310-4B80-9A5C-AD8A8E657D0B'
                lens_model         = 'iPhone 11 back dual wide camera 4.25mm f/1.8'
                lens_make          = 'Apple'
                focal_length       = '4.25'
                aperture           = '1.8'
                iso                = '32'
                shutter_speed      = '1/120'
                camera_position    = 'back'
                software           = '17.2'
            })
            $instaRec = [PSCustomObject]@{
                NormUri        = 'media/posts/img1.jpg'
                OrigUri        = 'media/posts/img1.jpg'
                PostTitle      = $null
                MediaTimestamp = 1704830364
                PostTimestamp  = $null
                ExifData       = $exifArr
                SourceFile     = 'posts_1.json'
            }
            $bFile = [PSCustomObject]@{
                originalFileName = 'img1.jpg'
                resolvedPath     = 'C:\fake\img1.jpg'
                fileType         = 'image'
                source           = $null
            }
            $stats = @{ GPSEmbedded = 0; MetadataEnriched = 0 }
            $gps   = [System.Collections.ArrayList]::new()

            Add-InstagramMediaMetadata -InstaRec $instaRec -BFile $bFile -GpsPoints $gps -Stats $stats

            $bFile.pendingMeta.'XMP-aux:Lens'                   | Should -Be 'iPhone 11 back dual wide camera 4.25mm f/1.8'
            $bFile.pendingMeta.'XMP-exifEX:LensModel'           | Should -Be 'iPhone 11 back dual wide camera 4.25mm f/1.8'
            $bFile.pendingMeta.'XMP-exifEX:LensMake'            | Should -Be 'Apple'
            $bFile.pendingMeta.'EXIF:FocalLength'               | Should -Be '4.25'
            $bFile.pendingMeta.'XMP:ImageUniqueID'              | Should -Be 'AC81B7D4-9310-4B80-9A5C-AD8A8E657D0B'
            $bFile.pendingMeta.'EXIF:ApertureValue'             | Should -Be '1.8'
            $bFile.pendingMeta.'EXIF:ISOSpeedRatings'           | Should -Be '32'
            $bFile.pendingMeta.'EXIF:ExposureTime'              | Should -Be '1/120'
            $bFile.pendingMeta.'XMP-exifEX:CameraPosition'      | Should -Be 'back'
            $bFile.pendingMeta.'EXIF:Software'                  | Should -Be '17.2'
            $bFile.instagramData.deviceId                       | Should -Be 'AC81B7D4-9310-4B80-9A5C-AD8A8E657D0B'
            $bFile.instagramData.lensModel                      | Should -Be 'iPhone 11 back dual wide camera 4.25mm f/1.8'
            $bFile.instagramData.lensMake                       | Should -Be 'Apple'
            $bFile.instagramData.focalLength                    | Should -Be '4.25'
            $bFile.instagramData.cameraPosition                 | Should -Be 'back'
            $bFile.instagramData.software                        | Should -Be '17.2'
        }
    }

    Context 'Get-InstagramExifData — device fields' {
        It 'extracts device_id, lens_model, lens_make, focal_length, camera_position, and software from exif_data' {
            InModuleScope MediaProcessing {
                $exifArr = @([PSCustomObject]@{
                    date_time_original = '2024:01:09 19:59:24'
                    latitude           = 47.6062
                    longitude          = -122.3321
                    device_id          = 'AC81B7D4-9310-4B80-9A5C-AD8A8E657D0B'
                    lens_model         = 'iPhone 11 back dual wide camera 4.25mm f/1.8'
                    lens_make          = 'Apple'
                    focal_length       = '4.25'
                    aperture           = '1.8'
                    iso                = '32'
                    shutter_speed      = '1/120'
                    camera_position    = 'back'
                    software           = '17.2'
                })
                $instaRec = [PSCustomObject]@{
                    ExifData       = $exifArr
                    PostTitle      = $null
                    MediaTimestamp = $null
                    PostTimestamp  = $null
                }
                $result = Get-InstagramExifData -InstaRec $instaRec
                $result.DeviceId       | Should -Be 'AC81B7D4-9310-4B80-9A5C-AD8A8E657D0B'
                $result.LensModel      | Should -Be 'iPhone 11 back dual wide camera 4.25mm f/1.8'
                $result.LensMake       | Should -Be 'Apple'
                $result.FocalLength    | Should -Be '4.25'
                $result.ApertureValue  | Should -Be '1.8'
                $result.ISO            | Should -Be '32'
                $result.ExposureTime   | Should -Be '1/120'
                $result.CameraPosition | Should -Be 'back'
                $result.Software       | Should -Be '17.2'
            }
        }

        It 'returns null device fields when exif_data is absent' {
            InModuleScope MediaProcessing {
                $instaRec = [PSCustomObject]@{
                    ExifData       = $null
                    PostTitle      = $null
                    MediaTimestamp = $null
                    PostTimestamp  = $null
                }
                $result = Get-InstagramExifData -InstaRec $instaRec
                $result.DeviceId       | Should -BeNullOrEmpty
                $result.LensModel      | Should -BeNullOrEmpty
                $result.CameraPosition | Should -BeNullOrEmpty
                $result.Software       | Should -BeNullOrEmpty
            }
        }

        It 'maps camera_position=front to IsFrontCamera=$true' {
            InModuleScope MediaProcessing {
                $exifArr = @([PSCustomObject]@{ camera_position = 'front' })
                $instaRec = [PSCustomObject]@{
                    ExifData       = $exifArr
                    PostTitle      = $null
                    MediaTimestamp = $null
                    PostTimestamp  = $null
                }
                $result = Get-InstagramExifData -InstaRec $instaRec
                $result.IsFrontCamera | Should -BeTrue
            }
        }
    }
}

Describe 'InstagramProcessing helper functions' {
    It 'returns the expected Instagram section definitions' {
        InModuleScope MediaProcessing {
            $sections = Get-InstagramSectionDefinitions
            $sections.Count | Should -Be 6
            $sections | ForEach-Object { $_.Name } | Should -Contain 'posts'
            $sections | ForEach-Object { $_.Name } | Should -Contain 'stories'
            $sections | ForEach-Object { $_.Name } | Should -Contain 'other'
        }
    }

    It 'detects active Instagram sections from a media root' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'insta_active_sections'
            New-Item -Path (Join-Path $root 'posts') -ItemType Directory -Force | Out-Null
            New-Item -Path (Join-Path $root 'stories') -ItemType Directory -Force | Out-Null

            $active = Get-ActiveInstagramSections -MediaRoot $root
            $active.Count | Should -Be 2
            $active | ForEach-Object { $_.Name } | Should -Contain 'posts'
            $active | ForEach-Object { $_.Name } | Should -Contain 'stories'
        }
    }

    It 'resolves the Instagram username from personal_information.json' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'insta_username'
            $infoDir = Join-Path $root 'personal_information'
            $infoDir = Join-Path $infoDir 'personal_information'
            New-Item -Path $infoDir -ItemType Directory -Force | Out-Null
            $json = '{"profile_user":[{"string_map_data":{"Username":{"value":"insta_user"}}}]}'
            Set-Content -LiteralPath (Join-Path $infoDir 'personal_information.json') -Value $json -Encoding UTF8

            $username = Get-InstagramUsernameFromExport -InstagramExportPath $root
            $username | Should -Be 'insta_user'
        }
    }

    It 'falls back to a sanitized folder name when no username is available' {
        InModuleScope MediaProcessing {
            $root = Join-Path $TestDrive 'Insta Export!'
            New-Item -Path $root -ItemType Directory -Force | Out-Null

            $username = Get-InstagramUsernameFromExport -InstagramExportPath $root
            $username | Should -Be 'Insta_Export_'
        }
    }

    It 'copies Instagram section files into posts temp folder and rewrites resolvedPath' {
        InModuleScope MediaProcessing {
            $srcDir = Join-Path $TestDrive 'insta_copy_src'
            $tempDir = Join-Path $TestDrive 'insta_copy_temp'
            $fileDir = Join-Path $srcDir 'posts'
            New-Item -Path $fileDir -ItemType Directory -Force | Out-Null
            $filePath = Join-Path $fileDir 'photo.jpg'
            Set-Content -LiteralPath $filePath -Value 'dummy' -Encoding UTF8

            $bFile = [PSCustomObject]@{
                originalFileName = 'photo.jpg'
                resolvedPath     = $filePath
            }
            $allRecords = [System.Collections.ArrayList]::new()
            [void]$allRecords.Add($bFile)
            $origPaths = @{}
            $origPaths[[object]$bFile] = $filePath

            Copy-InstagramSectionFilesToTemp -BatchFiles $allRecords -SrcDir $srcDir -TempWorkDir $tempDir -OrigPaths $origPaths

            $bFile.resolvedPath | Should -Not -Be $filePath
            Test-Path -LiteralPath $bFile.resolvedPath | Should -BeTrue
            Split-Path -Path $bFile.resolvedPath -Parent | Should -Be (Join-Path $tempDir 'posts')
        }
    }
}
