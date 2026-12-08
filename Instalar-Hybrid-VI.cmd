@echo off
if exist "%~dp0portable\pwsh\pwsh.exe" (
  "%~dp0portable\pwsh\pwsh.exe" -NoProfile -STA -File "%~dp0scripts\Install-DistritoAmbar.ps1" -ChooseFolder
  if errorlevel 1 pause
  exit /b
)
where pwsh.exe >nul 2>nul
if errorlevel 1 (
  echo PowerShell 7 x64 precisa estar instalado.
  pause
  exit /b 1
)
pwsh.exe -NoProfile -STA -File "%~dp0scripts\Install-DistritoAmbar.ps1" -ChooseFolder
if errorlevel 1 pause
