<#
.SYNOPSIS
    哔哩哔哩 (Bilibili) 平台适配模块
.DESCRIPTION
    提供 B 站视频 / 番剧 / 短链识别、H.264 兼容性优先排序、DASH 音画分离流页面级无损合并策略，
    以及在未传 -c cookies.txt 且未禁用优化时，尝试只读复用本机已授权 chrome-cdp-relay 中的
    B 站登录态临时 Cookie（结束后自动销毁）以解锁 720P / 1080P / 4K 高清画质。
#>

$getBilibiliMatch = {
    param([string]$TargetUrl)

    $uri = $null
    if (-not [uri]::TryCreate($TargetUrl, [UriKind]::Absolute, [ref]$uri)) {
        return $null
    }
    if ($uri.Scheme -notin @("http", "https")) {
        return $null
    }
    $hostLow = $uri.Host.ToLowerInvariant()
    $path = $uri.AbsolutePath

    if ($hostLow -eq "b23.tv") {
        if ($path -match '^/([0-9A-Za-z]+)(/|$)') {
            return $Matches[1]
        }
        return $null
    }
    if ($hostLow -in @("bilibili.com", "www.bilibili.com", "m.bilibili.com")) {
        if ($path -match '^/video/(BV[0-9A-Za-z]+|av[0-9]+)(/|$)') {
            return $Matches[1]
        }
        if ($path -match '^/bangumi/play/(ep|ss)([0-9]+)(/|$)') {
            return ($Matches[1] + $Matches[2])
        }
    }
    return $null
}

$prepareBilibiliCookies = {
    param([hashtable]$Ctx)

    if (-not [string]::IsNullOrWhiteSpace([string]$Ctx["Cookies"])) {
        return $null
    }
    if ([bool]$Ctx["NoCdnOptimize"]) {
        return $null
    }

    $cdp = [string]$Ctx["Cdp"]
    $explicitCdp = -not [string]::IsNullOrWhiteSpace($cdp)
    if (-not $explicitCdp) {
        $activePortFile = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data\DevToolsActivePort"
        if (-not (Test-Path -LiteralPath $activePortFile)) {
            return $null
        }
        try {
            $cdp = (Get-Content -LiteralPath $activePortFile -TotalCount 1 -ErrorAction Stop).Trim()
        } catch {
            return $null
        }
    }
    if ([string]::IsNullOrWhiteSpace($cdp)) {
        return $null
    }
    if ($cdp -match '^[0-9]+$') {
        $cdp = "http://127.0.0.1:$cdp"
    }

    $uri = $null
    if (-not [uri]::TryCreate($cdp, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -notin @("http", "ws") -or
        $uri.Host -notin @("127.0.0.1", "localhost")) {
        if ($explicitCdp) {
            throw "请指定本机 chrome-cdp-relay 的端口、httpEndpoint 或 wsEndpoint。"
        }
        return $null
    }

    $base = "http://127.0.0.1:$($uri.Port)"
    if (-not ("System.Net.Http.HttpClient" -as [type])) {
        Add-Type -AssemblyName System.Net.Http
    }

    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.UseProxy = $false
    $handler.AllowAutoRedirect = $false
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds(3)

    try {
        $statusTxt = $client.GetStringAsync("$base/relay/status").GetAwaiter().GetResult()
        $status = $statusTxt | ConvertFrom-Json
        if ($status.service -ne "chrome-cdp-relay" -or (-not $status.upstream_valid) -or $status.httpEndpoint -ne $base) {
            return $null
        }

        $bodyJson = '{"method":"Storage.getCookies","params":{}}'
        $content = [System.Net.Http.StringContent]::new($bodyJson, [System.Text.Encoding]::UTF8, "application/json")
        $resp = $null
        try {
            $resp = $client.PostAsync("$base/", $content).GetAwaiter().GetResult()
            if (-not $resp.IsSuccessStatusCode) {
                return $null
            }
            $replyTxt = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        } finally {
            if ($resp) { $resp.Dispose() }
            $content.Dispose()
        }

        $reply = $replyTxt | ConvertFrom-Json
        if ($reply.PSObject.Properties["error"]) {
            return $null
        }
        $allCookies = @($reply.result.cookies)
        $biliCookies = @($allCookies | Where-Object {
            $d = [string]$_.domain
            ($d -ieq "bilibili.com") -or ($d -ieq ".bilibili.com") -or ($d -ilike "*.bilibili.com")
        })
        if ($biliCookies.Count -eq 0) {
            return $null
        }
        $hasSessData = $false
        foreach ($ck in $biliCookies) {
            if ([string]$ck.name -ceq "SESSDATA" -and -not [string]::IsNullOrWhiteSpace([string]$ck.value)) {
                $hasSessData = $true
                break
            }
        }
        if (-not $hasSessData) {
            return $null
        }

        $lines = New-Object System.Collections.Generic.List[string]
        $lines.Add("# Netscape HTTP Cookie File")
        foreach ($ck in $biliCookies) {
            $domain = [string]$ck.domain
            $name = [string]$ck.name
            $val = [string]$ck.value
            if ([string]::IsNullOrWhiteSpace($domain) -or [string]::IsNullOrWhiteSpace($name)) {
                continue
            }
            $includeSub = if ($domain.StartsWith(".")) { "TRUE" } else { "FALSE" }
            $path = [string]$ck.path
            if ([string]::IsNullOrWhiteSpace($path)) { $path = "/" }
            $secure = if ([bool]$ck.secure) { "TRUE" } else { "FALSE" }
            $expRaw = 0.0
            if ($null -ne $ck.expires) {
                try { $expRaw = [double]$ck.expires } catch { $expRaw = 0.0 }
            }
            $exp = if ($expRaw -gt 0) { [long][math]::Floor($expRaw) } else { 0L }
            $lines.Add(("{0}`t{1}`t{2}`t{3}`t{4}`t{5}`t{6}" -f $domain, $includeSub, $path, $secure, $exp, $name, $val))
        }

        $tmpCookiePath = Join-Path $env:TEMP ("videodl_bili_{0}.cookies.txt" -f ([guid]::NewGuid().ToString("N")))
        [System.IO.File]::WriteAllLines($tmpCookiePath, [string[]]$lines.ToArray(), [System.Text.UTF8Encoding]::new($false))
        return @{
            Path      = $tmpCookiePath
            Temporary = $true
            Label     = "已自动复用本机 Chrome B 站登录态（解锁高清，结束后自动销毁临时文件）"
        }
    } catch {
        return $null
    } finally {
        $client.Dispose()
        $handler.Dispose()
    }
}.GetNewClosure()

@{
    Name                  = "bilibili"
    DisplayName           = "哔哩哔哩 (Bilibili)"
    Match                 = {
        param([string]$TargetUrl)
        return [bool](& $getBilibiliMatch $TargetUrl)
    }.GetNewClosure()
    PreferDirectMetadata  = $true
    NoPlaylist            = $true
    PreferAvc             = $true
    UsePageUrlForDownload = $true
    OptimizeLabel         = "H.264 优先 + DASH 无损合流 + Chrome 会话解锁高清"
    OptimizeStreamUrl     = {
        param([string]$StreamUrl, [bool]$DisableOptimize)
        return $StreamUrl
    }
    PrepareCookies        = $prepareBilibiliCookies
    ProxyHint             = '提示：B 站默认直连；若需解锁 720P/1080P/4K，请在本机 Chrome 登录 B 站并启用 chrome-cdp-relay，或使用 -c cookies.txt。'
}
