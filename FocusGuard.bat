@echo off
setlocal
rem FocusGuard launcher: asks for admin rights, then opens the control panel.
if not exist "%~dp0FocusGuard.ps1" (
  echo FocusGuard.ps1 was not found next to this file.
  echo Extract the whole zip to a folder first, then run FocusGuard.bat from there.
  pause
  exit /b 1
)
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe" set "PS=%SystemRoot%\Sysnative\WindowsPowerShell\v1.0\powershell.exe"
net session >nul 2>&1
if errorlevel 1 (
  "%PS%" -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs"
  exit /b
)
start "" "%PS%" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0FocusGuard.ps1"
