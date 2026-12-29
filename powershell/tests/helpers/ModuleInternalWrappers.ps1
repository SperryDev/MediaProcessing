# Helpers for tests that need to call internal module functions not exposed by the public API.
# Each wrapper forwards named parameters into the MediaProcessing module scope.

function global:Resolve-FlatDestinationPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$DestRoot,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    $params = [ordered]@{
        DestRoot = $DestRoot
        FileName = $FileName
    }

    InModuleScope MediaProcessing -Parameters $params {
        Resolve-FlatDestinationPath -DestRoot $DestRoot -FileName $FileName
    }
}

function global:Get-MediaFilePrefix {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][ValidateSet('image','video')][string]$FileType,
        [Parameter(Mandatory = $false)][string]$Extension = '',
        [Parameter(Mandatory = $false)][string]$Source = '',
        [Parameter(Mandatory = $false)][string]$Make = '',
        [Parameter(Mandatory = $false)]$Software = $null,
        [Parameter(Mandatory = $false)][string]$CaptureMode = ''
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Get-MediaFilePrefix @moduleParams
    }
}

function global:Convert-MovToMp4 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$SkipInternalCopy
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Convert-MovToMp4 @moduleParams
    }
}

function global:Convert-RawToDng {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$SkipPassthrough
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Convert-RawToDng @moduleParams
    }
}

function global:Convert-StillMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$DeleteOriginal,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit,
        [Parameter(Mandatory = $false)][int]$JpegQuality,
        [Parameter(Mandatory = $false)][switch]$SkipJpegReencode,
        [Parameter(Mandatory = $false)][switch]$SkipWebPReencode,
        [Parameter(Mandatory = $false)][switch]$SkipPngReencode,
        [Parameter(Mandatory = $false)][switch]$SkipBmpReencode,
        [Parameter(Mandatory = $false)][switch]$SkipTiffReencode,
        [Parameter(Mandatory = $false)][switch]$SkipRawConvert,
        [Parameter(Mandatory = $false)][switch]$SkipHeicConvert,
        [Parameter(Mandatory = $false)][int]$RawJpegQuality,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$SkipPassthrough
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Convert-StillMedia @moduleParams
    }
}

function global:Detect-NsfwImages {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$FrameTempPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Detect-NsfwImages @moduleParams
    }
}

function global:Find-MediaDuplicates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $false)][string]$ExistingHashes
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Find-MediaDuplicates @moduleParams
    }
}

function global:Find-NearDuplicates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder,
        [Parameter(Mandatory = $false)][int]$HammingThreshold,
        [Parameter(Mandatory = $false)][double]$HistogramCorrelationMin,
        [Parameter(Mandatory = $false)][int]$LargeBucketThreshold,
        [Parameter(Mandatory = $false)][switch]$DisableParallel
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Find-NearDuplicates @moduleParams
    }
}

function global:Sync-StackMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Sync-StackMetadata @moduleParams
    }
}

function global:Get-GpsPointsFromBatchJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Get-GpsPointsFromBatchJson @moduleParams
    }
}

function global:Start-GeoPreClusterJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][string]$ModulePath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Start-GeoPreClusterJob @moduleParams
    }
}

function global:Wait-GeoPreClusterJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][object]$Job
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Wait-GeoPreClusterJob @moduleParams
    }
}

function global:Get-LibraryDuplicatesOfGallery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$GalleryBatchJsonPath,
        [Parameter(Mandatory = $true)][string]$LibraryBatchJsonPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Get-LibraryDuplicatesOfGallery @moduleParams
    }
}

function global:Move-GalleryDuplicatesFromLibrary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$LibraryBatchJsonPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$DuplicateMatches,
        [Parameter(Mandatory = $false)][string]$DuplicatesFolder = 'Duplicates',
        [Parameter(Mandatory = $false)][string]$GalleryBatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$SubGalleryWins
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Move-GalleryDuplicatesFromLibrary @moduleParams
    }
}

function global:Rename-Photos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][int]$ImageSeqDigits,
        [Parameter(Mandatory = $false)][string]$Path
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Rename-Photos @moduleParams
    }
}

function global:Rename-Videos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][int]$VideoSeqDigits,
        [Parameter(Mandatory = $false)][string]$Path
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Rename-Videos @moduleParams
    }
}

function global:Rename-Screenshots {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][int]$ImageSeqDigits,
        [Parameter(Mandatory = $false)][string]$Path
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Rename-Screenshots @moduleParams
    }
}

function global:Rename-LivePhotos {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][string]$Path
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Rename-LivePhotos @moduleParams
    }
}

function global:Repair-ExifMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-ExifMetadata @moduleParams
    }
}

function global:Repair-FileExtensions {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-FileExtensions @moduleParams
    }
}

function global:Test-DefenderAvailable {
    [CmdletBinding()]
    param()

    $params = [ordered]@{
    }

    InModuleScope MediaProcessing -Parameters $params {
        Test-DefenderAvailable
    }
}

function global:Invoke-DefenderScan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ScanPath
    )

    $params = [ordered]@{
        ScanPath = $ScanPath
    }

    InModuleScope MediaProcessing -Parameters $params {
        Invoke-DefenderScan -ScanPath $ScanPath
    }
}

function global:Invoke-UnzipMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$DestinationPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Invoke-UnzipMedia @moduleParams
    }
}

function global:Add-EmbeddedThumbnail {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][int]$MaxSize,
        [Parameter(Mandatory = $false)][int]$JpegQuality,
        [Parameter(Mandatory = $false)][switch]$Force,
        [Parameter(Mandatory = $false)][int]$ThrottleLimit,
        [Parameter(Mandatory = $false)][object]$GpuSettings
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Add-EmbeddedThumbnail @moduleParams
    }
}

function global:Read-BatchChunkMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$BatchJsonPath,
        [Parameter(Mandatory = $true)][object[]]$Files,
        [Parameter(Mandatory = $false)][object]$Batch
    )

    $params = [ordered]@{
        BatchJsonPath = $BatchJsonPath
        Files = $Files
        Batch = $Batch
    }

    InModuleScope MediaProcessing -Parameters $params {
        Read-BatchChunkMetadata -BatchJsonPath $BatchJsonPath -Files $Files -Batch $Batch
    }
}

function global:Initialize-ProcessingLogging {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][object]$Logging
    )

    $params = [ordered]@{
        BatchJsonPath = $BatchJsonPath
        BasePath = $BasePath
        Logging = $Logging
    }

    InModuleScope MediaProcessing -Parameters $params {
        Initialize-ProcessingLogging -BatchJsonPath $BatchJsonPath -BasePath $BasePath -Logging $Logging
    }
}

function global:Write-ProcessingLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$EventType,
        [Parameter(Mandatory = $true)][string]$Function,
        [string]$Message,
        [int]$StepIndex,
        [int]$StepTotal,
        [int]$BatchIndex,
        [int]$BatchTotal,
        [string]$FileName,
        [string]$Action,
        [string]$Outcome,
        [string]$Reason,
        [string]$Signal
    )

    $params = [ordered]@{
        Level = $Level
        EventType = $EventType
        Function = $Function
        Message = $Message
        StepIndex = $StepIndex
        StepTotal = $StepTotal
        BatchIndex = $BatchIndex
        BatchTotal = $BatchTotal
        FileName = $FileName
        Action = $Action
        Outcome = $Outcome
        Reason = $Reason
        Signal = $Signal
    }

    InModuleScope MediaProcessing -Parameters $params {
        Write-ProcessingLog -Level $Level -EventType $EventType -Function $Function -Message $Message -StepIndex $StepIndex -StepTotal $StepTotal -BatchIndex $BatchIndex -BatchTotal $BatchTotal -FileName $FileName -Action $Action -Outcome $Outcome -Reason $Reason -Signal $Signal
    }
}

function global:Write-CleanMediaSummaryBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][pscustomobject]$Stats
    )

    $params = [ordered]@{
        Title = $Title
        Stats = $Stats
    }

    InModuleScope MediaProcessing -Parameters $params {
        Write-CleanMediaSummaryBlock -Title $Title -Stats $Stats
    }
}

function global:Write-MediaMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path = '.',
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][bool]$BuildSidecar = $true,
        [Parameter(Mandatory = $false)][string]$SidecarFormat = ''
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Write-MediaMetadata @moduleParams
    }
}

function global:Sync-FileDates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$BasePath,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath,
        [Parameter(Mandatory = $false)][switch]$VerboseSwitch
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Sync-FileDates @moduleParams
    }
}

function global:Check-Integrity {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$Path,
        [Parameter(Mandatory = $false)][string]$CorruptFolder,
        [Parameter(Mandatory = $false)][string]$BatchJsonPath
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Check-Integrity @moduleParams
    }
}

function global:Repair-GalleryMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath = '.',
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][string]$GalleryName,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-GalleryMedia @moduleParams
    }
}

function global:Repair-SnapchatMetadata {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$SkipGeocoding,
        [Parameter(Mandatory = $false)][switch]$SkipDedup,
        [Parameter(Mandatory = $false)][switch]$SkipIntegrity,
        [Parameter(Mandatory = $false)][switch]$SkipJpegReencode,
        [Parameter(Mandatory = $false)][switch]$SkipWebPReencode,
        [Parameter(Mandatory = $false)][switch]$SkipPngReencode,
        [Parameter(Mandatory = $false)][switch]$SkipThumbnails,
        [Parameter(Mandatory = $false)][string]$TempPath,
        [Parameter(Mandatory = $false)][string[]]$VideoEncoderPreference,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-SnapchatMetadata @moduleParams
    }
}

function global:Repair-TikTokMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$JsonPath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-TikTokMedia @moduleParams
    }
}

function global:Repair-InstagramMedia {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$SourcePath,
        [Parameter(Mandatory = $false)][string]$DestDir,
        [Parameter(Mandatory = $false)][switch]$Perf
    )

    $moduleParams = [ordered]@{}
    foreach ($key in $PSBoundParameters.Keys) {
        $moduleParams[$key] = $PSBoundParameters[$key]
    }

    InModuleScope MediaProcessing -Parameters @{ moduleParams = $moduleParams } {
        Repair-InstagramMedia @moduleParams
    }
}
