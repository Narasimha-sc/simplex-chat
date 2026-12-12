@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0test.ps1" > "%~dp0results-console.txt" 2>&1
