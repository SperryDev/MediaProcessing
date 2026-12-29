<#
Example: Invoke-UnzipMedia_example.ps1
Demonstrates that `Invoke-UnzipMedia` is an internal helper and should not be called directly from user scripts.
Use `Repair-MediaFiles -Perf -SourcePath '<zip-folder-or-export>' -DestDir '<output-folder>'` to process zip-based exports instead.

Usage: .\Invoke-UnzipMedia_example.ps1 -Path 'C:\Downloads' -DestinationPath 'C:\Photos\Unzipped'
       .\Invoke-UnzipMedia_example.ps1 -RunBoth
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = ".",
    [Parameter(Mandatory = $false)][string]$DestinationPath = $null,
    [Parameter(Mandatory = $false)][switch]$RunBoth
)

$sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

Write-Output "Starting Invoke-UnzipMedia example (RunBoth: $RunBoth)"

$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$false -RequireExifTool:$false
if (-not $ok) { exit 1 }

if ($RunBoth) {
    Write-Output "This example is intentionally non-executable: Invoke-UnzipMedia is an internal helper."
    Write-Output "To process zip exports, use the public module entrypoint instead:"
    Write-Output "  Repair-MediaFiles -Perf -SourcePath $Path -DestDir <output-folder>"
    Write-Output "For example:"
    Write-Output "  Repair-MediaFiles -Perf -SourcePath 'C:\MyZipExport' -DestDir 'C:\MyPhotos'"
}
else {
    if (-not $DestinationPath) {
        Write-Output "Provide -DestinationPath when not using -RunBoth, or use -RunBoth for a self-contained demo."
        Write-Output "Usage: .\Invoke-UnzipMedia_example.ps1 -Path '<zips>' -DestinationPath '<dest>'"
        Write-Output "       .\Invoke-UnzipMedia_example.ps1 -RunBoth"
        exit 1
    }
    Write-Output "Invoke-UnzipMedia is an internal helper. Use Repair-MediaFiles -Perf instead."
    Write-Output "Example: Repair-MediaFiles -Perf -SourcePath $Path -DestDir $DestinationPath"
}

Write-Output "Done."


