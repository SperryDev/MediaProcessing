#Requires -Version 7.2
<# Writes the files under a folder, with their hashes and metadata, as the JSON the golden comparer reads. #>
param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$SnapshotPath,
    # The module's own run state and logs, which differ on every run and are not library output.
    [string]$Exclude = '^(batches|logs|error_reports)/|^(choco-packages|nuget-packages)\.json$|^requirements\.txt$|(^|/)MediaProcessing-Batch[^/]*\.json$'
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true

try {
    $root = (Resolve-Path -LiteralPath $Path).Path
    # One exiftool call for the whole tree. File system groups differ on every run, so they are left out.
    $rows = exiftool -json -r -G1 -n -charset filename=utf8 --System:all --ExifTool:all $root | ConvertFrom-Json -AsHashtable
    $metadata = @{}
    foreach ($row in $rows) { $metadata[[IO.Path]::GetFullPath($row['SourceFile'])] = $row }

    $files = foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File | Sort-Object FullName) {
        $relative = [IO.Path]::GetRelativePath($root, $file.FullName).Replace('\', '/')
        if ($relative -match $Exclude) { continue }
        $fields = [ordered]@{}
        $row = $metadata[$file.FullName]
        if ($row) {
            foreach ($key in $row.Keys | Where-Object { $_ -ne 'SourceFile' } | Sort-Object) {
                $fields[$key] = [string](@($row[$key]) -join '; ')
            }
        }
        [ordered]@{
            path        = $relative
            contentHash = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
            fields      = $fields
        }
    }

    [ordered]@{ files = @($files) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $SnapshotPath -Encoding utf8
}
catch {
    Write-Error $_ -ErrorAction Continue
    $null = Read-Host 'Press Enter to close'
    exit 1
}
