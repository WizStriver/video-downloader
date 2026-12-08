@echo off
chcp 65001 >nul
setlocal

:: 虎牙视频下载一键入口
:: 用法:
::   download.bat <虎牙视频URL> [1080P|720P|360P]

if "%~1"=="" (
    echo 用法:
    echo   %~nx0 ^<虎牙视频URL^> [1080P^|720P^|360P]
    echo.
    echo 示例:
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html"
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 720P
    exit /b 1
)

set "URL=%~1"
set "QUALITY=%~2"
if "%QUALITY%"=="" set "QUALITY=1080P"

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -Quality "%QUALITY%"
exit /b %ERRORLEVEL%
