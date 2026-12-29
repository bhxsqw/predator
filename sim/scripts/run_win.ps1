param([switch]$Desktop)

$ErrorActionPreference = "Stop"
$env:KMP_DUPLICATE_LIB_OK = "TRUE"
$simRoot = Split-Path -Parent $PSScriptRoot
if (-not (Test-Path -LiteralPath (Join-Path $simRoot "project.godot") -PathType Leaf)) {
    throw "Godot project not found under $simRoot"
}
$guiExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64.exe"
$consoleExe = Join-Path $simRoot "tools\Godot_v4.3-stable_win64_console.exe"
if (-not (Test-Path -LiteralPath $guiExe -PathType Leaf)) {
    throw "Godot 4.3 executable not found under $simRoot\tools"
}

if ($Desktop) {
    # Reuse this checkout's game window so a second copy won't compete for bridge ports.
    $game = Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($guiExe)) -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -eq $guiExe -and $_.MainWindowTitle -like "Predator 3D Tactical Arena*" } |
        Select-Object -First 1
    if ($game) {
        $shell = New-Object -ComObject WScript.Shell
        [void]$shell.AppActivate([int]$game.Id)
        return
    }
    Start-Process -FilePath $guiExe -WorkingDirectory $simRoot -ArgumentList @('--path', ('"' + $simRoot + '"')) -WindowStyle Normal
    return
}

# Keep console output available for developers running the PowerShell script directly.
$godotExe = if (Test-Path -LiteralPath $consoleExe -PathType Leaf) { $consoleExe } else { $guiExe }
Write-Host "Launching Godot 4.3 3D Arena Simulator from $simRoot ..."
& $godotExe --path $simRoot
