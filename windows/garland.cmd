@echo off
rem Starts garland.ps1 from the same folder. Try: garland.cmd help
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0garland.ps1" %*
