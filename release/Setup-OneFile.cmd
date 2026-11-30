@echo off
setlocal
title MapleStory Macro - Setup

set "FEED=https://raw.githubusercontent.com/dododo13579123-dot/maple-dist/main/release/"
set "DIR=%LOCALAPPDATA%\MapleBot"

echo.
echo   MapleStory Macro - one click setup
echo   ----------------------------------------
echo   install dir : %DIR%
echo.

if not exist "%DIR%" mkdir "%DIR%" >nul 2>&1

echo [1/3] downloading installer...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ProgressPreference='SilentlyContinue'; try { iwr '%FEED%autopatch.exe' -OutFile '%DIR%\autopatch.exe' -TimeoutSec 60; iwr '%FEED%manifest.json' -OutFile '%DIR%\manifest.json' -TimeoutSec 60 } catch { exit 1 }"
if errorlevel 1 goto fail

echo [2/3] applying latest files...
"%DIR%\autopatch.exe" --base %FEED%
if errorlevel 1 goto fail

echo [3/3] creating shortcuts...
powershell -NoProfile -ExecutionPolicy Bypass -Command "$ws=New-Object -ComObject WScript.Shell; $sc=$ws.CreateShortcut([Environment]::GetFolderPath('Startup')+'\MapleBot.lnk'); $sc.TargetPath='%DIR%\launch.cmd'; $sc.WorkingDirectory='%DIR%'; $sc.WindowStyle=7; $sc.Save(); $sc2=$ws.CreateShortcut([Environment]::GetFolderPath('Desktop')+'\MapleBot.lnk'); $sc2.TargetPath='%DIR%\launch.cmd'; $sc2.WorkingDirectory='%DIR%'; $sc2.WindowStyle=7; $sc2.Save()"

if exist "%DIR%\MANUAL.txt" start "" notepad "%DIR%\MANUAL.txt"

echo [4/4] starting...
if exist "%DIR%\launch.cmd" (
  if not defined MPL_NOLAUNCH start "" "%DIR%\launch.cmd"
)

echo.
echo   done. use the desktop shortcut or logon startup next time.
ping -n 4 127.0.0.1 >nul
exit /b 0

:fail
echo.
echo   setup failed - check the internet connection and run this file again.
pause
exit /b 1
