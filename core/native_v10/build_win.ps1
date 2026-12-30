$ErrorActionPreference = "Stop"
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (Get-Command cl.exe -ErrorAction SilentlyContinue) {
    $tempDir = Join-Path $env:TEMP ("rmuc-v10-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tempDir | Out-Null
    Push-Location -LiteralPath $tempDir
    try {
        & cl.exe /nologo /O2 /std:c++17 /utf-8 /EHsc /openmp /LD "$dir\rmuc_spatial_v10.cpp" /Fe:rmuc_spatial_v10.dll
        if ($LASTEXITCODE -ne 0) { throw "MSVC build failed" }
        Copy-Item -LiteralPath .\rmuc_spatial_v10.dll -Destination $dir -Force
    } finally {
        Pop-Location
    }
    return
}
$gpp = "C:\mingw64\bin\g++.exe"
if (-not (Test-Path $gpp)) { $gpp = "g++" }
& $gpp -std=c++17 -O3 -fopenmp -shared "$dir\rmuc_spatial_v10.cpp" -o "$dir\rmuc_spatial_v10.dll"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "Built $dir\rmuc_spatial_v10.dll"
