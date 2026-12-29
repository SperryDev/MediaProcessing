# ---------------------------------------------------------------------------
# helpers\FaceDetection.ps1
#   Face detection helpers for the MediaProcessing pipeline.
# ---------------------------------------------------------------------------

function Test-FaceDetectionAvailable {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)][string]$ModelPath
    )

    if ([string]::IsNullOrWhiteSpace($ModelPath)) {
        $ModelPath = Get-FaceModelPath
    }

    if (-not [string]::IsNullOrWhiteSpace($ModelPath) -and -not (Test-Path -LiteralPath $ModelPath)) {
        return $false
    }

    if (Get-Command -Name python -ErrorAction SilentlyContinue) {
        return $true
    }

    if (Get-Command -Name Test-OnnxRuntimeAvailable -ErrorAction SilentlyContinue) {
        return Test-OnnxRuntimeAvailable -ModelPath $ModelPath
    }

    return $false
}

function Get-FaceDetectionResults {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ImagePath,
        [Parameter(Mandatory = $false)][string]$ModelPath,
        [Parameter(Mandatory = $false)][ValidateSet('auto','cpu','gpu')][string]$Provider = 'auto',
        [Parameter(Mandatory = $false)][double]$ConfidenceThreshold = 0.5
    )

    if (-not (Test-Path -LiteralPath $ImagePath)) {
        throw "Face detection input file '$ImagePath' not found."
    }

    $pythonCmd = Get-Command -Name python -ErrorAction SilentlyContinue
    if (-not $pythonCmd) {
        Write-Verbose 'FaceDetection: Python is not available on PATH. Skipping face detection.'
        return @()
    }

    $runner = Join-Path -Path $PSScriptRoot -ChildPath '..\..\tools\InferFaceTags.py'
    if (-not (Test-Path -LiteralPath $runner)) {
        Write-Verbose "FaceDetection: helper script '$runner' not found. Skipping face detection."
        return @()
    }

    $inputFile = [System.IO.Path]::Combine($env:TEMP, "face_detect_input_${PID}_$([guid]::NewGuid().ToString('N')).json")
    try {
        $paths = @($ImagePath)
        $paths | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $inputFile -Encoding UTF8

        $pythonArgs = @(
            $runner,
            '--input-file', $inputFile,
            '--provider', $Provider,
            '--confidence-threshold', "$ConfidenceThreshold"
        )
        if (-not [string]::IsNullOrWhiteSpace($ModelPath)) {
            $pythonArgs += @('--model-path', $ModelPath)
        }

        $output = & $pythonCmd.Source @pythonArgs 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Verbose "FaceDetection: Python helper failed: $([string]::Join('`n', $output))"
            return @()
        }

        $json = [string]::Join('`n', $output)
        return $json | ConvertFrom-Json
    }
    catch {
        Write-Verbose "FaceDetection: failed to run helper: $($_.Exception.Message)"
        return @()
    }
    finally {
        if (Test-Path -LiteralPath $inputFile) {
            Remove-Item -LiteralPath $inputFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Write-FaceRegionsToExif {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Record,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Regions
    )

    if (-not $Regions -or $Regions.Count -eq 0) {
        return
    }

    $validRegions = [System.Collections.ArrayList]::new()
    foreach ($r in $Regions) {
        if ($null -eq $r) { continue }
        [void]$validRegions.Add([ordered]@{
            x = $r.x
            y = $r.y
            w = $r.w
            h = $r.h
        })
    }

    if ($validRegions.Count -eq 0) { return }

    Set-PendingMeta -Record $Record -Fields ([ordered]@{
        'XMP-mwg-rs:Regions' = $validRegions.ToArray()
    })
}

function Get-FaceModelPath {
    [CmdletBinding()]
    param()

    $settings = Get-GlobalSettings
    if ($null -eq $settings) { return $null }

    $aiModels = if ($settings.PSObject.Properties.Name -contains 'ai' -and $null -ne $settings.ai -and
                    $settings.ai.PSObject.Properties.Name -contains 'models') { $settings.ai.models } else { $null }
    if ($null -eq $aiModels -or -not ($aiModels.PSObject.Properties.Name -contains 'faceDetection') -or $null -eq $aiModels.faceDetection) {
        return $null
    }
    if (-not ($aiModels.faceDetection.PSObject.Properties.Name -contains 'modelPath')) {
        return $null
    }
    return $aiModels.faceDetection.modelPath
}
