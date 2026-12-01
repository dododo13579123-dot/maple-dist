@echo off
rem MapleBot panel - opens the desktop window (backend starts on demand).
cd /d "%~dp0"
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0panel-app.ps1"
exit /b 0
