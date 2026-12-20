# 通过本机 chrome-cdp-relay 的 HTTP 接口在临时标签页内执行同源查询。
param(
    [string]$Cdp,
    [Parameter(Mandatory)][uri]$PageUrl,
    [Parameter(Mandatory)][string]$Expression
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($Cdp)) {
    $file = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data\DevToolsActivePort"
    if (-not (Test-Path -LiteralPath $file)) {
        throw "未找到 Chrome 调试端口。请先运行 chrome-cdp-relay 的 ensure_cdp_relay.py，或用 --cdp 指定中继地址。"
    }
    $Cdp = Get-Content -LiteralPath $file -TotalCount 1
}
if ($Cdp -match '^[0-9]+$') { $Cdp = "http://127.0.0.1:$Cdp" }
$uri = $null
if (-not [uri]::TryCreate($Cdp, [UriKind]::Absolute, [ref]$uri) -or
    $uri.Scheme -notin @("http", "ws") -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "请指定本机 chrome-cdp-relay 的端口、httpEndpoint 或 wsEndpoint。"
}
$base = "http://127.0.0.1:$($uri.Port)"

function Invoke-RelayCommand {
    param([string]$Method, [hashtable]$Params, [string]$SessionId)

    $request = @{ method = $Method; params = $Params }
    if ($SessionId) { $request.sessionId = $SessionId }
    $json = $request | ConvertTo-Json -Compress -Depth 6
    $body = [System.Net.Http.StringContent]::new($json, [Text.Encoding]::UTF8, "application/json")
    $response = $null
    try {
        $response = $client.PostAsync("$base/", $body).GetAwaiter().GetResult()
        [void]$response.EnsureSuccessStatusCode()
        $reply = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
        if ($reply.PSObject.Properties["error"]) {
            throw "Chrome CDP $Method 失败：$($reply.error.message)"
        }
        return $reply.result
    } finally {
        if ($response) { $response.Dispose() }
        $body.Dispose()
    }
}

Add-Type -AssemblyName System.Net.Http
$handler = [System.Net.Http.HttpClientHandler]::new()
$handler.UseProxy = $false
$handler.AllowAutoRedirect = $false
$client = [System.Net.Http.HttpClient]::new($handler)
$client.Timeout = [TimeSpan]::FromSeconds(30)
$target = $null
try {
    # 校验服务身份，避免误连 Chrome 的原生调试端口。
    try {
        $status = $client.GetStringAsync("$base/relay/status").GetAwaiter().GetResult() | ConvertFrom-Json
        if ($status.service -ne "chrome-cdp-relay" -or -not $status.upstream_valid -or $status.httpEndpoint -ne $base) {
            throw "未检测到可用的 Chrome 中继会话。"
        }
    } catch {
        throw "$base 的 chrome-cdp-relay 不可用。请打开 Chrome，运行 ensure_cdp_relay.py 并允许连接。$($_.Exception.Message)"
    }

    $target = Invoke-RelayCommand "Target.createTarget" @{ url = $PageUrl.AbsoluteUri; background = $true }
    $session = Invoke-RelayCommand "Target.attachToTarget" @{ targetId = $target.targetId; flatten = $true }
    $origin = $PageUrl.GetLeftPart([UriPartial]::Authority)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    do {
        $location = Invoke-RelayCommand "Runtime.evaluate" @{ expression = "location.origin"; returnByValue = $true } $session.sessionId
        if ($location.result.value -eq $origin) { break }
        if ($timer.Elapsed.TotalSeconds -ge 12) { throw "等待 Chrome 加载 $origin 超时。" }
        Start-Sleep -Milliseconds 200
    } while ($true)

    $result = Invoke-RelayCommand "Runtime.evaluate" @{
        expression = $Expression
        awaitPromise = $true
        returnByValue = $true
    } $session.sessionId
    if ($result.PSObject.Properties["exceptionDetails"]) {
        throw "Chrome 执行页面查询失败：$($result.exceptionDetails.text)"
    }
    return $result.result.value
} finally {
    if ($target) {
        try { [void](Invoke-RelayCommand "Target.closeTarget" @{ targetId = $target.targetId }) }
        catch { Write-Warning "无法关闭 Chrome 临时标签页：$($_.Exception.Message)" }
    }
    $client.Dispose()
}
