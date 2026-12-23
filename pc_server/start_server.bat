@echo off
chcp 65001 >nul
cd /d "%~dp0"
python trackpad_server.py --port 8765
if errorlevel 1 pause
