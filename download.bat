@echo off
chcp 65001 >nul
setlocal

:: 虎牙视频下载一键入口
:: 用法:
::   download.bat <虎牙视频URL> [1080P|720P|360P] [代理地址]

if "%~1"=="" (
    echo 用法:
    echo   %~nx0 ^<虎牙视频URL^> [1080P^|720P^|360P] [代理地址]
    echo.
    echo 示例:
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html"
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 720P
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
    exit /b 1
)

set "URL=%~1"
set "QUALITY=%~2"
set "PROXY=%~3"
if "%QUALITY%"=="" set "QUALITY=1080P"

if "%PROXY%"=="" (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -Quality "%QUALITY%"
) else (
    powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -Quality "%QUALITY%" -Proxy "%PROXY%"
)

set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo [download.bat] 任务异常结束，退出码: %RC%
)
exit /b %RC%
