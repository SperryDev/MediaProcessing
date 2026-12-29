function Assert-IntegrationPrerequisite {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Check,
        [Parameter(Mandatory = $true)][string]$InstallHint
    )

    try {
        $result = & $Check
    }
    catch {
        $result = $false
    }

    if (-not $result) {
        throw "Integration prerequisite '$Name' not met. $InstallHint"
    }
}
