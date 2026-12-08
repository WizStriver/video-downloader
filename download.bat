@echo off
chcp 65001 >nul
setlocal

:: 多平台视频下载一键入口
:: 用法:
::   download.bat <视频URL> [保存目录] [分辨率] [代理地址]
::   未传保存目录时弹出文件夹选择窗口；未传分辨率时查询可选分辨率后由用户选择。

if "%~1"=="" goto :usage_err
if /I "%~1"=="-h" goto :usage_ok
if /I "%~1"=="--help" goto :usage_ok
if "%~1"=="/?" goto :usage_ok

set "URL=%~1"
set "QUALITY="
set "OUTDIR="
set "PROXY="
set "FLAGS="

if not "%~2"=="" call :parse_arg "%~2"
if not "%~3"=="" call :parse_arg "%~3"
if not "%~4"=="" call :parse_arg "%~4"
if not "%~5"=="" call :parse_arg "%~5"

if defined OUTDIR call :fix_outdir

powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" -Url "%URL%" -OutDir "%OUTDIR%" -Quality "%QUALITY%" -Proxy "%PROXY%" %FLAGS%

set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" echo.
if not "%RC%"=="0" echo [download.bat] 任务异常结束，退出码: %RC%
exit /b %RC%

:fix_outdir
if "%OUTDIR:~-1%"=="\" set "OUTDIR=%OUTDIR%."
goto :eof

:parse_arg
set "ARG=%~1"
if /I "%ARG%"=="1080P" goto :set_quality
if /I "%ARG%"=="720P"  goto :set_quality
if /I "%ARG%"=="480P"  goto :set_quality
if /I "%ARG%"=="360P"  goto :set_quality
if /I "%ARG%"=="1440P" goto :set_quality
if /I "%ARG%"=="2K"    goto :set_quality
if /I "%ARG%"=="2160P" goto :set_quality
if /I "%ARG%"=="4K"    goto :set_quality
if /I "%ARG%"=="best"  goto :set_quality
if /I "%ARG%"=="-DryRun" goto :add_dryrun
if /I "%ARG%"=="-NoDialog" goto :add_nodialog
if /I "%ARG%"=="-VerboseLog" goto :add_verbose
if /I "%ARG:~0,7%"=="http://"   goto :set_proxy
if /I "%ARG:~0,8%"=="https://"  goto :set_proxy
if /I "%ARG:~0,9%"=="socks4://" goto :set_proxy
if /I "%ARG:~0,9%"=="socks5://" goto :set_proxy
set "OUTDIR=%ARG%"
goto :eof

:set_quality
set "QUALITY=%ARG%"
goto :eof

:add_dryrun
set "FLAGS=%FLAGS% -DryRun"
goto :eof

:add_nodialog
set "FLAGS=%FLAGS% -NoDialog"
goto :eof

:add_verbose
set "FLAGS=%FLAGS% -VerboseLog"
goto :eof

:set_proxy
set "PROXY=%ARG%"
goto :eof

:usage_ok
call :print_usage
exit /b 0

:usage_err
call :print_usage
exit /b 1

:print_usage
echo 用法:
echo   %~nx0 ^<视频URL^> [保存目录] [分辨率] [代理地址]
echo.
echo 说明:
echo   - 目前内置专属优化平台: 虎牙 (Huya)，其他 yt-dlp 支持平台自动走通用模式
echo   - 不传 [保存目录] 时，会弹出 Windows 文件夹选择窗口（默认定位到系统“下载”文件夹）
echo   - 不传 [分辨率] 时，会先查询可选分辨率列表并由你手动输入序号选择（回车默认最高画质）
echo   - 后面的参数顺序可灵活传入（分辨率 / 目录 / 代理会自动识别）
echo   - 支持分辨率简写: 1080P / 720P / 480P / 360P / 1440P / 2K / 2160P / 4K / best
echo.
echo 示例:
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html"
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos"
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
goto :eof
