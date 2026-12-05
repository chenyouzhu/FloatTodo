@echo off
rem FloatTodo command line (cmd / PowerShell). Runs src\cli.js with the Node.js built into FloatTodo.exe.
rem   floattodo add "text"   floattodo add --file tasks.json   floattodo list --json   floattodo help
setlocal
set ELECTRON_RUN_AS_NODE=1
"%~dp0FloatTodo.exe" "%~dp0resources\app\src\cli.js" %*
exit /b %ERRORLEVEL%
