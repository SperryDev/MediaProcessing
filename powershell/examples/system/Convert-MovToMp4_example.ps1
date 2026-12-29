<#
Example: Convert-MovToMp4_example.ps1
Demonstrates converting MOV files to MP4 using `Repair-MediaFiles -Perf -Step Convert`.
Usage: .\Convert-MovToMp4_example.ps1 -Path 'C:\MyPhotos' -DeleteOriginal:$false

Examples:
    # Convert MOVs in the folder and keep originals
    .\Convert-MovToMp4_example.ps1 -Path 'C:\MyPhotos' -DeleteOriginal:$false

    # If you already have a JSON batch, run the module directly via the public API:
    Repair-MediaFiles -Perf -Step Convert -SourcePath 'C:\MyPhotos'
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = ".",
    [Parameter(Mandatory = $false)][switch]$DeleteOriginal
)

$sanityPath = Join-Path $PSScriptRoot '..\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

Write-Output "Starting Convert MOV example for path: $Path"


$ok = Ensure-ExamplePrereqs -Path $Path -RequireFFmpeg:$true -RequireExifTool:$false
if (-not $ok) { exit 1 }

# warn about any zero-byte MOVs in the target folder; we don't abort but
# users frequently hit this when running against the test-data tree where a
# placeholder MOV exists.  To avoid an ffmpeg error the example will remove
# any zero-size files after warning.
try {
    $bad = Get-ChildItem -LiteralPath $Path -Filter '*.mov' -Recurse -ErrorAction SilentlyContinue |
    Where-Object { $_.Length -eq 0 }
    if ($bad) {
        Write-Warning "Found zero-byte MOV in path: $($bad[0].FullName)"
        try {
            $bad | Remove-Item -Force -ErrorAction SilentlyContinue
            Write-Verbose "Removed $($bad.Count) empty MOV file(s)"
        }
        catch {
            Write-Warning "Unable to delete zero-byte MOV(s): $($_.Exception.Message)"
        }
    }
}
catch {
    Write-Verbose "Convert example: failed scanning for empty MOVs: $($_.Exception.Message)"
}

$res = Repair-MediaFiles -Perf -Step Convert -SourcePath $Path -DeleteOriginal:$DeleteOriginal
Write-Output "Conversion summary: $($res | Out-String)"
if ($res.BatchJsonPath) { Write-Output "Batch JSON path: $($res.BatchJsonPath)" }
Write-Output "Done."


