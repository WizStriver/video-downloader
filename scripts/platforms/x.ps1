<#
.SYNOPSIS
    X / Twitter 平台适配模块
.DESCRIPTION
    提供 X (x.com / twitter.com) 视频链接识别、本地代理自动探测、
    单推文多视频隔离 (--no-playlist) 与音画合一 MP4 优先策略。
#>
@{
    Name                 = "x"
    DisplayName          = "X / Twitter"
    Match                = {
        param([string]$TargetUrl)
        return ($TargetUrl -match '(?i)(^|//|\.)(x\.com|twitter\.com)/')
    }
    PreferDirectMetadata = $false
    AutoDetectLocalProxy = $true
    NoPlaylist           = $true
    PreferMuxedFormats   = $true
    OptimizeLabel        = "音画合一 MP4 优先"
    OptimizeStreamUrl    = {
        param([string]$StreamUrl, [bool]$DisableOptimize)
        return $StreamUrl
    }
    ProxyHint            = '提示：访问 X (Twitter) 通常需要代理，请确认本地代理已开启或通过 -p "http://127.0.0.1:7890" 指定代理；若推文有年龄/登录限制，可附加 -c cookies.txt'
}
