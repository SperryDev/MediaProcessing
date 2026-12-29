@{
    # Script module or binary module file associated with this manifest.
    RootModule        = 'MediaProcessing.psm1'

    # Version number of this module.
    ModuleVersion     = '1.1.1.0'

    # ID used to uniquely identify this module
    GUID              = 'a8f7e3d2-9c4b-4a1e-8f6d-2c5b7a9e1f3d'

    # Author of this module
    Author            = 'Media Processing Scripts'

    # Company or vendor of this module
    CompanyName       = 'Unknown'

    # Copyright statement for this module
    Copyright         = '(c) 2026. All rights reserved.'

    # Description of the functionality provided by this module
    Description       = 'PowerShell module for organizing and normalizing media files (photos/videos) with EXIF metadata processing, file renaming, and Live Photo handling. Designed for processing 100,000+ files efficiently.'

    # Minimum version of the PowerShell engine required by this module
    PowerShellVersion = '7.2'

    FunctionsToExport = @('Repair-MediaFiles')
    AliasesToExport   = @()
    # Private data to pass to the module specified in RootModule/ModuleToProcess
    PrivateData       = @{
        PSData = @{
            Tags         = @('Media', 'EXIF', 'Photos', 'Videos', 'Metadata', 'Rename', 'LivePhotos')
            ProjectUri   = 'src/README.md'
            LicenseUri   = ''
            ReleaseNotes = 'Initial release with core media processing functionality; Added automatic video encoder selection for Convert-MovToMp4 and a runtime override `-VideoEncoderPreference` (auto-detects NVENC/QSV/HEVC; falls back to libx264). Unit tests added for encoder selection and override. Added `Process-Media` orchestration, example script, and updated docs (module version 1.1.0.0). Also exported `Remove-ZipDuplicates` in the module manifest and corrected the installer command listing.'
        }
    }
}
