#Requires -Version 7.2
<# Downloads the detection models that the Analysis assembly embeds (NSFW, outfit, face) into OutputRoot.
   Each file is taken from the URL in the manifest and must match the manifest's SHA-256. #>
param(
    [Parameter(Mandatory)][string]$OutputRoot,
    [Parameter(Mandatory)][string]$Manifest
)

$ErrorActionPreference = 'Stop'

# Manifest name -> file name the assembly embeds as a resource.
$embedded = @{
    'nsfw'           = 'nsfw.onnx'
    'outfit'         = 'outfit.onnx'
    'face-detection' = 'face-detection.onnx'
}

try {
    $root = (New-Item -ItemType Directory -Force -Path $OutputRoot).FullName
    $models = (Get-Content -Raw -Path $Manifest | ConvertFrom-Json).models
    foreach ($model in $models | Where-Object { $embedded.ContainsKey($_.name) }) {
        $target = Join-Path $root $embedded[$model.name]
        if ((Test-Path -LiteralPath $target) -and (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash -eq $model.sha256) {
            continue
        }

        $part = "$target.part"
        Write-Host "Downloading $($model.name) from $($model.url)"
        Invoke-WebRequest -Uri $model.url -OutFile $part
        if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $model.sha256) {
            Remove-Item -LiteralPath $part -Force
            throw "The download of '$($model.name)' does not match its SHA-256 in the manifest."
        }

        Move-Item -LiteralPath $part -Destination $target -Force
    }
}
catch {
    Write-Host $_ -ForegroundColor Red
    if ([Environment]::GetCommandLineArgs() -notcontains '-NonInteractive') { Read-Host 'Press Enter to close' }
    exit 1
}
