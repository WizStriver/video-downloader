@echo off
chcp 65001 >nul
setlocal

:: 多平台视频下载一键入口
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" %*
set "RC=%ERRORLEVEL%"
if not "%~1"=="" if not "%RC%"=="0" echo.
if not "%~1"=="" if not "%RC%"=="0" echo [download.bat] 任务异常结束，退出码: %RC%
exit /b %RC%
