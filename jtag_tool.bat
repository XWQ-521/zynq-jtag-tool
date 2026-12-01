@echo off
chcp 65001 >nul
setlocal
set "PSEXE=powershell"
where powershell >nul 2>nul || set "PSEXE=pwsh"

rem --- ensure UTF-8 BOM on jtag_tool.ps1 ---
rem GitHub may serve the file without a BOM. Windows PowerShell 5.1 then
rem decodes Chinese text as ANSI and fails to parse the script at all.
rem Add the BOM once; later runs detect it and skip this step.
"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -Command "$f='%~dp0jtag_tool.ps1'; $b=[IO.File]::ReadAllBytes($f); if(-not($b.Length -ge 3 -and $b[0] -eq 239 -and $b[1] -eq 187 -and $b[2] -eq 191)){ $t=[IO.File]::ReadAllText($f,[Text.Encoding]::UTF8); [IO.File]::WriteAllText($f,$t,(New-Object Text.UTF8Encoding($true))) }" >nul 2>nul

"%PSEXE%" -NoProfile -ExecutionPolicy Bypass -File "%~dp0jtag_tool.ps1" %*
set "RC=%errorlevel%"
if "%~1"=="" pause
exit /b %RC%
