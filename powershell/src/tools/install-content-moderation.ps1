[CmdletBinding()]
param()

function Get-PythonCommand {
    $python = Get-Command python -ErrorAction SilentlyContinue
    if ($null -ne $python) { return $python.Source }
    $py = Get-Command py -ErrorAction SilentlyContinue
    if ($null -ne $py) { return $py.Source }
    return $null
}

$pythonCommand = Get-PythonCommand
if (-not $pythonCommand) {
    throw 'Python executable was not found in PATH. Install Python 3.10+ and retry.'
}

$globalSettings = $null
if (Get-Command -Name Get-GlobalSettings -ErrorAction SilentlyContinue) {
    $globalSettings = Get-GlobalSettings
}
$gpuVendor = if ($null -ne $globalSettings -and $null -ne $globalSettings.gpu -and $globalSettings.gpu.PSObject.Properties.Name -contains 'gpuVendor') {
    [string]$globalSettings.gpu.gpuVendor
}
else {
    'unknown'
}

$provider = if ($gpuVendor -eq 'NVIDIA') { 'gpu' } else { 'cpu' }
Write-Output "Content moderation install: selected provider '$provider' based on GPU vendor '$gpuVendor'."

$packages = @('numpy', 'Pillow', 'nudenet')
if ($provider -eq 'gpu') {
    $packages += 'onnxruntime-gpu'
}
else {
    $packages += 'onnxruntime'
}

try {
    & $pythonCommand -m pip install --upgrade pip 2>&1 | Write-Output
    & $pythonCommand -m pip install $packages 2>&1 | Write-Output
}
catch {
    throw "install-content-moderation failed: $($_.Exception.Message)"
}
