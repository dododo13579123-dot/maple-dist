@echo off
rem Open the MapleBot control panel.
cd /d "%~dp0"
start "" powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0panel-gui.ps1"
