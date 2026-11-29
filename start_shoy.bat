@echo off
setlocal EnableExtensions
title shoy
set "SCRIPT=%~dp0shoy.ps1"
if not exist "%SCRIPT%" (
  echo [ERROR] shoy.ps1 was not found next to this launcher:
  echo         "%SCRIPT%"
  pause
  exit /b 2
)
set "SHOY_SCRIPT=%SCRIPT%"
REM A company policy that demands signed scripts cannot be bypassed, so say so clearly.
set "MACHINE_POLICY="
for /f "usebackq delims=" %%P in (`powershell.exe -NoLogo -NoProfile -Command "(Get-ExecutionPolicy -List | Where-Object { $_.Scope -eq 'MachinePolicy' }).ExecutionPolicy"`) do set "MACHINE_POLICY=%%P"
if /i "%MACHINE_POLICY%"=="AllSigned" (
  echo [BLOCKED] Your organization requires digitally signed PowerShell scripts.
  echo shoy.ps1 is not signed. Ask your administrator for an approved build.
  pause
  exit /b 3
)
REM Remove the "downloaded from the internet" mark of this one file only.
powershell.exe -NoLogo -NoProfile -Command "try { Unblock-File -LiteralPath $env:SHOY_SCRIPT -ErrorAction Stop } catch { exit 1 }"
if errorlevel 1 (
  echo [ERROR] Windows did not allow access to shoy.ps1. Check file permissions or security software.
  pause
  exit /b 4
)
REM Process-level bypass only: no system or user policy is changed. shoy asks for administrator rights itself.
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -STA -File "%SCRIPT%"
set "EXITCODE=%ERRORLEVEL%"
if not "%EXITCODE%"=="0" (
  echo.
  echo [ERROR] shoy exited with code %EXITCODE%. Details: %SystemDrive%\shoy\logs and %SystemDrive%\shoy\error.log
  pause
)
endlocal & exit /b %EXITCODE%
