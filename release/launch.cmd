@echo off
rem Buyer entry point: one instance only, patch, start everything.
setlocal
cd /d "%~dp0"

set FEED=https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/

rem boot.ps1 owns a Global\MapleBot.Stack mutex and checks each child by name,
rem so double-clicking this twice cannot stack a second macro.
if exist boot.ps1 (
  start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0boot.ps1" -Feed "%FEED%"
  exit /b 0
)

rem fallback when boot.ps1 is missing: patch, then start the pieces directly.
if exist autopatch.exe autopatch.exe --base %FEED% >nul 2>&1
set COORD=
set JUMP=18
set ATTACK=
if exist watchdog.ps1 start "" /min powershell -NoProfile -ExecutionPolicy Bypass -File "watchdog.ps1"
if exist maplebot.exe start "" "maplebot.exe"
if not exist maplebot.exe if exist panel.ps1 start "MapleBot Status" powershell -NoProfile -ExecutionPolicy Bypass -File "panel.ps1"
