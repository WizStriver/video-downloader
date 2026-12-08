<#
.SYNOPSIS
    虎牙视频无损下载与 MP4 封装脚本
.DESCRIPTION
    使用仓库内置的便携版 yt-dlp 与 GPAC (gpac / mp4box)，自动优选阿里云 CDN 节点，
    默认直连下载（如本地网络对虎牙 CDN 限速或超时，可按需通过 -Proxy 指定代理），
    完成后无损封装为 Fast-Start 标准 MP4。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Url,

    [ValidateSet("1080P", "720P", "360P")]
    [string]$Quality = "1080P",

    [string]$Proxy = "",

    [string]$OutDir = "$env:USERPROFILE\Downloads",

    [int]$Threads = 24,

    [switch]$KeepTs,

    [switch]$NoAliCdn,

    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)

$RepoRoot = Split-Path -Parent $PSScriptRoot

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

$YtDlp  = Resolve-ToolPath -BundledRelativePath "tools\yt-dlp\yt-dlp.exe" -CommandName "yt-dlp"
$Gpac   = Resolve-ToolPath -BundledRelativePath "tools\gpac\gpac.exe"     -CommandName "gpac"
$Mp4Box = Resolve-ToolPath -BundledRelativePath "tools\gpac\mp4box.exe"   -CommandName "mp4box"

$ytBaseArgs = @("--no-update")
if (-not [string]::IsNullOrWhiteSpace($Proxy)) {
    $ytBaseArgs += @("--proxy", $Proxy.Trim())
}

Write-Host "[1/4] 解析虎牙视频信息: $Url" -ForegroundColor Cyan
# liveapi.huya.com 通常直连更快；若直连失败且配置了代理，则自动回退到代理重试
$jsonRaw = & $YtDlp --no-update -j $Url 2>$null
if (($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($jsonRaw)) -and -not [string]::IsNullOrWhiteSpace($Proxy)) {
    Write-Host "直连解析失败，尝试通过代理 $Proxy 解析..." -ForegroundColor Yellow
    $jsonRaw = & $YtDlp @ytBaseArgs -j $Url
}
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($jsonRaw)) {
    throw "解析视频信息失败（EXIT=$LASTEXITCODE）。请检查 URL 或网络连接。"
}

$info = ($jsonRaw -join "`n") | ConvertFrom-Json
$vid = [string]$info.id
$title = if (-not [string]::IsNullOrWhiteSpace($info.title)) { [string]$info.title } else { "huya_$vid" }
$uploader = if ($info.uploader) { [string]$info.uploader } else { "未知" }
$durationSec = if ($info.duration) { [int][math]::Round([double]$info.duration) } else { 0 }
$durationStr = if ($durationSec -gt 0) { [TimeSpan]::FromSeconds($durationSec).ToString("hh\:mm\:ss") } else { "未知" }

$fmt = $info.formats | Where-Object { $_.format_id -eq $Quality } | Select-Object -First 1
if (-not $fmt) {
    $fmt = $info.formats | Select-Object -Last 1
}
if (-not $fmt -or [string]::IsNullOrWhiteSpace($fmt.url)) {
    throw "未能从视频元数据中获取到可用播放流。"
}

$streamUrl = [string]$fmt.url
if (-not $NoAliCdn) {
    $streamUrl = $streamUrl -replace '://videotx-platform\.cdn\.huya\.com/', '://videoal-platform.cdn.huya.com/'
}
$cdnHost = ([System.Uri]$streamUrl).Host

$safeTitle = ($title -replace '[\\/:*?"<>|]', '_').Trim()
if ([string]::IsNullOrWhiteSpace($safeTitle)) {
    $safeTitle = "huya_$vid"
}

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$resolvedOutDir = (Resolve-Path -LiteralPath $OutDir).Path
$rawTs    = Join-Path $resolvedOutDir "huya_$vid.raw.ts"
$tmpMp4   = Join-Path $resolvedOutDir "huya_$vid.tmp.mp4"
$finalMp4 = Join-Path $resolvedOutDir "$safeTitle [$vid].mp4"

Write-Host ("标题: {0} | 主播: {1} | 时长: {2} | 画质: {3} ({4})" -f $title, $uploader, $durationStr, $fmt.format_id, $fmt.resolution) -ForegroundColor Green
Write-Host ("CDN 节点: {0} | 代理: {1}" -f $cdnHost, $(if ($Proxy) { $Proxy } else { "直连" })) -ForegroundColor DarkCyan
Write-Host ("输出文件: {0}" -f $finalMp4) -ForegroundColor DarkCyan

if ($DryRun) {
    Write-Host "[DryRun] 工具与路径校验：" -ForegroundColor Yellow
    Write-Host "  yt-dlp : $YtDlp"
    Write-Host "  gpac   : $Gpac"
    Write-Host "  mp4box : $Mp4Box"
    Write-Host "  tempTs : $rawTs"
    Write-Host "  tempMp4: $tmpMp4"
    Write-Host "  stream : $streamUrl"
    exit 0
}

Write-Host "[2/4] 下载 HLS 分片 ($Threads 线程并发)..." -ForegroundColor Cyan
$dlArgs = $ytBaseArgs + @(
    "-N", $Threads,
    "--retries", "15",
    "--fragment-retries", "15",
    "--retry-sleep", "fragment:1",
    "--newline",
    "--progress-delta", "5",
    "-o", $rawTs,
    $streamUrl
)
& $YtDlp @dlArgs
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $rawTs)) {
    throw "下载失败或未完成（EXIT=$LASTEXITCODE）。若保留有 .part 文件，重新运行相同命令可断点续传。"
}
$tsSize = (Get-Item -LiteralPath $rawTs).Length
Write-Host ("TS 下载完成: {0:N2} GiB ({1} bytes)" -f ($tsSize / 1GB), $tsSize) -ForegroundColor Green

if (Test-Path -LiteralPath $tmpMp4) {
    Remove-Item -LiteralPath $tmpMp4 -Force
}

Write-Host "[3/4] 使用 GPAC 无损封装为 Fast-Start MP4..." -ForegroundColor Cyan
& $Gpac -i $rawTs -o "${tmpMp4}:store=fstart"
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmpMp4)) {
    throw "GPAC 封装失败（EXIT=$LASTEXITCODE），原始 TS 已保留在: $rawTs"
}

Write-Host "[4/4] 使用 MP4Box 校验音视频轨道并输出最终文件..." -ForegroundColor Cyan
& $Mp4Box -info $tmpMp4
if ($LASTEXITCODE -ne 0) {
    throw "MP4Box 校验失败（EXIT=$LASTEXITCODE），原始 TS 已保留在: $rawTs"
}
$mp4Size = (Get-Item -LiteralPath $tmpMp4).Length
if ($mp4Size -le 0) {
    throw "封装后的 MP4 文件大小为 0，原始 TS 已保留在: $rawTs"
}

Move-Item -LiteralPath $tmpMp4 -Destination $finalMp4 -Force
if (-not $KeepTs) {
    Remove-Item -LiteralPath $rawTs -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath "$rawTs.ytdl" -Force -ErrorAction SilentlyContinue
}

$finalSize = (Get-Item -LiteralPath $finalMp4).Length
Write-Host ("全部完成！文件: {0} ({1:N2} GiB / {2} bytes)" -f $finalMp4, ($finalSize / 1GB), $finalSize) -ForegroundColor Green
