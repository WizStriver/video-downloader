<#
.SYNOPSIS
    多平台视频下载与音画同步 Fast-Start MP4 封装脚本
.DESCRIPTION
    使用仓库内置的便携版 yt-dlp 与 FFmpeg (ffmpeg / ffprobe)，自动识别平台并加载
    scripts\platforms\*.ps1 平台适配规则（内置虎牙、X/Twitter、798.moe、抖音，其他站点走通用模式）。
    支持 HLS #EXT-X-DISCONTINUITY 分段高并发下载与分片重连时间戳对齐，保留视频无损直拷，
    完成后校验音画同步与轨道信息并输出 Fast-Start MP4。
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [Alias("u")]
    [string]$Url = "",

    [Alias("q")]
    [string]$Quality = "",

    [Alias("p")]
    [string]$Proxy = "",

    [Alias("o")]
    [string]$OutDir = "",

    [Alias("t")]
    [int]$Threads = 24,

    [Alias("c")]
    [string]$Cookies = "",

    [string]$Cdp = "",

    [switch]$Direct,

    [switch]$KeepTs,

    [switch]$CopyAudio,

    [Alias("NoAliCdn")]
    [switch]$NoCdnOptimize,

    [switch]$DryRun,

    [switch]$NoDialog,

    [Alias("v")]
    [switch]$VerboseLog,

    [Alias("h")]
    [switch]$Help,

    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArgs = @()
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$RepoRoot = Split-Path -Parent $PSScriptRoot

function Get-NowStamp {
    return (Get-Date).ToString("HH:mm:ss")
}

function Get-Prop {
    param($Obj, [string]$Name, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $prop = $Obj.PSObject.Properties[$Name]
    if ($null -eq $prop) { return $Default }
    return $prop.Value
}

function Try-Double {
    param([string]$Val)
    if ([string]::IsNullOrWhiteSpace($Val) -or $Val -in @("NA", "None", "null", "Unknown")) {
        return $null
    }
    $out = 0.0
    if ([double]::TryParse($Val.Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$out)) {
        return $out
    }
    return $null
}

function Try-Int {
    param([string]$Val)
    $d = Try-Double $Val
    if ($null -eq $d) { return $null }
    return [int][math]::Round($d)
}

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -lt 0) { return "0 B" }
    if ($Bytes -ge 1GB) { return ("{0:N2} GiB" -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ("{0:N2} MiB" -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ("{0:N1} KiB" -f ($Bytes / 1KB)) }
    return ("{0:N0} B" -f $Bytes)
}

function Format-Speed {
    param([double]$BytesPerSec)
    if ($BytesPerSec -le 0) { return "-- B/s" }
    return ("{0}/s" -f (Format-Size $BytesPerSec))
}

function Format-Span {
    param([double]$Seconds)
    if ($Seconds -lt 0) { $Seconds = 0 }
    $ts = [TimeSpan]::FromSeconds([math]::Floor($Seconds))
    $totalHours = [int][math]::Floor($ts.TotalHours)
    return ("{0:D2}:{1:D2}:{2:D2}" -f $totalHours, $ts.Minutes, $ts.Seconds)
}

function Get-ProgressBar {
    param([double]$Percent, [int]$Width = 20)
    $clamped = [math]::Max(0.0, [math]::Min(100.0, $Percent))
    $filled = [int][math]::Round(($clamped / 100.0) * $Width)
    $empty = $Width - $filled
    return ("[" + ("#" * $filled) + ("-" * $empty) + "]")
}

function Get-CharWidth {
    param([char]$Ch)
    $code = [int]$Ch
    if (
        ($code -ge 0x1100 -and $code -le 0x115F) -or
        ($code -ge 0x2E80 -and $code -le 0xA4CF) -or
        ($code -ge 0xAC00 -and $code -le 0xD7AF) -or
        ($code -ge 0xF900 -and $code -le 0xFAFF) -or
        ($code -ge 0xFE10 -and $code -le 0xFE6F) -or
        ($code -ge 0xFF01 -and $code -le 0xFF60) -or
        ($code -ge 0xFFE0 -and $code -le 0xFFE6)
    ) {
        return 2
    }
    return 1
}

function Fit-ConsoleLine {
    param(
        [AllowEmptyString()][string]$Text,
        [int]$MaxCols = 79
    )
    if ($null -eq $Text) { $Text = "" }
    if ($MaxCols -lt 1) { return "" }
    $sb = [System.Text.StringBuilder]::new()
    $cols = 0
    foreach ($ch in $Text.ToCharArray()) {
        $cw = Get-CharWidth -Ch $ch
        if (($cols + $cw) -gt $MaxCols) {
            break
        }
        [void]$sb.Append($ch)
        $cols += $cw
    }
    if ($cols -lt $MaxCols) {
        [void]$sb.Append((" " * ($MaxCols - $cols)))
    }
    return $sb.ToString()
}

function Get-FreeDriveBytes {
    param([string]$DirPath)
    try {
        $root = [System.IO.Path]::GetPathRoot($DirPath)
        if ([string]::IsNullOrWhiteSpace($root)) { return $null }
        $di = [System.IO.DriveInfo]::new($root)
        return [double]$di.AvailableFreeSpace
    } catch {
        return $null
    }
}

function Set-ConsoleTitleSafe {
    param([string]$Title)
    try {
        $Host.UI.RawUI.WindowTitle = $Title
    } catch {
    }
}

function Get-DefaultDownloadsDir {
    try {
        $shell = New-Object -ComObject Shell.Application
        $ns = $shell.NameSpace('shell:Downloads')
        if ($null -ne $ns -and -not [string]::IsNullOrWhiteSpace($ns.Self.Path)) {
            return [string]$ns.Self.Path
        }
    } catch {
    }
    try {
        $reg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders' -ErrorAction SilentlyContinue
        $regVal = Get-Prop $reg '{374DE290-123F-4565-9164-39C4925E467B}' ''
        if (-not [string]::IsNullOrWhiteSpace($regVal)) {
            return [System.Environment]::ExpandEnvironmentVariables([string]$regVal)
        }
    } catch {
    }
    return (Join-Path $env:USERPROFILE 'Downloads')
}

function Select-OutputFolder {
    param(
        [string]$InitialDir,
        [string]$Title = "选择视频保存目录"
    )
    if (-not ('ModernFolderPicker' -as [type])) {
        $cs = @'
using System;
using System.Runtime.InteropServices;

public static class ModernFolderPicker {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")]
    private class FileOpenDialog {}

    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOpenDialog {
        [PreserveSig] uint Show([In] IntPtr hwndOwner);
        void SetFileTypes();
        void SetFileTypeIndex([In] uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise();
        void Unadvise();
        void SetOptions([In] uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([In, MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([In, MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([In, MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([In, MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
        void AddPlace(IShellItem psi, int alignment);
        void SetDefaultExtension([In, MarshalAs(UnmanagedType.LPWStr)] string pszDefaultExtension);
        void Close(int hr);
        void SetClientGuid();
        void ClearClientData();
        void SetFilter([MarshalAs(UnmanagedType.Interface)] IntPtr pFilter);
        void GetResults([MarshalAs(UnmanagedType.Interface)] out IntPtr ppenum);
        void GetSelectedItems([MarshalAs(UnmanagedType.Interface)] out IntPtr ppsai);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem {
        void BindToHandler();
        void GetParent();
        void GetDisplayName([In] uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes();
        void Compare();
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    private static extern void SHCreateItemFromParsingName(
        [In] string pszPath, [In] IntPtr pbc, [In] ref Guid riid, [MarshalAs(UnmanagedType.Interface)] out IShellItem ppv);

    [DllImport("user32.dll")]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll")]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetConsoleWindow();

    public static string PickFolder(string title, string initialDir) {
        var dlg = (IFileOpenDialog)new FileOpenDialog();
        try {
            uint options;
            dlg.GetOptions(out options);
            // FOS_PICKFOLDERS (0x20) | FOS_FORCEFILESYSTEM (0x40) | FOS_PATHMUSTEXIST (0x800)
            dlg.SetOptions(options | 0x00000020 | 0x00000040 | 0x00000800);
            if (!string.IsNullOrEmpty(title)) dlg.SetTitle(title);
            if (!string.IsNullOrEmpty(initialDir)) {
                try {
                    Guid iid = new Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE");
                    IShellItem folder;
                    SHCreateItemFromParsingName(initialDir, IntPtr.Zero, ref iid, out folder);
                    dlg.SetFolder(folder);
                } catch {}
            }
            IntPtr hwnd = GetForegroundWindow();
            if (hwnd == IntPtr.Zero) {
                IntPtr consoleHwnd = GetConsoleWindow();
                if (consoleHwnd != IntPtr.Zero && IsWindowVisible(consoleHwnd)) {
                    hwnd = consoleHwnd;
                }
            }
            uint hr = dlg.Show(hwnd);
            if (hr == 0x800704C7) return null; // ERROR_CANCELLED
            if (hr != 0) Marshal.ThrowExceptionForHR((int)hr);
            IShellItem item;
            dlg.GetResult(out item);
            string path;
            item.GetDisplayName(0x80058000, out path); // SIGDN_FILESYSPATH
            return path;
        } finally {
            Marshal.ReleaseComObject(dlg);
        }
    }
}
'@
        Add-Type -TypeDefinition $cs -Language CSharp
    }

    try {
        return [ModernFolderPicker]::PickFolder($Title, $InitialDir)
    } catch {
        Add-Type -AssemblyName System.Windows.Forms
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = $Title
        if (-not [string]::IsNullOrWhiteSpace($InitialDir) -and (Test-Path -LiteralPath $InitialDir)) {
            $fb.SelectedPath = $InitialDir
        }
        $res = $fb.ShowDialog()
        if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
            return $fb.SelectedPath
        }
        return $null
    }
}

function Get-AdapterFlag {
    param(
        [hashtable]$AdapterObj,
        [string]$Key,
        $Default = $false
    )
    if ($null -eq $AdapterObj -or -not $AdapterObj.ContainsKey($Key)) {
        return $Default
    }
    return $AdapterObj[$Key]
}

function Find-LocalProxy {
    foreach ($var in @("HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "https_proxy", "http_proxy", "all_proxy")) {
        $v = [Environment]::GetEnvironmentVariable($var)
        if (-not [string]::IsNullOrWhiteSpace($v)) {
            return $v.Trim()
        }
    }
    try {
        $reg = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
        $enabled = Get-Prop $reg 'ProxyEnable' 0
        $srv = [string](Get-Prop $reg 'ProxyServer' '')
        if ([int]$enabled -eq 1 -and -not [string]::IsNullOrWhiteSpace($srv)) {
            $first = ($srv.Split(';') | Select-Object -First 1).Trim()
            if ($first -match '^[a-zA-Z0-9]+=') {
                $first = ($first -split '=', 2)[1].Trim()
            }
            if ($first -and $first -notmatch '^(?i)(https?|socks4|socks5)://') {
                $first = "http://$first"
            }
            if (-not [string]::IsNullOrWhiteSpace($first)) {
                return $first
            }
        }
    } catch {
    }
    foreach ($port in @(7890, 7897, 10809, 10808)) {
        $tcp = $null
        try {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $task = $tcp.ConnectAsync("127.0.0.1", $port)
            if ($task.Wait(150) -and $tcp.Connected) {
                return "http://127.0.0.1:$port"
            }
        } catch {
        } finally {
            if ($null -ne $tcp) {
                try { $tcp.Dispose() } catch {}
            }
        }
    }
    return ""
}

function Resolve-PlatformAdapter {
    param(
        [string]$TargetUrl,
        [string]$PlatformsDir
    )
    $loadedNames = New-Object System.Collections.Generic.List[string]
    $matched = $null
    if (Test-Path -LiteralPath $PlatformsDir) {
        $files = @(Get-ChildItem -LiteralPath $PlatformsDir -Filter "*.ps1" | Sort-Object Name)
        foreach ($f in $files) {
            $item = & $f.FullName
            if ($item -is [hashtable] -and $item.ContainsKey("Name") -and $item.ContainsKey("Match")) {
                $loadedNames.Add([string]$item["DisplayName"])
                if ($null -eq $matched -and (& $item["Match"] $TargetUrl)) {
                    $matched = $item
                }
            }
        }
    }
    if ($null -eq $matched) {
        $matched = @{
            Name                 = "video"
            DisplayName          = "通用平台 (Generic)"
            PreferDirectMetadata = $false
            OptimizeLabel        = "默认"
            OptimizeStreamUrl    = { param([string]$StreamUrl, [bool]$DisableOptimize) return $StreamUrl }
            ProxyHint            = ""
        }
    }
    return @{
        Adapter     = $matched
        LoadedNames = @($loadedNames)
    }
}

function Get-FormatHeight {
    param($Fmt)
    $h = Get-Prop $Fmt "height" $null
    if ($null -ne $h) {
        $hi = Try-Int ([string]$h)
        if ($null -ne $hi -and $hi -gt 0) { return $hi }
    }
    $res = [string](Get-Prop $Fmt "resolution" "")
    if ($res -match '(\d+)\s*x\s*(\d+)') {
        return [int]$Matches[2]
    }
    $fid = [string](Get-Prop $Fmt "format_id" "")
    if ($fid -match '(?i)(\d{3,4})p') {
        return [int]$Matches[1]
    }
    return 0
}

function Get-VideoCodecRank {
    param($Fmt)
    $vc = ([string](Get-Prop $Fmt "vcodec" "")).ToLowerInvariant()
    if ($vc -match '^(avc|h264)') { return 3 }
    if ($vc -match '^(hev|hvc|hevc|h265)') { return 2 }
    if ($vc -match '^(av01|av1|vp0?9)') { return 1 }
    return 0
}

function Get-BestAudioFormat {
    param($RawFormats)
    $audioCandidates = @($RawFormats | Where-Object {
        $u = [string](Get-Prop $_ "url" "")
        $vc = [string](Get-Prop $_ "vcodec" "")
        $ac = [string](Get-Prop $_ "acodec" "")
        (-not [string]::IsNullOrWhiteSpace($u)) -and ($vc -eq "none") -and (-not [string]::IsNullOrWhiteSpace($ac)) -and ($ac -ne "none")
    })
    if ($audioCandidates.Count -eq 0) {
        return $null
    }
    $sorted = @($audioCandidates | Sort-Object `
        @{ Expression = {
            $a = Try-Double ([string](Get-Prop $_ "abr" ""))
            if ($null -eq $a) { $a = Try-Double ([string](Get-Prop $_ "tbr" "")) }
            if ($null -ne $a) { $a } else { 0.0 }
        }; Descending = $true }, `
        @{ Expression = { if (([string](Get-Prop $_ "ext" "")) -ieq "m4a") { 1 } else { 0 } }; Descending = $true })
    return $sorted[0]
}

function Get-SelectableFormats {
    param(
        $RawFormats,
        [bool]$PreferMuxed = $false,
        [bool]$PreferAvc = $false
    )
    $withUrl = @($RawFormats | Where-Object {
        $u = [string](Get-Prop $_ "url" "")
        $ext = [string](Get-Prop $_ "ext" "")
        $note = [string](Get-Prop $_ "format_note" "")
        (-not [string]::IsNullOrWhiteSpace($u)) -and ($ext -ne "mhtml") -and ($note -notmatch 'storyboard')
    })
    if ($withUrl.Count -eq 0) {
        return @()
    }
    $videoOnly = @($withUrl | Where-Object { ([string](Get-Prop $_ "vcodec" "")) -ne "none" })
    $candidates = if ($videoOnly.Count -gt 0) { $videoOnly } else { $withUrl }
    if ($PreferMuxed) {
        $muxed = @($candidates | Where-Object { ([string](Get-Prop $_ "acodec" "")) -ne "none" })
        if ($muxed.Count -gt 0) {
            $candidates = $muxed
        }
    }
    if ($PreferAvc) {
        $sorted = @($candidates | Sort-Object `
            @{ Expression = { Get-FormatHeight $_ }; Descending = $true }, `
            @{ Expression = { Get-VideoCodecRank $_ }; Descending = $true }, `
            @{ Expression = { $t = Try-Double ([string](Get-Prop $_ "tbr" "")); if ($null -ne $t) { $t } else { 0.0 } }; Descending = $true }, `
            @{ Expression = { $f = Try-Double ([string](Get-Prop $_ "fps" "")); if ($null -ne $f) { $f } else { 0.0 } }; Descending = $true })
    } else {
        $sorted = @($candidates | Sort-Object `
            @{ Expression = { Get-FormatHeight $_ }; Descending = $true }, `
            @{ Expression = { $t = Try-Double ([string](Get-Prop $_ "tbr" "")); if ($null -ne $t) { $t } else { 0.0 } }; Descending = $true }, `
            @{ Expression = { $f = Try-Double ([string](Get-Prop $_ "fps" "")); if ($null -ne $f) { $f } else { 0.0 } }; Descending = $true })
    }
    return $sorted
}

function Format-OptionLine {
    param(
        $Fmt,
        [int]$Index,
        [bool]$IsDefault
    )
    $fid = [string](Get-Prop $Fmt "format_id" "?")
    $res = [string](Get-Prop $Fmt "resolution" "")
    if ([string]::IsNullOrWhiteSpace($res)) {
        $h = Get-FormatHeight $Fmt
        $res = if ($h -gt 0) { "${h}p" } else { "未知分辨率" }
    }
    $ext = [string](Get-Prop $Fmt "ext" "?")
    $proto = [string](Get-Prop $Fmt "protocol" "?")
    $extras = New-Object System.Collections.Generic.List[string]
    $fps = Try-Double ([string](Get-Prop $Fmt "fps" ""))
    if ($null -ne $fps -and $fps -gt 0) {
        $extras.Add(("{0:N0}fps" -f $fps))
    }
    $tbr = Try-Double ([string](Get-Prop $Fmt "tbr" ""))
    if ($null -ne $tbr -and $tbr -gt 0) {
        $extras.Add(("{0:N0}kbps" -f $tbr))
    }
    $fs = Try-Double ([string](Get-Prop $Fmt "filesize" ""))
    if ($null -eq $fs -or $fs -lt 102400) {
        $fs = Try-Double ([string](Get-Prop $Fmt "filesize_approx" ""))
    }
    if ($null -ne $fs -and $fs -ge 102400) {
        $extras.Add((Format-Size $fs))
    }
    $vcodec = [string](Get-Prop $Fmt "vcodec" "")
    $acodec = [string](Get-Prop $Fmt "acodec" "")
    if ($vcodec -eq "none" -and -not [string]::IsNullOrWhiteSpace($acodec) -and $acodec -ne "none") {
        $extras.Add("[仅音频]")
    } elseif ($acodec -eq "none") {
        $extras.Add("[仅视频]")
    }
    $extraText = if ($extras.Count -gt 0) { " | " + ($extras -join ", ") } else { "" }
    $defText = if ($IsDefault) { "  <-- 默认(最高)" } else { "" }
    return ("  [{0}] {1,-6} | {2,-10} | {3,-4} | {4}{5}{6}" -f $Index, $fid, $res, $ext, $proto, $extraText, $defText)
}

function Resolve-SelectedFormat {
    param(
        [object[]]$Formats,
        [string]$RequestedQuality,
        [bool]$AllowPrompt,
        [bool]$IsDryRun,
        [object[]]$RawFormats = @()
    )
    $Formats = @($Formats | Where-Object { $null -ne $_ })
    if ($Formats.Count -eq 0) {
        throw "未能从视频元数据中获取到可用播放流。"
    }

    if (-not [string]::IsNullOrWhiteSpace($RequestedQuality)) {
        $q = $RequestedQuality.Trim()
        if ($q -match '^(?i)(audio|bestaudio)$') {
            $bestAudio = Get-BestAudioFormat -RawFormats $RawFormats
            if ($null -ne $bestAudio) {
                return $bestAudio
            }
            throw "未在视频元数据中找到独立音轨。"
        }
        if ($q -match '^(?i)best$') {
            return $Formats[0]
        }
        $exact = $Formats | Where-Object { ([string](Get-Prop $_ "format_id" "")) -ieq $q } | Select-Object -First 1
        if ($exact) { return $exact }

        $byLabel = $Formats | Where-Object {
            (([string](Get-Prop $_ "format_note" "")) -ieq $q) -or
            (([string](Get-Prop $_ "resolution" "")) -ieq $q)
        } | Select-Object -First 1
        if ($byLabel) { return $byLabel }

        $targetH = $null
        if ($q -match '^(?i)4k$') { $targetH = 2160 }
        elseif ($q -match '^(?i)2k$') { $targetH = 1440 }
        elseif ($q -match '^(?i)^(\d{3,4})p?$') { $targetH = [int]$Matches[1] }

        if ($null -ne $targetH) {
            $byH = $Formats | Where-Object { (Get-FormatHeight $_) -eq $targetH } | Select-Object -First 1
            if ($byH) { return $byH }
        }

        $availIds = ($Formats | ForEach-Object { [string](Get-Prop $_ "format_id" "?") }) -join ", "
        Write-Host ("[{0}] 警告：未找到画质 '{1}'（可用：{2}），将自动选用最高画质。" -f (Get-NowStamp), $q, $availIds) -ForegroundColor Yellow
        return $Formats[0]
    }

    Write-Host ("[{0}] 查询到以下可选分辨率/格式：" -f (Get-NowStamp)) -ForegroundColor Cyan
    for ($i = 0; $i -lt $Formats.Count; $i++) {
        Write-Host (Format-OptionLine -Fmt $Formats[$i] -Index ($i + 1) -IsDefault ($i -eq 0))
    }
    if (([string](Get-Prop $Formats[0] "acodec" "")) -eq "none" -and $null -ne (Get-BestAudioFormat -RawFormats $RawFormats)) {
        Write-Host ("[{0}] 提示：检测到音画分离流，选中视频画质后将自动搭配最佳音轨无损合并；传入 -q audio 可仅下载纯音频。" -f (Get-NowStamp)) -ForegroundColor DarkCyan
    }

    if ($Formats.Count -eq 1) {
        Write-Host ("[{0}] 仅有 1 个可选格式，自动选用 [1]。" -f (Get-NowStamp)) -ForegroundColor DarkCyan
        return $Formats[0]
    }

    if (-not $AllowPrompt) {
        if ($IsDryRun) {
            Write-Host ("  [DryRun 未交互；实际运行时可输入 1-{0} 手动选择，直接回车默认选 1]" -f $Formats.Count) -ForegroundColor Yellow
        } else {
            Write-Host ("[{0}] 非交互模式，自动选用最高画质 [1]。" -f (Get-NowStamp)) -ForegroundColor DarkCyan
        }
        return $Formats[0]
    }

    while ($true) {
        $ans = Read-Host ("请输入序号选择分辨率 [1-{0}]（直接回车默认选 1，输入 q 取消）" -f $Formats.Count)
        if ([string]::IsNullOrWhiteSpace($ans)) {
            return $Formats[0]
        }
        $trimmed = $ans.Trim()
        if ($trimmed -match '^(?i)(q|quit|exit)$') {
            return $null
        }
        $idx = 0
        if ([int]::TryParse($trimmed, [ref]$idx) -and $idx -ge 1 -and $idx -le $Formats.Count) {
            return $Formats[$idx - 1]
        }
        Write-Host ("输入无效：'{0}'，请输入 1 到 {1} 之间的数字，或直接回车选 1 / 输入 q 取消。" -f $trimmed, $Formats.Count) -ForegroundColor Yellow
    }
}

function Show-Usage {
    Write-Host "用法:" -ForegroundColor Cyan
    Write-Host "  download.bat <视频URL> [任意组合的命名参数或简写]"
    Write-Host '  .\scripts\download.ps1 -Url <视频URL> [参数...]'
    Write-Host ""
    Write-Host "常用参数（顺序任意，可只传一个或自由组合）:" -ForegroundColor Cyan
    Write-Host "  -u, --url <URL>          视频链接（也可直接裸传，无需写 -u）"
    Write-Host "  -o, --out <目录>         保存目录（不传时默认弹出 Windows 文件夹选择窗口）"
    Write-Host "  -q, --quality <画质>     分辨率或格式ID（如 1080P/720P/4K/best/audio；不传时查询后手动选择）"
    Write-Host "  -p, --proxy <地址>       代理地址，如 http://127.0.0.1:7890（虎牙默认直连，X 自动探测本地代理）"
    Write-Host "  --direct                 强制直连，禁用本地代理自动探测"
    Write-Host "  -c, --cookies <文件>     传入 cookies.txt（用于登录/年龄限制视频）"
    Write-Host "  --cdp <地址>             798.moe 的 Chrome CDP 地址或抖音的本机 chrome-cdp-relay 地址（默认读取 DevToolsActivePort）"
    Write-Host "  -t, --threads <数量>     并发下载线程数（默认 24）"
    Write-Host "  --no-dialog              禁止一切交互弹窗（自动使用系统“下载”目录 + 最高画质）"
    Write-Host "  --keep-ts                HLS 封装完成后保留原始 .ts 临时分片/文件"
    Write-Host "  --copy-audio             非断流 HLS 仅执行纯 -c copy 封装（跳过音频重采样对齐）"
    Write-Host "  --no-cdn-optimize        禁用平台适配器的 CDN/流优化"
    Write-Host "  --dry-run                演习模式：只解析信息与流地址，不弹窗、不下载"
    Write-Host "  -v, --verbose            输出详细调试日志与完整 FFprobe 信息"
    Write-Host "  -h, --help, /?           显示本帮助信息"
    Write-Host ""
    Write-Host "说明:" -ForegroundColor Cyan
    Write-Host "  - 目前内置专属优化平台: 虎牙 (Huya)、X / Twitter、798 直播雷达 (798.moe)、抖音 (Douyin)、哔哩哔哩 (Bilibili)，其他 yt-dlp 支持平台自动走通用模式"
    Write-Host "  - 抖音支持 /video/作品ID 和带 modal_id 的搜索页。请先运行 chrome-cdp-relay 的 ensure_cdp_relay.py 并授权。"
    Write-Host "  - B 站及 DASH 音画分离流会自动搭配最佳音轨无损合并；传入 -q audio 可仅下载纯音频。"
    Write-Host "  - 兼容 PowerShell 风格参数（-OutDir / -Quality / -Proxy / -Cookies / -Cdp / -Direct / -NoDialog / -DryRun 等）"
    Write-Host "  - 也兼容裸传位置参数（目录 / 常见画质简写 / 代理地址）"
    Write-Host ""
    Write-Host "示例:" -ForegroundColor Cyan
    Write-Host '  download.bat "https://www.huya.com/video/play/1234567890.html"'
    Write-Host '  download.bat "https://x.com/example_user/status/1234567890123456789/video/1"'
    Write-Host '  download.bat "https://798.moe/cut/example_streamer?replay=1234"'
    Write-Host '  download.bat "https://www.bilibili.com/video/BV1xx411c7mD"'
    Write-Host '  download.bat "https://www.bilibili.com/video/BV1xx411c7mD" -q audio'
    Write-Host '  download.bat "https://www.douyin.com/search/example?modal_id=1234567890123456789" -q best'
    Write-Host '  download.bat "https://www.douyin.com/video/1234567890123456789" -q 720P'
    Write-Host '  download.bat "https://www.huya.com/video/play/1234567890.html" -q 720P -o "D:\Videos"'
    Write-Host '  download.bat -p "http://127.0.0.1:7890" -t 16 "https://www.huya.com/video/play/1234567890.html"'
    Write-Host '  download.bat --quality=720P --out "D:\Videos" --no-dialog "https://www.huya.com/video/play/1234567890.html"'
}

function Parse-CliTokens {
    $tokens = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($script:Url) -and ($script:Url.StartsWith("--") -or $script:Url -eq "/?")) {
        $tokens.Add($script:Url)
        $script:Url = ""
    }
    foreach ($a in $script:ExtraArgs) {
        if ($null -ne $a) {
            $tokens.Add([string]$a)
        }
    }

    for ($i = 0; $i -lt $tokens.Count; $i++) {
        $tok = $tokens[$i]
        if ([string]::IsNullOrWhiteSpace($tok)) { continue }

        if ($tok -match '^(--[a-zA-Z0-9-]+)=(.*)$') {
            $flag = $Matches[1].ToLowerInvariant()
            $val  = $Matches[2]
            switch ($flag) {
                "--url"     { $script:Url = $val; break }
                "--out"     { $script:OutDir = $val; break }
                "--outdir"  { $script:OutDir = $val; break }
                "--quality" { $script:Quality = $val; break }
                "--proxy"   { $script:Proxy = $val; break }
                "--cookies" { $script:Cookies = $val; break }
                "--cdp"     { $script:Cdp = $val; break }
                "--threads" {
                    $tv = Try-Int $val
                    if ($null -eq $tv -or $tv -lt 1) { throw "无效的线程数: '$val'" }
                    $script:Threads = $tv
                    break
                }
                default { throw "未知参数: $tok（运行 -h 查看帮助）" }
            }
            continue
        }

        $low = $tok.ToLowerInvariant()
        switch ($low) {
            "--help"            { $script:Help = $true; continue }
            "/?"                { $script:Help = $true; continue }
            "--dry-run"         { $script:DryRun = $true; continue }
            "--no-dialog"       { $script:NoDialog = $true; continue }
            "--keep-ts"         { $script:KeepTs = $true; continue }
            "--copy-audio"      { $script:CopyAudio = $true; continue }
            "--no-cdn-optimize" { $script:NoCdnOptimize = $true; continue }
            "--no-ali-cdn"      { $script:NoCdnOptimize = $true; continue }
            "--direct"          { $script:Direct = $true; continue }
            "--verbose"         { $script:VerboseLog = $true; continue }
            "--cookies" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:Cookies = $tokens[$i]; continue
            }
            "--cdp" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:Cdp = $tokens[$i]; continue
            }
            "--url" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:Url = $tokens[$i]; continue
            }
            "--out" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:OutDir = $tokens[$i]; continue
            }
            "--outdir" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:OutDir = $tokens[$i]; continue
            }
            "--quality" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:Quality = $tokens[$i]; continue
            }
            "--proxy" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++; $script:Proxy = $tokens[$i]; continue
            }
            "--threads" {
                if ($i + 1 -ge $tokens.Count) { throw "参数 $tok 缺少值" }
                $i++
                $tv = Try-Int $tokens[$i]
                if ($null -eq $tv -or $tv -lt 1) { throw "无效的线程数: '$($tokens[$i])'" }
                $script:Threads = $tv
                continue
            }
            default {
                if ($tok.StartsWith("-")) {
                    throw "未知参数: $tok（运行 -h 查看帮助）"
                }
                if ($tok -match '^(?i)(1080P|720P|480P|360P|1440P|2K|2160P|4K|best|audio|bestaudio)$' -and [string]::IsNullOrWhiteSpace($script:Quality)) {
                    $script:Quality = $tok
                } elseif ($tok -match '^(?i)(https?|socks4|socks5)://') {
                    if ([string]::IsNullOrWhiteSpace($script:Url)) {
                        $script:Url = $tok
                    } elseif ([string]::IsNullOrWhiteSpace($script:Proxy)) {
                        $script:Proxy = $tok
                    }
                } elseif ([string]::IsNullOrWhiteSpace($script:OutDir)) {
                    $script:OutDir = $tok
                } else {
                    throw "无法识别的额外参数: '$tok'（运行 -h 查看帮助）"
                }
            }
        }
    }
}

function Enable-Tls12 {
    try {
        [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor [System.Net.SecurityProtocolType]::Tls12
    } catch {}
}

function Get-HttpTextContent {
    param(
        [string]$TargetUrl,
        [string]$ProxyUrl = "",
        [bool]$ForceDirect = $false,
        [int]$TimeoutSec = 15
    )
    Enable-Tls12
    if (-not ("System.Net.Http.HttpClientHandler" -as [type])) {
        Add-Type -AssemblyName System.Net.Http
    }
    $handler = [System.Net.Http.HttpClientHandler]::new()
    if (-not [string]::IsNullOrWhiteSpace($ProxyUrl)) {
        $handler.Proxy = [System.Net.WebProxy]::new($ProxyUrl.Trim())
        $handler.UseProxy = $true
    } elseif ($ForceDirect) {
        $handler.UseProxy = $false
    }
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36")
    try {
        $resp = $client.GetAsync($TargetUrl).GetAwaiter().GetResult()
        [void]$resp.EnsureSuccessStatusCode()
        return $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }
}

function Parse-HlsPlaylistGroups {
    param(
        [string]$PlaylistUrl,
        [string]$PlaylistText
    )
    $baseUri = [System.Uri]$PlaylistUrl
    $groups = New-Object System.Collections.Generic.List[object]
    $currentSegs = New-Object System.Collections.Generic.List[object]
    $pendingDur = 0.0
    $totalSegs = 0
    $totalDur = 0.0
    $discCount = 0

    $hasUnsupportedTags = ($PlaylistText -match '(?m)^#EXT-X-(KEY|MAP|BYTERANGE)\b')
    $isMasterPlaylist = ($PlaylistText -match '(?m)^#EXT-X-STREAM-INF\b')

    foreach ($rawLine in ($PlaylistText -split "`r?`n")) {
        $ln = $rawLine.Trim()
        if ([string]::IsNullOrWhiteSpace($ln)) { continue }
        if ($ln -match '^#EXT-X-DISCONTINUITY\b') {
            $discCount++
            if ($currentSegs.Count -gt 0) {
                $groups.Add(@($currentSegs.ToArray()))
                $currentSegs = New-Object System.Collections.Generic.List[object]
            }
            continue
        }
        if ($ln -match '^#EXTINF:([0-9]+(?:\.[0-9]+)?)') {
            $d = 0.0
            if ([double]::TryParse($Matches[1], [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) {
                $pendingDur = $d
            } else {
                $pendingDur = 0.0
            }
            continue
        }
        if ($ln.StartsWith("#")) { continue }

        $segUri = ([System.Uri]::new($baseUri, $ln)).AbsoluteUri
        $currentSegs.Add([pscustomobject]@{
            Url      = $segUri
            Duration = $pendingDur
        })
        $totalSegs++
        $totalDur += $pendingDur
        $pendingDur = 0.0
    }
    if ($currentSegs.Count -gt 0) {
        $groups.Add(@($currentSegs.ToArray()))
    }

    return [pscustomobject]@{
        Groups             = @($groups.ToArray())
        TotalSegments      = $totalSegs
        TotalDuration      = $totalDur
        DiscontinuityCount = $discCount
        HasUnsupportedTags = $hasUnsupportedTags
        IsMasterPlaylist   = $isMasterPlaylist
    }
}

function Ensure-HlsDownloaderType {
    if ("VideoDlHlsDownloader" -as [type]) { return }
    Add-Type -ReferencedAssemblies @("System.Net.Http") -TypeDefinition @'
using System;
using System.IO;
using System.Net;
using System.Net.Http;
using System.Threading;
using System.Threading.Tasks;

public class VideoDlHlsState {
    public int TotalCount;
    public int CompletedCount;
    public long DownloadedBytes;
    public int RetryCount;
    public int FailedCount;
    public volatile bool Done;
    public volatile string LastError;
}

public static class VideoDlHlsDownloader {
    public static Task StartDownloadAll(string[] urls, string[] outPaths, string proxyUrl, bool forceDirect, int maxConcurrency, VideoDlHlsState state) {
        return Task.Run(() => DownloadAll(urls, outPaths, proxyUrl, forceDirect, maxConcurrency, state));
    }

    public static void DownloadAll(string[] urls, string[] outPaths, string proxyUrl, bool forceDirect, int maxConcurrency, VideoDlHlsState state) {
        ServicePointManager.SecurityProtocol = ServicePointManager.SecurityProtocol | SecurityProtocolType.Tls12;
        if (ServicePointManager.DefaultConnectionLimit < Math.Max(64, maxConcurrency * 2)) {
            ServicePointManager.DefaultConnectionLimit = Math.Max(64, maxConcurrency * 2);
        }

        HttpClientHandler handler = new HttpClientHandler();
        if (!string.IsNullOrWhiteSpace(proxyUrl)) {
            handler.Proxy = new WebProxy(proxyUrl.Trim());
            handler.UseProxy = true;
        } else if (forceDirect) {
            handler.UseProxy = false;
        }

        HttpClient client = new HttpClient(handler);
        client.Timeout = TimeSpan.FromSeconds(45);
        client.DefaultRequestHeaders.UserAgent.ParseAdd("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/120.0.0.0 Safari/537.36");

        SemaphoreSlim sem = new SemaphoreSlim(Math.Max(1, maxConcurrency));
        Task[] tasks = new Task[urls.Length];

        try {
            for (int idx = 0; idx < urls.Length; idx++) {
                int i = idx;
                tasks[i] = Task.Run(async () => {
                    await sem.WaitAsync().ConfigureAwait(false);
                    try {
                        string url = urls[i];
                        string dest = outPaths[i];
                        string part = dest + ".part";

                        if (File.Exists(dest)) {
                            FileInfo fi = new FileInfo(dest);
                            if (fi.Length > 0) {
                                Interlocked.Increment(ref state.CompletedCount);
                                Interlocked.Add(ref state.DownloadedBytes, fi.Length);
                                return;
                            }
                        }

                        for (int attempt = 1; attempt <= 15; attempt++) {
                            int retryDelayMs = 0;
                            try {
                                using (HttpResponseMessage resp = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead).ConfigureAwait(false)) {
                                    resp.EnsureSuccessStatusCode();
                                    using (Stream netStream = await resp.Content.ReadAsStreamAsync().ConfigureAwait(false))
                                    using (FileStream fs = new FileStream(part, FileMode.Create, FileAccess.Write, FileShare.None, 65536, true)) {
                                        await netStream.CopyToAsync(fs, 65536).ConfigureAwait(false);
                                    }
                                }
                                long len = new FileInfo(part).Length;
                                if (len <= 0) {
                                    throw new IOException("Empty HLS segment downloaded: " + url);
                                }
                                if (File.Exists(dest)) {
                                    File.Delete(dest);
                                }
                                File.Move(part, dest);
                                Interlocked.Increment(ref state.CompletedCount);
                                Interlocked.Add(ref state.DownloadedBytes, len);
                                return;
                            } catch (Exception ex) {
                                try {
                                    if (File.Exists(part)) { File.Delete(part); }
                                } catch {}
                                if (attempt >= 15) {
                                    Interlocked.Increment(ref state.FailedCount);
                                    state.LastError = ex.Message;
                                    return;
                                }
                                Interlocked.Increment(ref state.RetryCount);
                                retryDelayMs = Math.Min(5000, attempt * 500);
                            }
                            if (retryDelayMs > 0) {
                                await Task.Delay(retryDelayMs).ConfigureAwait(false);
                            }
                        }
                    } finally {
                        sem.Release();
                    }
                });
            }
            Task.WaitAll(tasks);
        } finally {
            state.Done = true;
            sem.Dispose();
            client.Dispose();
            handler.Dispose();
        }
    }
}
'@
}

function Invoke-FfprobeJson {
    param(
        [string]$FfprobePath,
        [string]$MediaPath
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $raw = & $FfprobePath -v error -print_format json -show_format -show_streams $MediaPath 2>&1
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $txt = ($raw | ForEach-Object { [string]$_ }) -join "`n"
    if ($rc -ne 0 -or [string]::IsNullOrWhiteSpace($txt)) {
        throw "ffprobe 检测失败 (EXIT=$rc): $txt"
    }
    return ($txt | ConvertFrom-Json)
}

function Invoke-FfmpegChecked {
    param(
        [string]$FfmpegPath,
        [string[]]$Arguments,
        [string]$ErrorContext
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $outLines = @(& $FfmpegPath @Arguments 2>&1)
        $rc = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    if ($rc -ne 0) {
        $msg = ($outLines | ForEach-Object { [string]$_ }) -join "`n"
        throw "$ErrorContext (EXIT=$rc)`n$msg"
    }
    return $outLines
}

function Concatenate-BinaryFiles {
    param(
        [string[]]$InputFiles,
        [string]$OutputFile
    )
    if (Test-Path -LiteralPath $OutputFile) {
        Remove-Item -LiteralPath $OutputFile -Force
    }
    $buffer = New-Object byte[] 1048576
    $outFs = [System.IO.File]::Open($OutputFile, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try {
        foreach ($inFile in $InputFiles) {
            $inFs = [System.IO.File]::Open($inFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
            try {
                while (($read = $inFs.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $outFs.Write($buffer, 0, $read)
                }
            } finally {
                $inFs.Dispose()
            }
        }
    } finally {
        $outFs.Dispose()
    }
}

function Invoke-YtDlpMetadata {
    param(
        [string]$YtDlpPath,
        [string[]]$BaseArgs,
        [string]$TargetUrl,
        [int]$MaxAttempts = 2
    )
    $lastRc = 1
    $lastOut = @()
    $lastErr = @()
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $stdoutList = New-Object System.Collections.Generic.List[string]
        $stderrList = New-Object System.Collections.Generic.List[string]
        $prevEap = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            & $YtDlpPath @BaseArgs -j $TargetUrl 2>&1 | ForEach-Object {
                if ($_ -is [System.Management.Automation.ErrorRecord]) {
                    $msg = $_.Exception.Message
                    if (-not [string]::IsNullOrWhiteSpace($msg)) { $stderrList.Add($msg) }
                } else {
                    $s = [string]$_
                    if (-not [string]::IsNullOrWhiteSpace($s)) { $stdoutList.Add($s) }
                }
            }
            $lastRc = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $prevEap
        }
        $lastOut = @($stdoutList.ToArray())
        $lastErr = @($stderrList.ToArray())
        if ($lastRc -eq 0 -and $lastOut.Count -gt 0) {
            return [pscustomobject]@{
                Success  = $true
                ExitCode = 0
                Stdout   = $lastOut
                Stderr   = $lastErr
            }
        }
        if ($attempt -lt $MaxAttempts) {
            Write-Host ("[{0}] [1/4] 元数据解析临时失败（EXIT={1}），1 秒后重试 ({2}/{3})..." -f (Get-NowStamp), $lastRc, ($attempt + 1), $MaxAttempts) -ForegroundColor Yellow
            Start-Sleep -Seconds 1
        }
    }
    return [pscustomobject]@{
        Success  = $false
        ExitCode = $lastRc
        Stdout   = $lastOut
        Stderr   = $lastErr
    }
}

function Resolve-ToolPath {
    param(
        [string]$BundledRelativePath,
        [string]$CommandName
    )
    $bundled = Join-Path $RepoRoot $BundledRelativePath
    if (Test-Path -LiteralPath $bundled) {
        return $bundled
    }
    $cmd = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    throw "未找到必需工具 '$CommandName'（仓库内置路径 $bundled 与系统 PATH 均不存在）。"
}

$totalWatch = [System.Diagnostics.Stopwatch]::StartNew()
$stageTimes = [ordered]@{}
$currentStage = "初始化"
$tempDownloadPath = $null
$tempCookieFile = $null
$autoCookieLabel = ""
$retryCount = 0
$adapter = $null

try {
    try {
        Parse-CliTokens
    } catch {
        Write-Host ("错误: {0}" -f $_.Exception.Message) -ForegroundColor Red
        Write-Host "运行 download.bat -h 查看参数说明。" -ForegroundColor Yellow
        exit 1
    }

    if ($Help) {
        Show-Usage
        exit 0
    }
    if ([string]::IsNullOrWhiteSpace($Url)) {
        Show-Usage
        exit 1
    }

    $isVerbose = [bool]$VerboseLog -or $PSBoundParameters.ContainsKey('Verbose')

    $YtDlp     = Resolve-ToolPath -BundledRelativePath "tools\yt-dlp\yt-dlp.exe" -CommandName "yt-dlp"
    $Ffmpeg    = Resolve-ToolPath -BundledRelativePath "tools\ffmpeg\ffmpeg.exe" -CommandName "ffmpeg"
    $Ffprobe   = Resolve-ToolPath -BundledRelativePath "tools\ffmpeg\ffprobe.exe" -CommandName "ffprobe"
    $FfmpegDir = Split-Path -Parent $Ffmpeg

    $platformCtx = Resolve-PlatformAdapter -TargetUrl $Url -PlatformsDir (Join-Path $PSScriptRoot "platforms")
    $adapter = $platformCtx["Adapter"]
    $loadedAdapters = @($platformCtx["LoadedNames"])
    $platformName = [string]$adapter["Name"]
    $platformDisplay = [string]$adapter["DisplayName"]

    $ytVer = (& $YtDlp --version | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($ytVer)) { $ytVer = "未知" } else { $ytVer = $ytVer.Trim() }

    $wouldPromptDir = $false
    if ([string]::IsNullOrWhiteSpace($OutDir)) {
        $defaultDownloads = Get-DefaultDownloadsDir
        if ($DryRun -or $NoDialog -or (-not [Environment]::UserInteractive)) {
            $OutDir = $defaultDownloads
            if ($DryRun -and (-not $NoDialog) -and [Environment]::UserInteractive) {
                $wouldPromptDir = $true
            }
        } else {
            Write-Host ("[{0}] 未指定保存目录，正在打开文件夹选择窗口（默认定位到 {1}）..." -f (Get-NowStamp), $defaultDownloads) -ForegroundColor Cyan
            $pickedDir = Select-OutputFolder -InitialDir $defaultDownloads -Title "选择视频保存目录"
            if ([string]::IsNullOrWhiteSpace($pickedDir)) {
                Write-Host ("[{0}] 用户取消了保存目录选择，下载已终止。" -f (Get-NowStamp)) -ForegroundColor Yellow
                exit 0
            }
            $OutDir = $pickedDir
        }
    }
    New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
    $resolvedOutDir = (Resolve-Path -LiteralPath $OutDir).Path
    $freeBytesStart = Get-FreeDriveBytes $resolvedOutDir

    $proxyAutoDetected = $false
    if ($Direct) {
        $Proxy = ""
    } elseif ([string]::IsNullOrWhiteSpace($Proxy) -and (Get-AdapterFlag $adapter "AutoDetectLocalProxy" $false)) {
        $detectedProxy = Find-LocalProxy
        if (-not [string]::IsNullOrWhiteSpace($detectedProxy)) {
            $Proxy = $detectedProxy
            $proxyAutoDetected = $true
        }
    }

    $ytBaseArgs = @("--no-update", "--ffmpeg-location", $FfmpegDir)
    if (Get-AdapterFlag $adapter "NoPlaylist" $false) {
        $ytBaseArgs += "--no-playlist"
    }
    if (-not [string]::IsNullOrWhiteSpace($Proxy)) {
        $ytBaseArgs += @("--proxy", $Proxy.Trim())
    }
    if ([string]::IsNullOrWhiteSpace($Cookies) -and $adapter.ContainsKey("PrepareCookies") -and $null -ne $adapter["PrepareCookies"]) {
        $ckRes = & $adapter["PrepareCookies"] @{
            Cdp           = $Cdp
            Cookies       = $Cookies
            NoCdnOptimize = [bool]$NoCdnOptimize
            Verbose       = $isVerbose
            TargetUrl     = $Url
        }
        if ($null -ne $ckRes -and -not [string]::IsNullOrWhiteSpace([string]$ckRes["Path"])) {
            $resolvedCookies = [string]$ckRes["Path"]
            $Cookies = $resolvedCookies
            if ($ckRes["Temporary"]) {
                $tempCookieFile = $resolvedCookies
            }
            $autoCookieLabel = [string]$ckRes["Label"]
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Cookies)) {
        if (-not (Test-Path -LiteralPath $Cookies)) {
            throw "指定的 Cookie 文件不存在: $Cookies"
        }
        $resolvedCookies = (Resolve-Path -LiteralPath $Cookies).Path
        $ytBaseArgs += @("--cookies", $resolvedCookies)
    }

    $optStatus = if ($NoCdnOptimize) { "关闭" } else { "开启($($adapter["OptimizeLabel"]))" }
    $loadedText = if ($loadedAdapters.Count -gt 0) { $loadedAdapters -join ", " } else { "仅通用模式" }
    $proxyDisplay = if ($Direct) {
        "直连 (强制)"
    } elseif ([string]::IsNullOrWhiteSpace($Proxy)) {
        "直连"
    } elseif ($proxyAutoDetected) {
        "$($Proxy.Trim()) (自动探测)"
    } else {
        $Proxy.Trim()
    }

    Write-Host "========================================================================" -ForegroundColor DarkCyan
    Write-Host ("[{0}] 通用视频便携下载工具 (Video Downloader) 启动 ({1})" -f (Get-NowStamp), (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")) -ForegroundColor Cyan
    Write-Host ("  识别平台 : {0} (已加载专属适配: {1})" -f $platformDisplay, $loadedText)
    Write-Host ("  目标链接 : {0}" -f $Url)
    $qDisplay = if (-not [string]::IsNullOrWhiteSpace($Quality)) {
        $Quality.Trim()
    } elseif ($NoDialog -or (-not [Environment]::UserInteractive)) {
        "自动选择最高画质"
    } else {
        "自动查询后手动选择"
    }
    Write-Host ("  目标画质 : {0} | 并发线程: {1} | 代理: {2} | 流优化: {3}" -f $qDisplay, $Threads, $proxyDisplay, $optStatus)
    $dirNote = if ($wouldPromptDir) { " [DryRun 未弹窗；实际运行将弹窗选择，起始为此目录]" } else { "" }
    Write-Host ("  输出目录 : {0}{1}{2}" -f $resolvedOutDir, $(if ($null -ne $freeBytesStart) { " (可用空间: $(Format-Size $freeBytesStart))" } else { "" }), $dirNote)
    Write-Host ("  内置工具 : yt-dlp v{0} | ffmpeg | ffprobe" -f $ytVer)
    if (-not [string]::IsNullOrWhiteSpace($autoCookieLabel)) {
        Write-Host ("  会话态   : {0}" -f $autoCookieLabel) -ForegroundColor DarkCyan
    }
    if ($isVerbose) {
        Write-Host ("  工具路径 : yt-dlp ={0}" -f $YtDlp) -ForegroundColor DarkGray
        Write-Host ("             ffmpeg ={0}" -f $Ffmpeg) -ForegroundColor DarkGray
        Write-Host ("             ffprobe={0}" -f $Ffprobe) -ForegroundColor DarkGray
    }
    Write-Host "========================================================================" -ForegroundColor DarkCyan

    # ---------------- 阶段 1/4：解析视频元数据 ----------------
    $currentStage = "1/4 解析视频元数据"
    $sw1 = [System.Diagnostics.Stopwatch]::StartNew()
    Write-Host ("[{0}] [1/4] 正在请求 [{1}] 接口解析视频元数据..." -f (Get-NowStamp), $platformDisplay) -ForegroundColor Cyan

    $adapterCtx = @{
        Cdp       = $Cdp
        Proxy     = $Proxy
        Direct    = [bool]$Direct
        Cookies   = $Cookies
        Verbose   = $isVerbose
        TargetUrl = $Url
    }

    $info = $null
    $jsonRaw = $null
    $metaRes = $null
    $metaFallbackProxy = ""
    if ($adapter.ContainsKey("ResolveMetadata") -and $null -ne $adapter["ResolveMetadata"]) {
        $info = & $adapter["ResolveMetadata"] $Url $adapterCtx
        if ($null -eq $info) {
            throw "平台适配器未能解析到视频元数据。"
        }
        $sw1.Stop()
        $stageTimes["解析元数据"] = $sw1.Elapsed.TotalSeconds
    } else {
        if ($adapter["PreferDirectMetadata"]) {
            $ytDirectArgs = @("--no-update", "--ffmpeg-location", $FfmpegDir)
            if (Get-AdapterFlag $adapter "NoPlaylist" $false) {
                $ytDirectArgs += "--no-playlist"
            }
            if (-not [string]::IsNullOrWhiteSpace($Cookies)) {
                $ytDirectArgs += @("--cookies", $resolvedCookies)
            }
            $metaRes = Invoke-YtDlpMetadata -YtDlpPath $YtDlp -BaseArgs $ytDirectArgs -TargetUrl $Url -MaxAttempts 2
            if (-not $metaRes.Success) {
                if (-not [string]::IsNullOrWhiteSpace($Proxy)) {
                    Write-Host ("[{0}] [1/4] 直连解析失败，尝试通过代理 {1} 解析..." -f (Get-NowStamp), $Proxy.Trim()) -ForegroundColor Yellow
                    $metaRes = Invoke-YtDlpMetadata -YtDlpPath $YtDlp -BaseArgs $ytBaseArgs -TargetUrl $Url -MaxAttempts 2
                } elseif (-not $Direct) {
                    $errBlob = ($metaRes.Stderr -join " ")
                    if ($errBlob -match '(?i)getaddrinfo|Failed to resolve|TransportError|timed out|ConnectionError|No video formats found|Unable to download') {
                        $detectedFallback = Find-LocalProxy
                        if (-not [string]::IsNullOrWhiteSpace($detectedFallback)) {
                            Write-Host ("[{0}] [1/4] 直连解析因本机 DNS/网络异常失败，自动切换本地代理 {1} 重试..." -f (Get-NowStamp), $detectedFallback) -ForegroundColor Yellow
                            $metaRes = Invoke-YtDlpMetadata -YtDlpPath $YtDlp -BaseArgs ($ytBaseArgs + @("--proxy", $detectedFallback)) -TargetUrl $Url -MaxAttempts 2
                            if ($metaRes.Success) {
                                $metaFallbackProxy = $detectedFallback
                            }
                        }
                    }
                }
            }
        } else {
            $metaRes = Invoke-YtDlpMetadata -YtDlpPath $YtDlp -BaseArgs $ytBaseArgs -TargetUrl $Url -MaxAttempts 2
        }
        if (-not $metaRes.Success) {
            $errLine = @($metaRes.Stderr | Where-Object { $_ -match '^ERROR:' } | Select-Object -Last 1)
            if ($errLine.Count -eq 0 -and $metaRes.Stderr.Count -gt 0) {
                $errLine = @($metaRes.Stderr | Select-Object -Last 1)
            }
            $errDetail = if ($errLine.Count -gt 0) { [string]$errLine[0] } else { "请检查 URL 或网络连接。" }
            throw ("解析视频信息失败（EXIT={0}）：{1}" -f $metaRes.ExitCode, $errDetail)
        }
        $jsonRaw = $metaRes.Stdout
        $sw1.Stop()
        $stageTimes["解析元数据"] = $sw1.Elapsed.TotalSeconds

        try {
            $info = ($jsonRaw -join "`n") | ConvertFrom-Json
        } catch {
            $firstJsonLine = @($jsonRaw | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -First 1
            if ([string]::IsNullOrWhiteSpace($firstJsonLine)) { throw }
            $info = $firstJsonLine | ConvertFrom-Json
        }
    }
    $vid = [string](Get-Prop $info "id" "unknown")
    $extractor = [string](Get-Prop $info "extractor_key" $platformName)
    $rawTitle = [string](Get-Prop $info "title" "")
    $title = if (-not [string]::IsNullOrWhiteSpace($rawTitle)) { $rawTitle } else { "${platformName}_$vid" }
    $uploader = [string](Get-Prop $info "uploader" "未知")
    $uploadDate = [string](Get-Prop $info "upload_date" "")
    $durationVal = Get-Prop $info "duration" $null
    $durationSec = if ($null -ne $durationVal) { [double]$durationVal } else { 0.0 }
    $durationStr = if ($durationSec -gt 0) { Format-Span $durationSec } else { "未知" }

    $rawFormats = @(Get-Prop $info "formats" @())
    $preferMuxed = (Get-AdapterFlag $adapter "PreferMuxedFormats" $false) -and (-not $NoCdnOptimize)
    $preferAvc = (Get-AdapterFlag $adapter "PreferAvc" $false) -and (-not $NoCdnOptimize)
    $formats = @(Get-SelectableFormats -RawFormats $rawFormats -PreferMuxed $preferMuxed -PreferAvc $preferAvc)
    $isInputRedirected = $false
    try { $isInputRedirected = [Console]::IsInputRedirected } catch { $isInputRedirected = $false }
    $allowQualityPrompt = (-not $DryRun) -and (-not $NoDialog) -and [Environment]::UserInteractive -and (-not $isInputRedirected)
    $fmt = Resolve-SelectedFormat -Formats $formats -RequestedQuality $Quality -AllowPrompt $allowQualityPrompt -IsDryRun ([bool]$DryRun) -RawFormats $rawFormats
    if ($null -eq $fmt) {
        Write-Host ("[{0}] 用户取消了分辨率选择，下载已终止。" -f (Get-NowStamp)) -ForegroundColor Yellow
        exit 0
    }

    $chosenFmtId = [string](Get-Prop $fmt "format_id" $Quality)
    $chosenRes = [string](Get-Prop $fmt "resolution" "未知")
    $chosenProto = [string](Get-Prop $fmt "protocol" "")
    $chosenExt = [string](Get-Prop $fmt "ext" "mp4")
    if ([string]::IsNullOrWhiteSpace($chosenExt)) { $chosenExt = "mp4" }
    $chosenVcodec = [string](Get-Prop $fmt "vcodec" "")
    $chosenAcodec = [string](Get-Prop $fmt "acodec" "")
    $isAudioOnly = ($chosenVcodec -eq "none") -and (-not [string]::IsNullOrWhiteSpace($chosenAcodec)) -and ($chosenAcodec -ne "none")
    $isVideoOnly = ($chosenAcodec -eq "none") -and (-not [string]::IsNullOrWhiteSpace($chosenVcodec)) -and ($chosenVcodec -ne "none")
    $pairedAudioFmt = if ($isVideoOnly) { Get-BestAudioFormat -RawFormats $rawFormats } else { $null }
    $needsDashMerge = ($isVideoOnly -and $null -ne $pairedAudioFmt)
    $usedCustomResolver = ($adapter.ContainsKey("ResolveMetadata") -and $null -ne $adapter["ResolveMetadata"])
    $usePageExtractorDownload = (-not $usedCustomResolver) -and (-not (($chosenProto -match 'm3u8') -or ([string](Get-Prop $fmt "url" "") -match '\.m3u8(\?|$)'))) -and ($needsDashMerge -or $isAudioOnly -or (Get-AdapterFlag $adapter "UsePageUrlForDownload" $false))

    $fmtSummary = ($formats | ForEach-Object {
        $fid = [string](Get-Prop $_ "format_id" "?")
        $fres = [string](Get-Prop $_ "resolution" "?")
        if ($fid -eq $chosenFmtId) { "*${fid}(${fres})*" } else { "${fid}(${fres})" }
    }) -join ", "

    $origUrl = [string](Get-Prop $fmt "url" "")
    $origHost = ([System.Uri]$origUrl).Host
    $streamUrl = & $adapter["OptimizeStreamUrl"] $origUrl ([bool]$NoCdnOptimize)
    $cdnHost = ([System.Uri]$streamUrl).Host
    $hideStreamUrl = Get-AdapterFlag $adapter "HideStreamUrl" $false

    if ((-not [string]::IsNullOrWhiteSpace($metaFallbackProxy)) -and [string]::IsNullOrWhiteSpace($Proxy) -and (-not $Direct) -and (-not [string]::IsNullOrWhiteSpace($cdnHost))) {
        try {
            [void][System.Net.Dns]::GetHostAddresses($cdnHost)
        } catch {
            $Proxy = $metaFallbackProxy.Trim()
            $ytBaseArgs += @("--proxy", $Proxy)
            Write-Host ("[{0}] [1/4] 流节点 {1} 本机 DNS 解析失败，自动切换本地代理 {2} 下载..." -f (Get-NowStamp), $cdnHost, $Proxy) -ForegroundColor Yellow
        }
    }

    $isHls = ($chosenProto -match 'm3u8') -or ($streamUrl -match '\.m3u8(\?|$)')

    $safeTitle = (($title -replace '[\r\n\t]+', ' ') -replace '[\\/:*?"<>|]', '_' -replace '\s{2,}', ' ').Trim().TrimEnd('.')
    if ($safeTitle.Length -gt 80) {
        $safeTitle = $safeTitle.Substring(0, 80).Trim().TrimEnd('.')
    }
    if ([string]::IsNullOrWhiteSpace($safeTitle)) {
        $safeTitle = "${platformName}_$vid"
    }

    $rawTs    = Join-Path $resolvedOutDir "${platformName}_$vid.raw.ts"
    $tmpMp4   = Join-Path $resolvedOutDir "${platformName}_$vid.tmp.mp4"
    $finalExt = if ($isAudioOnly) { $chosenExt } elseif ($isHls -or $needsDashMerge -or $chosenExt -eq "mp4") { "mp4" } else { $chosenExt }
    $finalOut = Join-Path $resolvedOutDir "$safeTitle [$vid].$finalExt"
    $tempDownloadPath = if ($isHls) { $rawTs } elseif ($finalExt -eq "mp4") { $tmpMp4 } else { Join-Path $resolvedOutDir "${platformName}_$vid.tmp.$finalExt" }

    $hlsSegDir = Join-Path $resolvedOutDir "${platformName}_$vid.hls_segs"
    $hlsPlan = $null
    $useSegmentedHlsSync = $false
    $hlsInspectNote = ""
    $usedAdapterPlaylist = $false
    $streamCdnNote = ""
    if ($isHls -and $streamUrl -match '^https?://') {
        $m3u8Text = $null
        if ($adapter.ContainsKey("FetchPlaylistText") -and $null -ne $adapter["FetchPlaylistText"]) {
            $m3u8Text = & $adapter["FetchPlaylistText"] $streamUrl $adapterCtx
            $usedAdapterPlaylist = $true
        } else {
            try {
                $m3u8Text = Get-HttpTextContent -TargetUrl $streamUrl -ProxyUrl $Proxy -ForceDirect ([bool]$Direct) -TimeoutSec 15
            } catch {
                $firstErrMsg = $_.Exception.Message
                if ([string]::IsNullOrWhiteSpace($Proxy) -and (-not $Direct)) {
                    $fallbackM3u8Proxy = if (-not [string]::IsNullOrWhiteSpace($metaFallbackProxy)) { $metaFallbackProxy } else { Find-LocalProxy }
                    if (-not [string]::IsNullOrWhiteSpace($fallbackM3u8Proxy)) {
                        try {
                            $m3u8Text = Get-HttpTextContent -TargetUrl $streamUrl -ProxyUrl $fallbackM3u8Proxy -ForceDirect $false -TimeoutSec 15
                            $Proxy = $fallbackM3u8Proxy.Trim()
                            $ytBaseArgs += @("--proxy", $Proxy)
                            Write-Host ("[{0}] [1/4] 直连拉取 HLS 清单失败，自动切换本地代理 {1} 下载..." -f (Get-NowStamp), $Proxy) -ForegroundColor Yellow
                        } catch {
                            if ($isVerbose) {
                                Write-Host ("[{0}] [1/4] HLS 清单预检跳过（回退标准下载）：{1}" -f (Get-NowStamp), $_.Exception.Message) -ForegroundColor DarkGray
                            }
                        }
                    } elseif ($isVerbose) {
                        Write-Host ("[{0}] [1/4] HLS 清单预检跳过（回退标准下载）：{1}" -f (Get-NowStamp), $firstErrMsg) -ForegroundColor DarkGray
                    }
                } elseif ($isVerbose) {
                    Write-Host ("[{0}] [1/4] HLS 清单预检跳过（回退标准下载）：{1}" -f (Get-NowStamp), $firstErrMsg) -ForegroundColor DarkGray
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($m3u8Text)) {
            $parsedHls = Parse-HlsPlaylistGroups -PlaylistUrl $streamUrl -PlaylistText $m3u8Text
            if ((-not $parsedHls.IsMasterPlaylist) -and (-not $parsedHls.HasUnsupportedTags) -and ($parsedHls.TotalSegments -gt 0)) {
                $hlsPlan = $parsedHls
                $useSegmentedHlsSync = ($parsedHls.Groups.Count -gt 1) -or $usedAdapterPlaylist
                if ($parsedHls.Groups.Count -gt 1) {
                    $hlsInspectNote = ("{0} 片 (时长 {1}, 含 {2} 处 DISCONTINUITY -> 启用分段防音画漂移模式)" -f $parsedHls.TotalSegments, (Format-Span $parsedHls.TotalDuration), $parsedHls.DiscontinuityCount)
                } elseif ($usedAdapterPlaylist) {
                    $hlsInspectNote = ("{0} 片 (时长 {1}, 无 DISCONTINUITY -> 启用分段并发下载与对齐封装)" -f $parsedHls.TotalSegments, (Format-Span $parsedHls.TotalDuration))
                } else {
                    $syncWord = if ($CopyAudio) { "标准纯复制模式 (--copy-audio)" } else { "连续 HLS 音画对齐模式" }
                    $hlsInspectNote = ("{0} 片 (时长 {1}, 无 DISCONTINUITY -> {2})" -f $parsedHls.TotalSegments, (Format-Span $parsedHls.TotalDuration), $syncWord)
                }
                if ($usedAdapterPlaylist -and $parsedHls.Groups.Count -gt 0 -and @($parsedHls.Groups[0]).Count -gt 0) {
                    try {
                        $segHost = ([System.Uri]([string]$parsedHls.Groups[0][0].Url)).Host
                        if (-not [string]::IsNullOrWhiteSpace($segHost)) {
                            $streamCdnNote = " (清单来源: $cdnHost)"
                            $cdnHost = $segHost
                            $origHost = $segHost
                        }
                    } catch {}
                }
            }
        }
    }

    $dlLeaf = Split-Path -Leaf $tempDownloadPath
    $partFiles = @(Get-ChildItem -LiteralPath $resolvedOutDir -Filter "$dlLeaf.part*" -ErrorAction SilentlyContinue)
    $partBytes = if ($partFiles.Count -gt 0) { ($partFiles | Measure-Object -Property Length -Sum).Sum } else { 0 }
    $cachedSegCount = 0
    $cachedSegBytes = 0L
    if ($useSegmentedHlsSync -and (Test-Path -LiteralPath $hlsSegDir)) {
        $existingSegs = @(Get-ChildItem -LiteralPath $hlsSegDir -Filter "seg_*.ts" -ErrorAction SilentlyContinue | Where-Object { $_.Length -gt 0 })
        $cachedSegCount = $existingSegs.Count
        if ($cachedSegCount -gt 0) {
            $cachedSegBytes = [long](($existingSegs | Measure-Object -Property Length -Sum).Sum)
        }
    }

    Write-Host ("[{0}] [1/4] 解析完成 (耗时 {1:N2}s)：" -f (Get-NowStamp), $sw1.Elapsed.TotalSeconds) -ForegroundColor Green
    Write-Host ("  视频标题 : {0} (ID: {1} | 解析器: {2})" -f $title, $vid, $extractor)
    Write-Host ("  主播/UP  : {0}{1}" -f $uploader, $(if ($uploadDate) { " | 上传日期: $uploadDate" } else { "" }))
    Write-Host ("  视频时长 : {0} ({1:N0}s) | 选用画质: {2} ({3}) | 协议: {4}" -f $durationStr, $durationSec, $chosenFmtId, $chosenRes, $(if ($isHls) { "HLS(m3u8)" } else { $chosenProto }))
    Write-Host ("  可用格式 : {0}" -f $fmtSummary)
    Write-Host ("  流节点   : {0}{1}{2}" -f $cdnHost, $(if ($origHost -ne $cdnHost) { " (已从 $origHost 切换)" } else { "" }), $streamCdnNote)
    if ($needsDashMerge) {
        $aId = [string](Get-Prop $pairedAudioFmt "format_id" "?")
        $aExt = [string](Get-Prop $pairedAudioFmt "ext" "m4a")
        $aRate = Try-Double ([string](Get-Prop $pairedAudioFmt "abr" ""))
        if ($null -eq $aRate) { $aRate = Try-Double ([string](Get-Prop $pairedAudioFmt "tbr" "")) }
        $aRateTxt = if ($null -ne $aRate -and $aRate -gt 0) { (", {0:N0}kbps" -f $aRate) } else { "" }
        Write-Host ("  音画合并 : 自动搭配音轨 {0} ({1}{2}) -> FFmpeg 无损合流 MP4" -f $aId, $aExt, $aRateTxt) -ForegroundColor Cyan
    } elseif ($isAudioOnly) {
        Write-Host ("  输出模式 : 纯音频 ({0})" -f $finalExt) -ForegroundColor Cyan
    }
    if (-not [string]::IsNullOrWhiteSpace($hlsInspectNote)) {
        Write-Host ("  HLS 切片 : {0}" -f $hlsInspectNote) -ForegroundColor $(if ($useSegmentedHlsSync) { "Cyan" } else { "Gray" })
    }
    if ($cachedSegCount -gt 0) {
        Write-Host ("  断点缓存 : 发现 {0} 个已下载 HLS 分片（{1}），将自动续传" -f $cachedSegCount, (Format-Size $cachedSegBytes)) -ForegroundColor Yellow
    } elseif ($partFiles.Count -gt 0) {
        Write-Host ("  断点缓存 : 发现 {0} 个残余分片文件，已缓存 {1}，将自动续传" -f $partFiles.Count, (Format-Size $partBytes)) -ForegroundColor Yellow
    }
    Write-Host ("  最终输出 : {0}" -f $finalOut)

    if ($DryRun) {
        Write-Host "[DryRun] 工具与路径校验：" -ForegroundColor Yellow
        Write-Host "  yt-dlp : $YtDlp"
        Write-Host "  ffmpeg : $Ffmpeg"
        Write-Host "  ffprobe: $Ffprobe"
        Write-Host "  tempDl : $(if ($useSegmentedHlsSync) { $hlsSegDir } else { $tempDownloadPath })"
        Write-Host "  tempMp4: $tmpMp4"
        if ($needsDashMerge) {
            Write-Host "  mode   : yt-dlp DASH merge ($chosenFmtId+$($pairedAudioFmt.format_id))"
        } elseif ($isAudioOnly) {
            Write-Host "  mode   : yt-dlp audio-only ($chosenFmtId)"
        }
        $displayUrl = if ($hideStreamUrl) { "https://$cdnHost/..." } else { $streamUrl }
        Write-Host "  stream : $displayUrl"
        exit 0
    }

    # ---------------- 阶段 2/4：并发下载 ----------------
    $currentStage = "2/4 下载视频流"
    $sw2 = [System.Diagnostics.Stopwatch]::StartNew()

    $canInPlace = $false
    if ((-not [Console]::IsOutputRedirected) -and (-not $isVerbose)) {
        try {
            if ([Console]::WindowWidth -ge 40) {
                $canInPlace = $true
            }
        } catch {
            $canInPlace = $false
        }
    }

    $refreshHint = if ($canInPlace) { "原位刷新实时进度" } else { "滚动输出实时进度" }
    $modeLabel = if ($useSegmentedHlsSync) { "HLS 分组防漂移并发" } else { "线程并发" }
    Write-Host ("[{0}] [2/4] 开始下载视频流（{1} {2}，{3}）..." -f (Get-NowStamp), $Threads, $modeLabel, $refreshHint) -ForegroundColor Cyan

    $script:inPlaceActive = $false

    function Clear-InPlaceProgress {
        if (-not $script:inPlaceActive) { return }
        $winW = 80
        try { $winW = [Console]::WindowWidth } catch {}
        $maxCols = [math]::Max(39, $winW - 1)
        $blank = " " * $maxCols
        $topRow = [math]::Max(0, [Console]::CursorTop - 1)
        [Console]::SetCursorPosition(0, $topRow)
        [Console]::Write($blank + [Environment]::NewLine + $blank)
        [Console]::SetCursorPosition(0, $topRow)
        $script:inPlaceActive = $false
    }

    function Write-InPlaceProgress {
        param([string]$Line1, [string]$Line2)
        $winW = 80
        try { $winW = [Console]::WindowWidth } catch {}
        $maxCols = [math]::Max(39, $winW - 1)
        $out1 = Fit-ConsoleLine -Text $Line1 -MaxCols $maxCols
        $out2 = Fit-ConsoleLine -Text $Line2 -MaxCols $maxCols
        if ($script:inPlaceActive) {
            $topRow = [math]::Max(0, [Console]::CursorTop - 1)
            [Console]::SetCursorPosition(0, $topRow)
        }
        [Console]::Write($out1 + [Environment]::NewLine + $out2)
        $script:inPlaceActive = $true
    }

    $dlFileSize = 0L
    $hlsGroupSegmentFiles = @()

    if ($useSegmentedHlsSync) {
        New-Item -ItemType Directory -Force -Path $hlsSegDir | Out-Null
        Ensure-HlsDownloaderType

        $segUrlList = New-Object System.Collections.Generic.List[string]
        $segPathList = New-Object System.Collections.Generic.List[string]
        $groupPathsList = New-Object System.Collections.Generic.List[object]
        $segCounter = 0
        for ($g = 0; $g -lt $hlsPlan.Groups.Count; $g++) {
            $gFiles = New-Object System.Collections.Generic.List[string]
            foreach ($segObj in $hlsPlan.Groups[$g]) {
                $segPath = Join-Path $hlsSegDir ("seg_{0:D5}.ts" -f $segCounter)
                $segUrlList.Add([string]$segObj.Url)
                $segPathList.Add($segPath)
                $gFiles.Add($segPath)
                $segCounter++
            }
            $groupPathsList.Add(@($gFiles.ToArray()))
        }
        $hlsGroupSegmentFiles = @($groupPathsList.ToArray())

        $dlState = [VideoDlHlsState]::new()
        $dlState.TotalCount = $segCounter
        $urlArr = $segUrlList.ToArray()
        $pathArr = $segPathList.ToArray()
        $forceDirectBool = [bool]$Direct
        $proxyStr = if ([string]::IsNullOrWhiteSpace($Proxy)) { "" } else { $Proxy.Trim() }

        $dlTask = [VideoDlHlsDownloader]::StartDownloadAll($urlArr, $pathArr, $proxyStr, $forceDirectBool, $Threads, $dlState)

        $prevTime = 0.0
        $prevBytes = 0L
        $prevDone = -1
        $lastShownElapsed = -1.0

        try {
            while (-not $dlTask.IsCompleted -or ($prevDone -lt $dlState.CompletedCount)) {
                Start-Sleep -Milliseconds 400
                $curDone = $dlState.CompletedCount
                $curBytes = $dlState.DownloadedBytes
                $curElapsed = $sw2.Elapsed.TotalSeconds

                $shouldRender = $dlTask.IsCompleted -or ($curDone -ne $prevDone) -or (($curElapsed - $lastShownElapsed) -ge 0.5)
                if ($shouldRender) {
                    $dt = $curElapsed - $prevTime
                    $db = $curBytes - $prevBytes
                    $instSpd = if ($dt -ge 0.25 -and $db -gt 0) { [double]$db / $dt } elseif ($curElapsed -ge 0.5 -and $curBytes -gt 0) { [double]$curBytes / $curElapsed } else { 0.0 }
                    if ($dt -ge 0.5) {
                        $prevTime = $curElapsed
                        $prevBytes = $curBytes
                    }
                    $prevDone = $curDone
                    $lastShownElapsed = $curElapsed

                    $pct = if ($segCounter -gt 0) { [math]::Min(100.0, ([double]$curDone / [double]$segCounter) * 100.0) } else { 0.0 }
                    $bar = Get-ProgressBar -Percent $pct -Width 20
                    $pctText = ("{0,5:N1}%" -f $pct)
                    $fragRem = [math]::Max(0, $segCounter - $curDone)
                    $fragText = (" | 分片 {0}/{1}(剩{2})" -f $curDone, $segCounter, $fragRem)

                    $totEst = if ($curDone -gt 0 -and $curBytes -gt 0) { ([double]$curBytes / [double]$curDone) * [double]$segCounter } else { $null }
                    $dlText = Format-Size $curBytes
                    $totText = if ($null -ne $totEst) { "~" + (Format-Size $totEst) } else { "未知" }
                    $remText = if ($null -ne $totEst -and $totEst -ge $curBytes) { Format-Size ($totEst - $curBytes) } else { "--" }

                    $instSpdText = if ($instSpd -gt 0) { ("{0}({1:N1}Mbps)" -f (Format-Speed $instSpd), ($instSpd * 8.0 / 1000000.0)) } else { "计算中" }
                    $avgSpdText = if ($curElapsed -ge 0.5 -and $curBytes -gt 0) { Format-Speed ($curBytes / $curElapsed) } else { "--" }
                    $elapsedText = Format-Span $curElapsed

                    $etaSec = if ($curDone -eq $segCounter) { 0.0 } elseif ($curDone -ge 5 -and $curElapsed -ge 1.0 -and $curDone -gt 0) {
                        (($curElapsed / [double]$curDone) * [double]$fragRem)
                    } else { $null }
                    $etaText = if ($null -ne $etaSec) {
                        $finishWall = (Get-Date).AddSeconds($etaSec).ToString("HH:mm:ss")
                        ("{0}(预计{1})" -f (Format-Span $etaSec), $finishWall)
                    } else {
                        "计算中"
                    }

                    $line1 = ("[{0}] {1} {2}{3} | {4} / {5} (余{6})" -f (Get-NowStamp), $bar, $pctText, $fragText, $dlText, $totText, $remText)
                    $line2 = ("           瞬时 {0} | 均速 {1} | 已用 {2} | 剩余 {3}" -f $instSpdText, $avgSpdText, $elapsedText, $etaText)
                    if ($canInPlace) {
                        Write-InPlaceProgress -Line1 $line1 -Line2 $line2
                    } else {
                        Write-Host ("{0} | 瞬时 {1} 均速 {2} | 已用 {3} 剩余 {4}" -f $line1, $instSpdText, $avgSpdText, $elapsedText, $etaText)
                    }
                    Set-ConsoleTitleSafe ("[{0}] {1} | 剩余 {2}{3} - VideoDL" -f $pctText.Trim(), $instSpdText, $etaText, $fragText)
                }
                if ($dlTask.IsCompleted -and $prevDone -eq $dlState.CompletedCount) { break }
            }
            $dlTask.GetAwaiter().GetResult()
        } finally {
            if ($script:inPlaceActive) {
                [Console]::WriteLine()
                $script:inPlaceActive = $false
            }
        }

        $retryCount = $dlState.RetryCount
        if ($dlState.FailedCount -gt 0 -or $dlState.CompletedCount -lt $segCounter) {
            throw ("HLS 分片下载失败 ({0} 个分片未完成): {1}；重新运行相同命令可断点续传。" -f ($segCounter - $dlState.CompletedCount), $dlState.LastError)
        }
        $dlFileSize = [long]$dlState.DownloadedBytes
    } else {
        $dlFormatArgs = @()
        $dlTargetUrl = $streamUrl
        if ($usePageExtractorDownload) {
            $ytFormatSpec = if ($needsDashMerge) { "$chosenFmtId+$($pairedAudioFmt.format_id)" } else { $chosenFmtId }
            $dlFormatArgs = @("-f", $ytFormatSpec)
            if ($needsDashMerge) {
                $dlFormatArgs += @("--merge-output-format", "mp4", "--postprocessor-args", "Merger+ffmpeg_o:-movflags +faststart")
            }
            $dlTargetUrl = $Url
        }
        $dlArgs = $ytBaseArgs + @(
            "-N", $Threads,
            "--retries", "15",
            "--fragment-retries", "15",
            "--retry-sleep", "fragment:1",
            "--newline",
            "--progress-delta", "0.5",
            "--console-title",
            "--progress-template", "download:VPROG|%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(progress.elapsed)s|%(progress.eta)s|%(progress.fragment_index)s|%(progress.fragment_count)s",
            "--progress-template", "download-title:[%(progress._percent_str)s] %(progress._speed_str)s ETA %(progress._eta_str)s (%(progress.fragment_index)s/%(progress.fragment_count)s) - VideoDL"
        ) + $dlFormatArgs + @(
            "-o", $tempDownloadPath,
            $dlTargetUrl
        )
        if ($hideStreamUrl) {
            # yt-dlp 的普通日志和 -v 都会打印带签名的播放地址。
            $dlArgs = @("--quiet", "--progress") + $dlArgs
        } elseif ($isVerbose) {
            $dlArgs = @("-v") + $dlArgs
        }

        $prevUnbuf = $env:PYTHONUNBUFFERED
        $prevIoEnc = $env:PYTHONIOENCODING
        $prevEap   = $ErrorActionPreference
        $env:PYTHONUNBUFFERED = "1"
        $env:PYTHONIOENCODING = "utf-8"
        $ErrorActionPreference = "Continue"

        try {
            & $YtDlp @dlArgs 2>&1 | ForEach-Object {
                $isErrRec = ($_ -is [System.Management.Automation.ErrorRecord])
                $line = if ($isErrRec) { $_.Exception.Message } else { [string]$_ }
                if ($line.StartsWith("VPROG|")) {
                    $parts = $line.Split("|")
                    if ($parts.Count -ge 10) {
                        $status   = $parts[1]
                        $dlBytes  = Try-Double $parts[2]
                        $totExact = Try-Double $parts[3]
                        $totEst   = Try-Double $parts[4]
                        $spd      = Try-Double $parts[5]
                        $elapsed  = Try-Double $parts[6]
                        $eta      = Try-Double $parts[7]
                        $fragIdx  = Try-Int $parts[8]
                        $fragCnt  = Try-Int $parts[9]

                        $isEst = $false
                        $totBytes = $null
                        if ($null -ne $totExact -and $totExact -gt 0) {
                            $totBytes = $totExact
                        } elseif ($null -ne $totEst -and $totEst -gt 0) {
                            $totBytes = $totEst
                            $isEst = $true
                        }

                        $pct = 0.0
                        $pctText = " --.-%"
                        if ($null -ne $dlBytes -and $null -ne $totBytes -and $totBytes -gt 0) {
                            $pct = [math]::Min(100.0, ($dlBytes / $totBytes) * 100.0)
                            $pctText = ("{0,5:N1}%" -f $pct)
                        }
                        $bar = Get-ProgressBar -Percent $pct -Width 20

                        $dlText = if ($null -ne $dlBytes) { Format-Size $dlBytes } else { "--" }
                        $totText = if ($null -ne $totBytes) { ($(if ($isEst) { "~" } else { "" }) + (Format-Size $totBytes)) } else { "未知" }
                        $remText = if ($null -ne $dlBytes -and $null -ne $totBytes -and $totBytes -ge $dlBytes) { Format-Size ($totBytes - $dlBytes) } else { "--" }

                        $fragText = ""
                        if ($null -ne $fragCnt -and $fragCnt -gt 0 -and $null -ne $fragIdx) {
                            $fragRem = [math]::Max(0, $fragCnt - $fragIdx)
                            $fragText = (" | 分片 {0}/{1}(剩{2})" -f $fragIdx, $fragCnt, $fragRem)
                        }

                        $instSpdText = if ($null -ne $spd -and $spd -gt 0) {
                            ("{0}({1:N1}Mbps)" -f (Format-Speed $spd), ($spd * 8.0 / 1000000.0))
                        } else {
                            "计算中"
                        }

                        $avgSpdText = if ($null -ne $dlBytes -and $null -ne $elapsed -and $elapsed -ge 1.0) {
                            Format-Speed ($dlBytes / $elapsed)
                        } else {
                            "--"
                        }

                        $elapsedText = if ($null -ne $elapsed) { Format-Span $elapsed } else { Format-Span $sw2.Elapsed.TotalSeconds }
                        $etaText = if ($null -ne $eta -and $eta -ge 0) {
                            $finishWall = (Get-Date).AddSeconds($eta).ToString("HH:mm:ss")
                            ("{0}(预计{1})" -f (Format-Span $eta), $finishWall)
                        } elseif ($status -eq "finished") {
                            "00:00:00"
                        } else {
                            "计算中"
                        }

                        $line1 = ("[{0}] {1} {2}{3} | {4} / {5} (余{6})" -f (Get-NowStamp), $bar, $pctText, $fragText, $dlText, $totText, $remText)
                        $line2 = ("           瞬时 {0} | 均速 {1} | 已用 {2} | 剩余 {3}" -f $instSpdText, $avgSpdText, $elapsedText, $etaText)

                        if ($canInPlace) {
                            Write-InPlaceProgress -Line1 $line1 -Line2 $line2
                        } else {
                            Write-Host ("{0} | 瞬时 {1} 均速 {2} | 已用 {3} 剩余 {4}" -f $line1, $instSpdText, $avgSpdText, $elapsedText, $etaText)
                        }

                        Set-ConsoleTitleSafe ("[{0}] {1} | 剩余 {2}{3} - VideoDL" -f $pctText.Trim(), $instSpdText, $etaText, $fragText)
                    }
                } elseif (-not [string]::IsNullOrWhiteSpace($line)) {
                    if ($hideStreamUrl) {
                        $line = $line -replace 'https?://\S+', "https://$cdnHost/..." -replace '\?[\w-]+=\S+', '?...'
                    }
                    if ($canInPlace) {
                        Clear-InPlaceProgress
                    }
                    if ($line -match 'Retrying') {
                        $retryCount++
                        Write-Host ("[{0}] [重试 #{1}] {2}" -f (Get-NowStamp), $retryCount, $line) -ForegroundColor Yellow
                    } elseif ($line -match '^WARNING:') {
                        Write-Host ("[{0}] {1}" -f (Get-NowStamp), $line) -ForegroundColor Yellow
                    } elseif ($line -match '^ERROR:') {
                        Write-Host ("[{0}] {1}" -f (Get-NowStamp), $line) -ForegroundColor Red
                    } elseif ($line -match '^\[(hlsnative|info|generic)\]') {
                        Write-Host ("[{0}] {1}" -f (Get-NowStamp), $line) -ForegroundColor DarkCyan
                    } else {
                        Write-Host ("[{0}] {1}" -f (Get-NowStamp), $line)
                    }
                }
            }
        } finally {
            if ($script:inPlaceActive) {
                [Console]::WriteLine()
                $script:inPlaceActive = $false
            }
            $ErrorActionPreference = $prevEap
            $env:PYTHONUNBUFFERED = $prevUnbuf
            $env:PYTHONIOENCODING = $prevIoEnc
        }

        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tempDownloadPath)) {
            throw "下载失败或未完成（EXIT=$LASTEXITCODE）。若保留有 .part 文件，重新运行相同命令可断点续传。"
        }
        $dlFileSize = (Get-Item -LiteralPath $tempDownloadPath).Length
    }

    $sw2.Stop()
    $stageTimes["下载流"] = $sw2.Elapsed.TotalSeconds
    $avgDlSpeed = if ($sw2.Elapsed.TotalSeconds -gt 0) { [double]$dlFileSize / $sw2.Elapsed.TotalSeconds } else { 0.0 }
    Write-Host ("[{0}] [2/4] 下载完成：文件大小 {1} ({2:N0} bytes) | 耗时 {3} | 全程均速 {4} ({5:N1} Mbps) | 重试次数 {6}" -f `
        (Get-NowStamp), (Format-Size $dlFileSize), $dlFileSize, (Format-Span $sw2.Elapsed.TotalSeconds), (Format-Speed $avgDlSpeed), ($avgDlSpeed * 8.0 / 1000000.0), $retryCount) -ForegroundColor Green

    # ---------------- 阶段 3/4：FFmpeg 音画同步封装 ----------------
    $currentStage = "3/4 FFmpeg 音画同步封装 MP4"
    $sw3 = [System.Diagnostics.Stopwatch]::StartNew()
    if ($isHls) {
        if (Test-Path -LiteralPath $tmpMp4) {
            Remove-Item -LiteralPath $tmpMp4 -Force
        }
        Set-ConsoleTitleSafe "封装同步 MP4 中... - VideoDL"

        if ($useSegmentedHlsSync) {
            Write-Host ("[{0}] [3/4] 正在按 {1} 个 HLS 连续区间分段对齐封装（视频无损直拷 + 音频时间戳对齐）..." -f (Get-NowStamp), $hlsGroupSegmentFiles.Count) -ForegroundColor Cyan

            $groupMetas = New-Object System.Collections.Generic.List[object]
            $refSampleRate = 44100
            $refChannels = 2
            $refBitrate = "192k"
            $foundRefAudio = $false

            for ($gIdx = 0; $gIdx -lt $hlsGroupSegmentFiles.Count; $gIdx++) {
                $segPaths = @($hlsGroupSegmentFiles[$gIdx])
                if ($segPaths.Count -eq 0) { continue }
                $groupTs = Join-Path $hlsSegDir ("group_{0:D3}.ts" -f $gIdx)
                Concatenate-BinaryFiles -InputFiles $segPaths -OutputFile $groupTs
                $probe = Invoke-FfprobeJson -FfprobePath $Ffprobe -MediaPath $groupTs
                $streams = @(Get-Prop $probe "streams" @())
                $vStream = $streams | Where-Object { (Get-Prop $_ "codec_type" "") -eq "video" } | Select-Object -First 1
                $aStream = $streams | Where-Object { (Get-Prop $_ "codec_type" "") -eq "audio" } | Select-Object -First 1
                if ($null -eq $vStream) {
                    if (-not $KeepTs) { Remove-Item -LiteralPath $groupTs -Force -ErrorAction SilentlyContinue }
                    continue
                }
                if (-not $foundRefAudio -and $null -ne $aStream) {
                    $srVal = Try-Int ([string](Get-Prop $aStream "sample_rate" "44100"))
                    $chVal = Try-Int ([string](Get-Prop $aStream "channels" "2"))
                    if ($null -ne $srVal -and $srVal -gt 0) { $refSampleRate = $srVal }
                    if ($null -ne $chVal -and $chVal -gt 0) { $refChannels = $chVal }
                    $foundRefAudio = $true
                }
                $groupMetas.Add([pscustomobject]@{
                    GroupIndex = $gIdx
                    TsPath     = $groupTs
                    HasAudio   = ($null -ne $aStream)
                    SegCount   = $segPaths.Count
                })
            }

            if ($groupMetas.Count -eq 0) {
                throw "未在 HLS 分片中检测到有效视频流，分片目录已保留在: $hlsSegDir"
            }

            $groupMp4Names = New-Object System.Collections.Generic.List[string]
            $chLayout = if ($refChannels -eq 1) { "mono" } else { "stereo" }

            for ($mIdx = 0; $mIdx -lt $groupMetas.Count; $mIdx++) {
                $gm = $groupMetas[$mIdx]
                $gMp4Name = ("group_{0:D3}.mp4" -f $gm.GroupIndex)
                $gMp4Path = Join-Path $hlsSegDir $gMp4Name
                if (Test-Path -LiteralPath $gMp4Path) { Remove-Item -LiteralPath $gMp4Path -Force }

                if ($gm.HasAudio) {
                    $ffArgs = @(
                        "-y", "-hide_banner", "-loglevel", "warning",
                        "-fflags", "+genpts",
                        "-i", $gm.TsPath,
                        "-map", "0:v:0", "-map", "0:a:0",
                        "-c:v", "copy", "-video_track_timescale", "90000",
                        "-c:a", "aac", "-ar", "$refSampleRate", "-ac", "$refChannels", "-b:a", $refBitrate,
                        "-af", "aresample=async=1:min_hard_comp=0.100000:first_pts=0,apad",
                        "-shortest", "-avoid_negative_ts", "make_zero", "-max_interleave_delta", "0",
                        $gMp4Path
                    )
                } else {
                    $ffArgs = @(
                        "-y", "-hide_banner", "-loglevel", "warning",
                        "-fflags", "+genpts",
                        "-i", $gm.TsPath,
                        "-f", "lavfi", "-i", "anullsrc=channel_layout=${chLayout}:sample_rate=${refSampleRate}",
                        "-map", "0:v:0", "-map", "1:a:0",
                        "-c:v", "copy", "-video_track_timescale", "90000",
                        "-c:a", "aac", "-ar", "$refSampleRate", "-ac", "$refChannels", "-b:a", $refBitrate,
                        "-shortest", "-avoid_negative_ts", "make_zero",
                        $gMp4Path
                    )
                }

                [void](Invoke-FfmpegChecked -FfmpegPath $Ffmpeg -Arguments $ffArgs -ErrorContext ("分段 #{0} FFmpeg 同步封装失败" -f ($mIdx + 1)))
                $groupMp4Names.Add($gMp4Name)
                if (-not $KeepTs) {
                    Remove-Item -LiteralPath $gm.TsPath -Force -ErrorAction SilentlyContinue
                }
                $audioModeNote = if ($gm.HasAudio) { "音画对齐" } else { "纯画面补静音轨" }
                Write-Host ("[{0}] [3/4] 分段同步封装 ({1}/{2}) 完成：{3} 片 ({4})" -f (Get-NowStamp), ($mIdx + 1), $groupMetas.Count, $gm.SegCount, $audioModeNote) -ForegroundColor DarkCyan
            }

            $concatListPath = Join-Path $hlsSegDir "concat_list.txt"
            $concatLines = $groupMp4Names | ForEach-Object { "file '$_'" }
            [System.IO.File]::WriteAllLines($concatListPath, [string[]]$concatLines, [System.Text.UTF8Encoding]::new($false))

            $concatArgs = @(
                "-y", "-hide_banner", "-loglevel", "warning",
                "-f", "concat", "-safe", "0",
                "-i", $concatListPath,
                "-c", "copy", "-movflags", "+faststart",
                $tmpMp4
            )
            [void](Invoke-FfmpegChecked -FfmpegPath $Ffmpeg -Arguments $concatArgs -ErrorContext "FFmpeg 合并分段 MP4 失败")
        } else {
            $probe = Invoke-FfprobeJson -FfprobePath $Ffprobe -MediaPath $rawTs
            $streams = @(Get-Prop $probe "streams" @())
            $hasAudio = ($null -ne ($streams | Where-Object { (Get-Prop $_ "codec_type" "") -eq "audio" } | Select-Object -First 1))

            if ($hasAudio -and (-not $CopyAudio)) {
                Write-Host ("[{0}] [3/4] 正在使用 FFmpeg 封装 Fast-Start MP4（视频无损直拷 + 音频时间戳对齐）..." -f (Get-NowStamp)) -ForegroundColor Cyan
                $ffArgs = @(
                    "-y", "-hide_banner", "-loglevel", "warning",
                    "-fflags", "+genpts",
                    "-i", $rawTs,
                    "-map", "0:v:0", "-map", "0:a:0",
                    "-c:v", "copy", "-video_track_timescale", "90000",
                    "-c:a", "aac", "-b:a", "192k",
                    "-af", "aresample=async=1:min_hard_comp=0.100000:first_pts=0",
                    "-avoid_negative_ts", "make_zero", "-movflags", "+faststart",
                    $tmpMp4
                )
            } else {
                Write-Host ("[{0}] [3/4] 正在使用 FFmpeg 无损直拷封装 Fast-Start MP4..." -f (Get-NowStamp)) -ForegroundColor Cyan
                $ffArgs = @(
                    "-y", "-hide_banner", "-loglevel", "warning",
                    "-fflags", "+genpts",
                    "-i", $rawTs,
                    "-c", "copy", "-movflags", "+faststart",
                    $tmpMp4
                )
            }
            [void](Invoke-FfmpegChecked -FfmpegPath $Ffmpeg -Arguments $ffArgs -ErrorContext "FFmpeg 封装失败，原始 TS 已保留在: $rawTs")
        }

        if (-not (Test-Path -LiteralPath $tmpMp4)) {
            throw "FFmpeg 封装后未生成输出文件: $tmpMp4"
        }
        $sw3.Stop()
        $stageTimes["无损封装"] = $sw3.Elapsed.TotalSeconds

        $mp4Size = (Get-Item -LiteralPath $tmpMp4).Length
        if ($mp4Size -le 0) {
            throw "封装后的 MP4 文件大小为 0"
        }
        $remuxSpeed = if ($sw3.Elapsed.TotalSeconds -gt 0) { [double]$dlFileSize / $sw3.Elapsed.TotalSeconds } else { 0.0 }
        $ratioPct = if ($dlFileSize -gt 0) { ($mp4Size / [double]$dlFileSize) * 100.0 } else { 100.0 }
        Write-Host ("[{0}] [3/4] 封装完成：TS {1} -> MP4 {2} ({3:N1}%，去除 TS 包头开销) | 耗时 {4} | 处理速度 {5}" -f `
            (Get-NowStamp), (Format-Size $dlFileSize), (Format-Size $mp4Size), $ratioPct, (Format-Span $sw3.Elapsed.TotalSeconds), (Format-Speed $remuxSpeed)) -ForegroundColor Green
    } else {
        $sw3.Stop()
        $stageTimes["无损封装"] = 0.0
        Write-Host ("[{0}] [3/4] 非 HLS 流（{1}），跳过 TS 转封装阶段。" -f (Get-NowStamp), $finalExt) -ForegroundColor DarkCyan
    }

    # ---------------- 阶段 4/4：校验与收尾 ----------------
    $currentStage = "4/4 校验轨道与清理收尾"
    $sw4 = [System.Diagnostics.Stopwatch]::StartNew()
    $targetToCheck = if ($isHls -or $finalExt -eq "mp4") { $tmpMp4 } else { $tempDownloadPath }

    if ($finalExt -in @("mp4", "m4a", "mkv", "webm")) {
        Write-Host ("[{0}] [4/4] 正在使用 FFprobe 校验音视频轨道与同步状态..." -f (Get-NowStamp)) -ForegroundColor Cyan
        $probeOut = Invoke-FfprobeJson -FfprobePath $Ffprobe -MediaPath $targetToCheck
        $outFmt = Get-Prop $probeOut "format" $null
        $outStreams = @(Get-Prop $probeOut "streams" @())
        $vOut = $outStreams | Where-Object { (Get-Prop $_ "codec_type" "") -eq "video" } | Select-Object -First 1
        $aOut = $outStreams | Where-Object { (Get-Prop $_ "codec_type" "") -eq "audio" } | Select-Object -First 1

        $vDur = $null
        $aDur = $null
        if ($null -ne $vOut) {
            $vc = [string](Get-Prop $vOut "codec_name" "?")
            $vw = [string](Get-Prop $vOut "width" "?")
            $vh = [string](Get-Prop $vOut "height" "?")
            $vfps = [string](Get-Prop $vOut "avg_frame_rate" "?")
            $vDur = Try-Double ([string](Get-Prop $vOut "duration" ""))
            $vDurTxt = if ($null -ne $vDur) { ("{0:N2}s ({1})" -f $vDur, (Format-Span $vDur)) } else { "未知" }
            Write-Host ("  视频轨 : {0} | {1}x{2} | fps={3} | 时长 {4}" -f $vc, $vw, $vh, $vfps, $vDurTxt) -ForegroundColor DarkGray
        }
        if ($null -ne $aOut) {
            $ac = [string](Get-Prop $aOut "codec_name" "?")
            $asr = [string](Get-Prop $aOut "sample_rate" "?")
            $ach = [string](Get-Prop $aOut "channels" "?")
            $aDur = Try-Double ([string](Get-Prop $aOut "duration" ""))
            $aDurTxt = if ($null -ne $aDur) { ("{0:N2}s ({1})" -f $aDur, (Format-Span $aDur)) } else { "未知" }
            Write-Host ("  音频轨 : {0} | {1}Hz | {2}ch | 时长 {3}" -f $ac, $asr, $ach, $aDurTxt) -ForegroundColor DarkGray
        }
        if ($null -ne $vDur -and $null -ne $aDur) {
            $avDiff = [math]::Abs($vDur - $aDur)
            $syncColor = if ($avDiff -le 0.5) { "Green" } else { "Yellow" }
            Write-Host ("  音画同步校验: 视频 {0:N3}s | 音频 {1:N3}s | 时长差 {2:N3}s" -f $vDur, $aDur, $avDiff) -ForegroundColor $syncColor
        }
        if ($isVerbose -and $null -ne $outFmt) {
            Write-Host ("  容器格式: {0} | 码率 {1} bps" -f (Get-Prop $outFmt "format_name" "?"), (Get-Prop $outFmt "bit_rate" "?")) -ForegroundColor DarkGray
        }
    }

    Move-Item -LiteralPath $targetToCheck -Destination $finalOut -Force
    $cleanedText = "无临时 TS 需清理"
    if ($isHls) {
        if (-not $KeepTs) {
            if ($useSegmentedHlsSync) {
                Remove-Item -LiteralPath $hlsSegDir -Recurse -Force -ErrorAction SilentlyContinue
                $cleanedText = "已清理 HLS 临时分片目录，释放空间 $(Format-Size $dlFileSize)"
            } else {
                Remove-Item -LiteralPath $rawTs -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath "$rawTs.ytdl" -Force -ErrorAction SilentlyContinue
                $cleanedText = "已清理临时 TS，释放空间 $(Format-Size $dlFileSize)"
            }
        } else {
            if ($useSegmentedHlsSync) {
                $cleanedText = "已保留 HLS 临时分片目录 ($hlsSegDir)"
            } else {
                $cleanedText = "已保留原始 TS ($rawTs)"
            }
        }
    }
    $sw4.Stop()
    $stageTimes["校验收尾"] = $sw4.Elapsed.TotalSeconds
    $totalWatch.Stop()

    $finalSize = (Get-Item -LiteralPath $finalOut).Length
    $freeBytesEnd = Get-FreeDriveBytes $resolvedOutDir

    Write-Host "========================================================================" -ForegroundColor Green
    Write-Host ("[{0}] 全部完成！" -f (Get-NowStamp)) -ForegroundColor Green
    Write-Host ("  输出文件 : {0}" -f $finalOut)
    Write-Host ("  文件大小 : {0} ({1:N0} bytes)" -f (Format-Size $finalSize), $finalSize)
    Write-Host ("  画质时长 : {0} ({1}) | {2}" -f $chosenFmtId, $chosenRes, $durationStr)
    Write-Host ("  分阶段耗时: 解析 {0:N1}s | 下载 {1} | 封装 {2:N1}s | 校验 {3:N1}s | 总计 {4}" -f `
        $stageTimes["解析元数据"], (Format-Span $stageTimes["下载流"]), $stageTimes["无损封装"], $stageTimes["校验收尾"], (Format-Span $totalWatch.Elapsed.TotalSeconds))
    Write-Host ("  下载统计 : 全程均速 {0} ({1:N1} Mbps) | 重试 {2} 次" -f (Format-Speed $avgDlSpeed), ($avgDlSpeed * 8.0 / 1000000.0), $retryCount)
    Write-Host ("  磁盘状态 : {0}{1}" -f $cleanedText, $(if ($null -ne $freeBytesEnd) { " | 剩余可用 $(Format-Size $freeBytesEnd)" } else { "" }))
    Write-Host "========================================================================" -ForegroundColor Green
    Set-ConsoleTitleSafe ("完成: {0} ({1}) - VideoDL" -f $safeTitle, (Format-Size $finalSize))
} catch {
    $totalWatch.Stop()
    Write-Host ""
    Write-Host ("[{0}] [失败] 阶段 [{1}] 出错（已运行 {2}）：{3}" -f (Get-NowStamp), $currentStage, (Format-Span $totalWatch.Elapsed.TotalSeconds), $_.Exception.Message) -ForegroundColor Red
    if (-not [string]::IsNullOrWhiteSpace($tempDownloadPath)) {
        $dir = Split-Path -Parent $tempDownloadPath
        $leaf = Split-Path -Leaf $tempDownloadPath
        $parts = @(Get-ChildItem -LiteralPath $dir -Filter "$leaf.part*" -ErrorAction SilentlyContinue)
        if ($parts.Count -gt 0) {
            $pBytes = ($parts | Measure-Object -Property Length -Sum).Sum
            Write-Host ("  已保留 {0} 个断点缓存文件（共 {1}），直接重新执行相同命令即可继续下载。" -f $parts.Count, (Format-Size $pBytes)) -ForegroundColor Yellow
        }
    }
    if ($currentStage -like "2/4*" -and [string]::IsNullOrWhiteSpace($Proxy) -and $null -ne $adapter -and -not [string]::IsNullOrWhiteSpace([string]$adapter["ProxyHint"])) {
        Write-Host ("  {0}" -f $adapter["ProxyHint"]) -ForegroundColor Yellow
    }
    Set-ConsoleTitleSafe "下载失败 - VideoDL"
    exit 1
} finally {
    if (-not [string]::IsNullOrWhiteSpace($tempCookieFile)) {
        Remove-Item -LiteralPath $tempCookieFile -Force -ErrorAction SilentlyContinue
    }
}
