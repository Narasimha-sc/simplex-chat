@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0voice.ps1" -Msi "%~dp0msi\simplex.msi" -Cli "%~dp0peer\simplex-chat.exe" -Tone "%~dp0tone880.m4a" -Out "%~dp0results" -Shutdown > "%~dp0results-console.txt" 2>&1
