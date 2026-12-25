param(
    [string]$V10Dir = "D:\RM-Predator\core\pretrained\v15_rmuc2027_real"
)
$ErrorActionPreference = "Stop"
$env:KMP_DUPLICATE_LIB_OK = "TRUE"
$simRoot = Split-Path -Parent $PSScriptRoot
$godotExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64_console.exe"
if (-not (Test-Path $godotExe)) {
    $godotExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64.exe"
}
$bridgePy = Join-Path $simRoot "bridges\rl_sentry_bridge.py"
$pythonExe = "D:\anaconda\python.exe"
if (-not (Test-Path $pythonExe)) { $pythonExe = "python" }

Write-Host "[1/2] Starting RL ONNX Bridge ($V10Dir) on 127.0.0.1:19827 ..."
$bridgeProc = Start-Process -FilePath $pythonExe -ArgumentList @($bridgePy, "--v10-dir", $V10Dir) -PassThru -WindowStyle Minimized
Start-Sleep -Seconds 2

Write-Host "[2/2] Launching Godot 4.3 3D Arena Simulator ..."
try {
    & $godotExe --path $simRoot
} finally {
    if ($bridgeProc -and -not $bridgeProc.HasExited) {
        Stop-Process -Id $bridgeProc.Id -Force -ErrorAction SilentlyContinue
    }
}
