@echo off
setlocal
title shoy shortcut
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0create_shortcut.ps1"
set "EXITCODE=%ERRORLEVEL%"
if not "%EXITCODE%"=="0" pause
endlocal & exit /b %EXITCODE%
