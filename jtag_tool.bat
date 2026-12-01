@echo off
chcp 65001 >nul
setlocal
set "PSEXE=powershell"
where powershell >nul 2>nul || set "PSEXE=pwsh"
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0jtag_tool.ps1" %*
set "RC=%errorlevel%"
if "%~1"=="" pause
exit /b %RC%
