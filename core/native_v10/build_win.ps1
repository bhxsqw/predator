$ErrorActionPreference = "Stop"
$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$gpp = "C:\mingw64\bin\g++.exe"
if (-not (Test-Path $gpp)) { $gpp = "g++" }
& $gpp -O3 -fopenmp -shared "$dir\rmuc_spatial_v10.cpp" -o "$dir\rmuc_spatial_v10.dll"
if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
Write-Host "Built $dir\rmuc_spatial_v10.dll"
