@echo off
rem FloatTodo installer (current user only, no admin rights needed).
rem Copies this folder to %LOCALAPPDATA%\Programs\FloatTodo, adds a Start Menu shortcut and the "floattodo" command.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
echo.
pause
