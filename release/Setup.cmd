@echo off
rem Setup.cmd - double-click installer. Copies the payload, patches, makes the
rem desktop and logon shortcuts, then starts everything.
setlocal
if not defined MAPLEBOT_DIR set MAPLEBOT_DIR=%LOCALAPPDATA%\MapleBot

echo Installing MapleBot to %MAPLEBOT_DIR% ...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install-buyer.ps1" -Source "%~dp0." -Feed https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/ -Startup -InstallDir "%MAPLEBOT_DIR%"
if errorlevel 1 (
  echo Install failed.
  pause
  exit /b 1
)

echo Starting ...
if not defined MAPLEBOT_NOLAUNCH start "" "%MAPLEBOT_DIR%\launch.cmd"
echo Done. Use the desktop shortcut next time.
ping -n 3 127.0.0.1 >nul