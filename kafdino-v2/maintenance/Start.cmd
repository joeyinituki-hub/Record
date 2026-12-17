@echo off
setlocal
set "KAFDINO_ROOT=%~dp0.."
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%KAFDINO_ROOT%\host\Start.ps1" %*
set "KAFDINO_EXIT=%ERRORLEVEL%"
if not "%KAFDINO_EXIT%"=="0" (
  echo.
  pause
)
exit /b %KAFDINO_EXIT%
