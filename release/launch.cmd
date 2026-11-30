@echo off
rem Buyer entry point: stop the running tools, patch, start everything again.
cd /d "%~dp0"

set FEED=https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/

taskkill /f /im geotam.exe >nul 2>&1
taskkill /f /im rune_tool.exe >nul 2>&1
taskkill /f /im autopatch.exe >nul 2>&1

if exist autopatch.exe autopatch.exe --base %FEED% >nul 2>&1

if exist build\geotam.exe start "" /min "build\geotam.exe"
if exist build\rune_tool.exe start "" /min "build\rune_tool.exe" --pid 0 --auto
if exist captcha_solver.ps1 start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "captcha_solver.ps1"

if exist maplebot.exe start "" "maplebot.exe"