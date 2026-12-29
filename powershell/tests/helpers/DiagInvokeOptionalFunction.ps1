<#
.SYNOPSIS
    Diagnostic helper to inspect visibility and invocation of functions across scopes for debugging Invoke-OptionalFunction.
.DESCRIPTION
    Use this script to reproduce and inspect how functions are discovered and invoked:
    - Module-scoped functions (Function:\<Module>\Name)
    - Global functions (function global:Name)
    - Nested scriptblock functions (function defined within a scriptblock/It block)

    It returns a PSCustomObject summarizing visibility and invocation results so tests can skip or surface issues deterministically.
.EXAMPLE
    # Run interactively
    .\DiagInvokeOptionalFunction.ps1 -FunctionName 'Temp-TestFn' -CreateModuleScoped -CreateGlobal -Verbose

    # From Pester test: dot-source and call
    . "$PSScriptRoot/DiagInvokeOptionalFunction.ps1"; Invoke-DiagInvokeOptionalFunction -FunctionName 'Temp-TestFn'
#>

function Invoke-DiagInvokeOptionalFunction {
    [CmdletBinding()]
    param(
        [Parameter()][string]$ModuleName = 'MediaProcessing',
        [Parameter()][string]$FunctionName = 'Diag-TestFn',
        [Parameter()][switch]$CreateModuleScoped,
        [Parameter()][switch]$CreateGlobal,
        [Parameter()][switch]$CreateNested,
        [Parameter()][switch]$KeepArtifacts
    )

    $result = [ordered]@{
        ModuleName = $ModuleName
        FunctionName = $FunctionName
        FunctionDriveMatches = @()
        ModuleScopedVisible = $false
        ModuleScopedInvoke = $null
        GlobalInvoke = $null
        NestedInvoke = $null
        Notes = [System.Collections.ArrayList]::new()
    }

    try {
        # Prepare: ensure module loaded if possible
        if (Get-Module -Name $ModuleName -ListAvailable -ErrorAction SilentlyContinue) {
            try { Import-Module -Name $ModuleName -Force -ErrorAction Stop } catch { $null = $_; [void]$result.Notes.Add(("Failed to import module {0}: {1}" -f $ModuleName, $_.Exception.Message)) }
        }

        # Ensure clean state
        $modPath = "Function:\$ModuleName\$FunctionName"
        if (Test-Path -Path $modPath) { Remove-Item -LiteralPath $modPath -ErrorAction SilentlyContinue }
        if (Test-Path -Path ("Function:\$FunctionName")) { Remove-Item -LiteralPath ("Function:\$FunctionName") -ErrorAction SilentlyContinue }

        # Create module-scoped function if requested
        if ($CreateModuleScoped) {
            try {
                New-Item -Path $modPath -Value { return "module:$($FunctionName)" } -Force | Out-Null
                [void]$result.Notes.Add("Created module-scoped function at $modPath")
            }
            catch { [void]$result.Notes.Add("Failed to create module-scoped function: $($_.Exception.Message)") }
        }

        # Create global function if requested
        if ($CreateGlobal) {
            try {
                Set-Item -Path Function:\Global:$FunctionName -Value { return "global:$($FunctionName)" } -Force
                [void]$result.Notes.Add("Created global function global:$FunctionName")
            }
            catch { [void]$result.Notes.Add("Failed to create global function: $($_.Exception.Message)") }
        }

        # Discover via Function: drive
        try {
            $matchItems = Get-ChildItem -Path Function: -ErrorAction SilentlyContinue | Where-Object { $_.Name -match ("\\$FunctionName$") }
            $result.FunctionDriveMatches = if ($matchItems) { $matchItems | ForEach-Object { $_.Name } } else { @() }
            $result.ModuleScopedVisible = ($matchItems.Count -gt 0)
        } catch { [void]$result.Notes.Add("Function: drive inspection failed: $($_.Exception.Message)") }

        # Attempt module-scoped invocation via Invoke-OptionalFunction
        try { $result.ModuleScopedInvoke = Invoke-OptionalFunction -FunctionName $FunctionName } catch { [void]$result.Notes.Add("Invoke-OptionalFunction (module) threw: $($_.Exception.Message)") }

        # Attempt direct global invocation
        try { if (Get-Command -Name $FunctionName -ErrorAction SilentlyContinue) { $result.GlobalInvoke = & $FunctionName } } catch { [void]$result.Notes.Add("Direct global invocation failed: $($_.Exception.Message)") }

        # Nested scriptblock test (create a temporary function in the nested scope)
        if ($CreateNested) {
            & {
                $fnName = $FunctionName
                $path = "Function:\$fnName"
                try {
                    New-Item -Path $path -Value { return ("nested:{0}" -f $fnName) } -Force | Out-Null
                    try { $nv = Invoke-OptionalFunction -FunctionName $fnName ; $result.NestedInvoke = $nv } catch { [void]$result.Notes.Add(("Nested invocation threw: {0}" -f $_.Exception.Message)) }
                }
                finally { if (Test-Path -Path $path) { Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue } }
            }
        }

        # If none of the creation flags set, still return discovery and attempt invocation so it can be used to inspect environment
    }
    finally {
        if (-not $KeepArtifacts) {
            try { if (Test-Path -Path $modPath) { Remove-Item -LiteralPath $modPath -ErrorAction SilentlyContinue } } catch { Write-Verbose "DiagInvokeOptionalFunction: cleanup ignored: $($_.Exception.Message)" }
            try { if (Test-Path -Path ("Function:\$FunctionName")) { Remove-Item -LiteralPath ("Function:\$FunctionName") -ErrorAction SilentlyContinue } } catch { Write-Verbose "DiagInvokeOptionalFunction: cleanup ignored: $($_.Exception.Message)" }
        }
    }

    $psobj = [pscustomobject]$result
    if ($PSBoundParameters.ContainsKey('Verbose')) { Write-Verbose ($psobj | Format-List -Force | Out-String) }
    return $psobj
}

if ($MyInvocation.InvocationName -eq '.') { return } # when dot-sourced do not auto-run

# When executed directly, run a demo
if ($PSCommandPath -and $PSCommandPath -eq $MyInvocation.MyCommand.Path) {
    $out = Invoke-DiagInvokeOptionalFunction -CreateModuleScoped -CreateGlobal -CreateNested -KeepArtifacts -Verbose
    Write-Output "Diagnostics complete. Summary:"
    Write-Output ($out | Format-List -Force | Out-String)
    Write-Output "(Artifacts kept - you may remove Function:\$($out.ModuleName)\$($out.FunctionName) and Function:\$($out.FunctionName) when done.)"
}
