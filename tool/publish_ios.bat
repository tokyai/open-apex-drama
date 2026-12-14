@echo off
setlocal
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0publish_ios.ps1" -Ipa "%~1"
set "result=%errorlevel%"
pause
exit /b %result%
