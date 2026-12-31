@echo off
if exist "%~dp0actualizar.ps1" powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0actualizar.ps1"
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0voz-freefall.ps1" %*
pause
