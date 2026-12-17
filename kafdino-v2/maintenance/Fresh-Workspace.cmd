@echo off
setlocal
set "KAFDINO_ROOT=%~dp0.."
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%KAFDINO_ROOT%\host\FreshWorkspace.ps1" %*
set "KAFDINO_EXIT=%ERRORLEVEL%"
echo.
if not "%KAFDINO_NO_PAUSE%"=="1" pause
exit /b %KAFDINO_EXIT%
