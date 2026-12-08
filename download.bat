@echo off
chcp 65001 >nul
setlocal

:: 多平台视频下载一键入口
:: 用法:
::   download.bat <视频URL> [保存目录] [画质] [代理地址]
::   未传保存目录时，将自动弹出 Windows 文件夹选择窗口。

if "%~1"=="" goto :usage

set "URL=%~1"
set "QUALITY=1080P"
set "OUTDIR="
set "PROXY="
set "FLAGS="

if not "%~2"=="" call :parse_arg "%~2"
if not "%~3"=="" call :parse_arg "%~3"
if not "%~4"=="" call :parse_arg "%~4"
if not "%~5"=="" call :parse_arg "%~5"

if defined OUTDIR call :fix_outdir

if defined OUTDIR goto :run_with_dir
if defined PROXY goto :run_nodir_proxy
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" -Url "%URL%" -Quality "%QUALITY%" %FLAGS%
goto :done

:run_nodir_proxy
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" -Url "%URL%" -Quality "%QUALITY%" -Proxy "%PROXY%" %FLAGS%
goto :done

:run_with_dir
if defined PROXY goto :run_dir_proxy
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" -Url "%URL%" -OutDir "%OUTDIR%" -Quality "%QUALITY%" %FLAGS%
goto :done

:run_dir_proxy
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\download.ps1" -Url "%URL%" -OutDir "%OUTDIR%" -Quality "%QUALITY%" -Proxy "%PROXY%" %FLAGS%
goto :done

:done
set "RC=%ERRORLEVEL%"
if not "%RC%"=="0" echo.
if not "%RC%"=="0" echo [download.bat] 任务异常结束，退出码: %RC%
exit /b %RC%

:fix_outdir
if "%OUTDIR:~-1%"=="\" set "OUTDIR=%OUTDIR%."
goto :eof

:parse_arg
set "ARG=%~1"
if /I "%ARG%"=="1080P" goto :set_q_1080
if /I "%ARG%"=="720P"  goto :set_q_720
if /I "%ARG%"=="360P"  goto :set_q_360
if /I "%ARG%"=="-DryRun" goto :add_dryrun
if /I "%ARG%"=="-NoDialog" goto :add_nodialog
if /I "%ARG%"=="-VerboseLog" goto :add_verbose
if /I "%ARG:~0,7%"=="http://"   goto :set_proxy
if /I "%ARG:~0,8%"=="https://"  goto :set_proxy
if /I "%ARG:~0,9%"=="socks4://" goto :set_proxy
if /I "%ARG:~0,9%"=="socks5://" goto :set_proxy
set "OUTDIR=%ARG%"
goto :eof

:set_q_1080
set "QUALITY=1080P"
goto :eof

:set_q_720
set "QUALITY=720P"
goto :eof

:set_q_360
set "QUALITY=360P"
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

:usage
echo 用法:
echo   %~nx0 ^<视频URL^> [保存目录] [1080P^|720P^|360P] [代理地址]
echo.
echo 说明:
echo   - 目前内置专属优化平台: 虎牙 (Huya)，其他 yt-dlp 支持平台自动走通用模式
echo   - 不传 [保存目录] 时，会弹出 Windows 文件夹选择窗口（默认定位到系统“下载”文件夹）
echo   - 后面的参数顺序可灵活传入（画质 / 目录 / 代理会自动识别）
echo.
echo 示例:
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html"
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos"
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P
echo   %~nx0 "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
exit /b 1
