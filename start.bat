@echo off
setlocal
rem Run from either the repository root or the folder containing predator.
set "RUNNER=%~dp0sim\scripts\run_win.ps1"
if not exist "%RUNNER%" set "RUNNER=%~dp0predator\sim\scripts\run_win.ps1"
if not exist "%RUNNER%" (
    echo Could not find the simulator launcher at "%RUNNER%"
    pause
    exit /b 1
)
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%RUNNER%" -Desktop
if errorlevel 1 (
    pause
    exit /b 1
)
exit /b 0
