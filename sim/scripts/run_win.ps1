$ErrorActionPreference = "Stop"
$env:KMP_DUPLICATE_LIB_OK = "TRUE"
$simRoot = Split-Path -Parent $PSScriptRoot
$godotExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64_console.exe"
if (-not (Test-Path $godotExe)) {
    $godotExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64.exe"
}
if (-not (Test-Path $godotExe)) {
    throw "Godot 4.3 executable not found under $simRoot\tools"
}
Write-Host "Launching Godot 4.3 3D Arena Simulator from $simRoot ..."
& $godotExe --path $simRoot
