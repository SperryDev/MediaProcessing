<#
Example: Sync-FileDates_example.ps1 (test-data copy)
Synchronizes filesystem timestamps to EXIF dates using `Repair-MediaFiles -Perf -Step Sync` for integration tests.
#>
param(
    [Parameter(Mandatory = $false)][string]$Path = "."
)

$sanityPath = Join-Path $PSScriptRoot '..\..\examples\sanity-checks.ps1'
if (Test-Path -LiteralPath $sanityPath) { . $sanityPath }

Repair-MediaFiles -Perf -Step Sync -SourcePath $Path

