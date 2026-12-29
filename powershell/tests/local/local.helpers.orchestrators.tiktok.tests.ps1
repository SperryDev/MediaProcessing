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

Describe 'local.helpers.orchestrators.tiktok' {

    Context 'Get-TikTokVideoKeywords' {

        It 'treats N/A field values as empty — only non-N/A keywords are appended' {
            InModuleScope MediaProcessing {
                $entry = [PSCustomObject]@{
                    Likes               = '3'
                    WhoCanView          = 'Everyone'
                    Sound               = 'N/A'
                    Location            = 'N/A'
                    AIGeneratedContent  = 'N/A'
                    AddYoursText        = 'N/A'
                    AlternateText       = 'N/A'
                    NumberOfCollections = 'N/A'
                }
                $keywords = Get-TikTokVideoKeywords -Entry $entry

                $keywords | Should -HaveCount 2
                $keywords | Should -Contain 'Likes: 3'
                $keywords | Should -Contain 'WhoCanView: Everyone'
                ($keywords | Where-Object { $_ -like '*N/A*' }) | Should -BeNullOrEmpty
            }
        }
    }

    Context 'ConvertFrom-TikTokField' {

        It 'returns null for N/A, None, and empty string' {
            InModuleScope MediaProcessing {
                ConvertFrom-TikTokField -Value 'N/A'   | Should -BeNullOrEmpty
                ConvertFrom-TikTokField -Value 'None'  | Should -BeNullOrEmpty
                ConvertFrom-TikTokField -Value ''      | Should -BeNullOrEmpty
                ConvertFrom-TikTokField -Value $null   | Should -BeNullOrEmpty
                ConvertFrom-TikTokField -Value 'hello' | Should -Be 'hello'
            }
        }
    }

    Context 'ConvertTo-ExifDateString' {

        It 'converts TikTok date format to EXIF colon-separated format' {
            InModuleScope MediaProcessing {
                ConvertTo-ExifDateString -InputDate '2025-11-03 09:37:00'         | Should -Be '2025:11:03 09:37:00'
                ConvertTo-ExifDateString -InputDate '2024-01-15 14:30:00 UTC'     | Should -Be '2024:01:15 14:30:00'
                ConvertTo-ExifDateString -InputDate ''    | Should -BeNullOrEmpty
                ConvertTo-ExifDateString -InputDate $null | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Read-TikTokJson' {

        It 'returns correct userName, profilePhoto, and video count from a valid export JSON' {
            $stubJson = @'
{
  "Profile And Settings": {
    "Profile Info": {
      "ProfileMap": {
        "userName": "testuser",
        "profilePhoto": "https://example.com/photo.webp",
        "profileVideo": "None",
        "displayName": "Test User"
      }
    }
  },
  "Post": {
    "Posts": {
      "VideoList": [
        {
          "Date": "2024-03-15 12:00:00",
          "Link": "https://example.com/video1.mp4",
          "Likes": "42",
          "WhoCanView": "Everyone"
        },
        {
          "Date": "2024-04-01 09:30:00",
          "Link": "https://example.com/video2.mp4",
          "Likes": "7",
          "WhoCanView": "Only You"
        }
      ]
    }
  }
}
'@
            $jsonPath = Join-Path $TestDrive 'user_data_tiktok.json'
            [System.IO.File]::WriteAllText($jsonPath, $stubJson, [System.Text.Encoding]::UTF8)

            InModuleScope MediaProcessing -Parameters @{ JsonPath = $jsonPath } {
                param($JsonPath)
                $result = Read-TikTokJson -JsonPath $JsonPath
                $result.UserName     | Should -Be 'testuser'
                $result.VideoList    | Should -HaveCount 2
                $result.ProfilePhoto | Should -Not -BeNullOrEmpty
                $result.ProfileVideo | Should -BeNullOrEmpty
            }
        }
    }
}
