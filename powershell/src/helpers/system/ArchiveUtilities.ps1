<#
.SYNOPSIS
    Helpers for working with ZIP archives.
.DESCRIPTION
    Utility functions for ZIP file inspection and size calculation.
    Moved here from RemoveZipDuplicates.ps1.
#>

function Measure-ZipUncompressedBytes {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ZipPath)
    Add-Type -AssemblyName 'System.IO.Compression.FileSystem'
    $total = [int64]0
    $zip   = $null
    try {
        $zip = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
        foreach ($entry in $zip.Entries) { $total += $entry.Length }
    }
    finally {
        if ($null -ne $zip) { $zip.Dispose() }
    }
    return $total
}
