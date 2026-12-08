@echo off
chcp 65001 >nul
setlocal

:: 虎牙视频下载一键入口
:: 用法:
::   download.bat <虎牙视频URL> [保存目录] [1080P|720P|360P] [代理地址]
::   未传保存目录时，将自动弹出 Windows 文件夹选择窗口。

if "%~1"=="" (
    echo 用法:
    echo   %~nx0 ^<虎牙视频URL^> [保存目录] [1080P^|720P^|360P] [代理地址]
    echo.
    echo 说明:
    echo   - 不传 [保存目录] 时，会弹出 Windows 文件夹选择窗口（默认定位到系统“下载”文件夹）
    echo   - 后面的参数顺序可灵活传入（画质 / 目录 / 代理会自动识别）
    echo.
    echo 示例:
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html"
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos"
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P
    echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
    exit /b 1
)

set "URL=%~1"
set "QUALITY=1080P"
set "OUTDIR="
set "PROXY="

if not "%~2"=="" call :parse_arg "%~2"
if not "%~3"=="" call :parse_arg "%~3"
if not "%~4"=="" call :parse_arg "%~4"

if not "%OUTDIR%"=="" (
    if "%OUTDIR:~-1%"=="\" set "OUTDIR=%OUTDIR%."
)

if "%OUTDIR%"=="" (
    if "%PROXY%"=="" (
        powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -Quality "%QUALITY%"
    ) else (
        powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -Quality "%QUALITY%" -Proxy "%PROXY%"
    )
) else (
    if "%PROXY%"=="" (
        powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -OutDir "%OUTDIR%" -Quality "%QUALITY%"
    ) else (
        powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\huya_dl.ps1" -Url "%URL%" -OutDir "%OUTDIR%" -Quality "%QUALITY%" -Proxy "%PROXY%"
    )
)

set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" (
    echo.
    echo [download.bat] 任务异常结束，退出码: %RC%
)
exit /b %RC%

:parse_arg
set "ARG=%~1"
if "%ARG%"=="" goto :eof
if /I "%ARG%"=="1080P" (set "QUALITY=1080P" & goto :eof)
if /I "%ARG%"=="720P"  (set "QUALITY=720P"  & goto :eof)
if /I "%ARG%"=="360P"  (set "QUALITY=360P"  & goto :eof)
if /I "%ARG:~0,7%"=="http://"   (set "PROXY=%ARG%" & goto :eof)
if /I "%ARG:~0,8%"=="https://"  (set "PROXY=%ARG%" & goto :eof)
if /I "%ARG:~0,9%"=="socks4://" (set "PROXY=%ARG%" & goto :eof)
if /I "%ARG:~0,9%"=="socks5://" (set "PROXY=%ARG%" & goto :eof)
set "OUTDIR=%ARG%"
goto :eof
