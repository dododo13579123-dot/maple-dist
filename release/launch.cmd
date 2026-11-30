@echo off
rem Buyer entry point: stop the running tools, patch, start everything again.
cd /d "%~dp0"

set FEED=https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/

taskkill /f /im geotam.exe >nul 2>&1
taskkill /f /im rune_tool.exe >nul 2>&1
taskkill /f /im autopatch.exe >nul 2>&1

if exist autopatch.exe autopatch.exe --base %FEED% >nul 2>&1

rem One supervisor owns the macro: it patches at start, then pauses the macro
rem for a captcha or a rune and resumes it afterwards.
set COORD=
set JUMP=18
set ATTACK=
if exist supervisor.ps1 start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "supervisor.ps1" -Macro maplebot.exe -Coord "%COORD%" -Attack "%ATTACK%" -Jump "%JUMP%" -AutoLearn -Feed %FEED%

if exist maplebot.exe start "" "maplebot.exe"
if not exist maplebot.exe if exist panel.ps1 start "MapleBot Status" powershell -NoProfile -ExecutionPolicy Bypass -File "panel.ps1"