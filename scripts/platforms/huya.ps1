<#
.SYNOPSIS
    虎牙 (Huya) 平台适配模块
.DESCRIPTION
    提供虎牙视频链接识别、元数据直连策略、阿里云 CDN 节点优选与网络提示。
#>
@{
    Name                 = "huya"
    DisplayName          = "虎牙 (Huya)"
    Match                = {
        param([string]$TargetUrl)
        return ($TargetUrl -match '(?i)(^|//|\.)huya\.com/')
    }
    PreferDirectMetadata = $true
    OptimizeLabel        = "阿里云 CDN 优选"
    OptimizeStreamUrl    = {
        param([string]$StreamUrl, [bool]$DisableOptimize)
        if ($DisableOptimize) {
            return $StreamUrl
        }
        return ($StreamUrl -replace '://videotx-platform\.cdn\.huya\.com/', '://videoal-platform.cdn.huya.com/')
    }
    ProxyHint            = '提示：若当前网络直连虎牙 CDN 超时或严重限速，可尝试附加代理参数：-Proxy "http://127.0.0.1:7890"'
}
