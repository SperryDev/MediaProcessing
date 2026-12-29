function Ensure-ImDiskTestStubs {
    [CmdletBinding(SupportsShouldProcess=$true)]
    <#
    Ensures deterministic imdisk / AWE helper stubs are present in the session so
    tests do not call the real imdisk executable or depend on Pester's module-scoped
    mock visibility. Safe to call repeatedly.
    #>
    param()

    # Module-scoped helpers (preferred by implementation)
    # (AWE helpers removed) Module/test stubs no longer create SeLock/AWE helpers; only imdisk stubs are provided


    # Initialize stub-hit marker for test visibility
    $script:ImDiskTestStubHit = $false
    if (-not (Get-ChildItem Function: | Where-Object { $_.Name -match 'imdisk$' })) {
        if ($PSCmdlet.ShouldProcess('Function:\imdisk','Create stub')) {
            New-Item -Path Function:\imdisk -Value {
                # Mark that the stub was used in this session
                $script:ImDiskTestStubHit = $true
                # Use automatic $args for maximum compatibility with Invoke-ImDisk calls
                if ($args -contains '-a') { "Created device: R:"; return }
                if ($args -contains '-l') { "Device: R: backing: physical memory"; return }
                if ($args -contains '-D') { "removed"; return }
                return $null
            } -Force | Out-Null
        }
    }

    return $true
}

function Remove-ImDiskTestStubs {
    [CmdletBinding(SupportsShouldProcess=$true)]
    <# Cleanup helper stubs created by Ensure-ImDiskTestStubs (best-effort) #>
    param()
    if ($PSCmdlet.ShouldProcess('Function:\imdisk','Remove stub')) { Remove-Item -Path Function:\imdisk -ErrorAction SilentlyContinue }
    # Clear stub-hit marker
    $script:ImDiskTestStubHit = $false
    return $true
}
