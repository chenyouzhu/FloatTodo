@echo off
rem FloatTodo uninstaller. Runs a copy of install.ps1 from %TEMP% so the program folder can be removed.
copy /y "%~dp0install.ps1" "%TEMP%\floattodo-uninstall.ps1" >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\floattodo-uninstall.ps1" -Uninstall
del "%TEMP%\floattodo-uninstall.ps1" >nul 2>&1
echo.
pause
