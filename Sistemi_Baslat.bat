@echo off
chcp 65001 >nul
title Kurumsal Yonetim Sistemi - Baslatici
cd /d "%~dp0"

set "BASE_DIR=%~dp0"
if "%BASE_DIR:~-1%"=="\" set "BASE_DIR=%BASE_DIR:~0,-1%"

set "HTML_PATH=%~dp0Sistem\index.html"
if not exist "%HTML_PATH%" set "HTML_PATH=%~dp0index.html"
set "DATA_PROFILE=%~dp0Veri_Profili"
set "BACKUP_DIR=%~dp0Otomatik_Yedekler"
set "UPDATER_PS1=%~dp0Sistem\kaynak_kodlar\AutoUpdate.ps1"
if not exist "%UPDATER_PS1%" set "UPDATER_PS1=%~dp0kaynak_kodlar\AutoUpdate.ps1"
set "BRIDGE_PS1=%~dp0Sistem\kaynak_kodlar\LocalUpdateBridge.ps1"
if not exist "%BRIDGE_PS1%" set "BRIDGE_PS1=%~dp0kaynak_kodlar\LocalUpdateBridge.ps1"
set "SILENT_VBS=%~dp0Sistem\kaynak_kodlar\SilentLaunch.vbs"
if not exist "%SILENT_VBS%" set "SILENT_VBS=%~dp0kaynak_kodlar\SilentLaunch.vbs"

if not exist "%DATA_PROFILE%" (
    mkdir "%DATA_PROFILE%" >nul 2>&1
)
if not exist "%BACKUP_DIR%" (
    mkdir "%BACKUP_DIR%" >nul 2>&1
)

:: 1. Microsoft Edge veya Google Chrome Denetimi (ek PowerShell beklemesi olmadan aninda)
set "TARGET_BROWSER="
if exist "%ProgramFiles(x86)%\Microsoft\Edge\Application\msedge.exe" (
    set "TARGET_BROWSER=%ProgramFiles(x86)%\Microsoft\Edge\Application\msedge.exe"
) else if exist "%ProgramFiles%\Microsoft\Edge\Application\msedge.exe" (
    set "TARGET_BROWSER=%ProgramFiles%\Microsoft\Edge\Application\msedge.exe"
) else if exist "%ProgramFiles%\Google\Chrome\Application\chrome.exe" (
    set "TARGET_BROWSER=%ProgramFiles%\Google\Chrome\Application\chrome.exe"
) else if exist "%ProgramFiles(x86)%\Google\Chrome\Application\chrome.exe" (
    set "TARGET_BROWSER=%ProgramFiles(x86)%\Google\Chrome\Application\chrome.exe"
) else if exist "%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe" (
    set "TARGET_BROWSER=%LOCALAPPDATA%\Google\Chrome\Application\chrome.exe"
)

:: 2. Penceresiz WScript koprusu ile tarayiciyi aninda ac (guncelleme arka planda paralel calisir)
if defined TARGET_BROWSER (
    if exist "%BRIDGE_PS1%" (
        if exist "%SILENT_VBS%" (
            wscript.exe //nologo "%SILENT_VBS%" "%BRIDGE_PS1%" "%BASE_DIR%" "%TARGET_BROWSER%" "%HTML_PATH%" "%DATA_PROFILE%" "-AutoSyncOnStart"
            goto :FINISH_AND_EXIT
        )
        start "" powershell -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%BRIDGE_PS1%" -BaseDir "%BASE_DIR%" -BrowserExe "%TARGET_BROWSER%" -HtmlPath "%HTML_PATH%" -ProfileDir "%DATA_PROFILE%" -AutoSyncOnStart
        goto :FINISH_AND_EXIT
    )
    start "" "%TARGET_BROWSER%" --app="%HTML_PATH%" --user-data-dir="%DATA_PROFILE%" --no-first-run --no-default-browser-check
    goto :FINISH_AND_EXIT
)

:: 3. Bulunamazsa varsayilan tarayiciyla ac
start "" "%HTML_PATH%"

:FINISH_AND_EXIT
(
    if exist "%~dp0Sistemi_Baslat.bat.new" move /y "%~dp0Sistemi_Baslat.bat.new" "%~dp0Sistemi_Baslat.bat" >nul 2>&1
    exit
)