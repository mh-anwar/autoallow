@echo off
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0copilot-auto.ps1" %*
exit /b %ERRORLEVEL%
