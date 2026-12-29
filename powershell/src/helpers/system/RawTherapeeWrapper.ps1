<#
.SYNOPSIS
    RawTherapee CLI wrapper functions: availability check and invocation.
.DESCRIPTION
    Extracted from CommonFunctions.ps1 to co-locate the RawTherapee tool wrapper with its
    availability check. No function renames — all signatures are identical.
#>

<#
.SYNOPSIS
    Checks whether RawTherapee CLI (rawtherapee-cli) is available on PATH or in known install
    locations. When found outside PATH the directory is added to $env:Path for the current session.
.EXAMPLE
    Test-RawTherapeeAvailable
.OUTPUTS
    System.Boolean
#>
function Test-RawTherapeeAvailable {
    # Fast path — already on PATH as an executable, not the module function.
    if (Get-Command rawTherapee-cli -ErrorAction SilentlyContinue -CommandType Application) { return $true }

    # Probe well-known install directories (winget / choco / manual installs).
    # RawTherapee installers place the CLI under a version-numbered subdirectory
    # (e.g. C:\Program Files\RawTherapee\5.12\), so also scan one level of
    # subdirectories within each root.
    $knownRoots = @(
        "$env:ProgramFiles\RawTherapee"
        "${env:ProgramFiles(x86)}\RawTherapee"
    )
    $knownDirs = [System.Collections.Generic.List[string]]::new()
    foreach ($root in $knownRoots) {
        $knownDirs.Add($root)
        $knownDirs.Add("$root\bin")
        if (Test-Path -LiteralPath $root) {
            foreach ($sub in (Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue)) {
                $knownDirs.Add($sub.FullName)
                $knownDirs.Add("$($sub.FullName)\bin")
            }
        }
    }
    foreach ($d in $knownDirs) {
        $exe = Join-Path $d 'rawtherapee-cli.exe'
        if (Test-Path -LiteralPath $exe) {
            # Add to session PATH so subsequent Get-Command calls succeed
            $env:Path = "$d;$env:Path"
            Write-Verbose "[Test-RawTherapeeAvailable] Found rawtherapee-cli at $exe — added $d to session PATH"
            return $true
        }
    }

    return $false
}

function rawTherapee-cli {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments = $true)]
        [object[]]$Args
    )

    $exe = Get-Command 'rawtherapee-cli.exe' -ErrorAction SilentlyContinue -CommandType Application
    if ($null -eq $exe) {
        $exe = Get-Command 'rawtherapee-cli' -ErrorAction SilentlyContinue -CommandType Application
    }
    if ($null -eq $exe) {
        throw 'rawTherapee-cli executable not found.'
    }

    & $exe.Source @Args
}

function Invoke-RawTherapee {
    <#
    .SYNOPSIS
        Wrapper around the RawTherapee CLI that returns a structured result (ExitCode + Output).
    .PARAMETER Args
        Argument array passed directly to the rawtherapee-cli executable.
    .PARAMETER ThreadCount
        Number of threads for OMP_NUM_THREADS. Defaults to ProcessorCount when 0.
    .OUTPUTS
        PSCustomObject { ExitCode, Output }
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Args,
        [Parameter(Mandatory = $false)][int]$ThreadCount = 0
    )
    Write-Verbose "[Invoke-RawTherapee] module-level implementation called"
    $threads = if ($ThreadCount -gt 0) { $ThreadCount } else { [Math]::Max([System.Environment]::ProcessorCount - 2, 1) }
    $savedOmp = $env:OMP_NUM_THREADS
    $env:OMP_NUM_THREADS = "$threads"
    try {
        try {
            $output = & rawTherapee-cli @Args 2>&1
            $exit = $LASTEXITCODE
        }
        catch [System.Management.Automation.CommandNotFoundException] {
            $rtCmd = Get-Command -Name rawTherapee-cli -ErrorAction SilentlyContinue -CommandType Application
            if ($null -ne $rtCmd) {
                $output = & $rtCmd.Source @Args 2>&1
                $exit = $LASTEXITCODE
            }
            else {
                throw
            }
        }
    }
    catch {
        $output = @($_.Exception.Message)
        $exit = 1
    }
    finally {
        $env:OMP_NUM_THREADS = $savedOmp
    }
    return [pscustomobject]@{ ExitCode = $exit; Output = $output }
}
