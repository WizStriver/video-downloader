<#
.SYNOPSIS
    798 直播雷达 (798.moe) 平台适配模块
.DESCRIPTION
    提供 798.moe 直播回放链接识别，通过复用本机 Chrome 已验证的 CDP 会话解析回放元数据与
    HLS 播放列表（.m3u8），再交由通用多并发分片下载器与 FFmpeg 断流对齐引擎完成封装。
#>

$fnEnsureCdp = {
    if ("VideoDlCdpClient" -as [type]) { return }
    Add-Type -ReferencedAssemblies @("System.Web.Extensions", "System.Net.Http") -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Threading;
using System.Web.Script.Serialization;

public static class VideoDlCdpClient {
    private static string RecvMessage(ClientWebSocket ws, CancellationToken ct) {
        byte[] buf = new byte[65536];
        using (MemoryStream ms = new MemoryStream()) {
            while (true) {
                WebSocketReceiveResult res = ws.ReceiveAsync(new ArraySegment<byte>(buf), ct).GetAwaiter().GetResult();
                if (res.MessageType == WebSocketMessageType.Close) {
                    throw new IOException("CDP WebSocket closed by remote.");
                }
                if (res.Count > 0) {
                    ms.Write(buf, 0, res.Count);
                }
                if (res.EndOfMessage) {
                    return Encoding.UTF8.GetString(ms.ToArray());
                }
            }
        }
    }

    private static Dictionary<string, object> SendCmd(
        ClientWebSocket ws,
        JavaScriptSerializer ser,
        ref int msgId,
        string method,
        Dictionary<string, object> paramObj,
        string sessionId,
        CancellationToken ct
    ) {
        msgId++;
        int cid = msgId;
        Dictionary<string, object> req = new Dictionary<string, object>();
        req["id"] = cid;
        req["method"] = method;
        if (paramObj != null) {
            req["params"] = paramObj;
        }
        if (!string.IsNullOrEmpty(sessionId)) {
            req["sessionId"] = sessionId;
        }
        byte[] bytes = Encoding.UTF8.GetBytes(ser.Serialize(req));
        ws.SendAsync(new ArraySegment<byte>(bytes), WebSocketMessageType.Text, true, ct).GetAwaiter().GetResult();

        while (true) {
            string txt = RecvMessage(ws, ct);
            Dictionary<string, object> msg = ser.DeserializeObject(txt) as Dictionary<string, object>;
            if (msg != null && msg.ContainsKey("id")) {
                int rid = Convert.ToInt32(msg["id"]);
                if (rid == cid) {
                    if (msg.ContainsKey("error")) {
                        throw new Exception("CDP error (" + method + "): " + ser.Serialize(msg["error"]));
                    }
                    return msg;
                }
            }
        }
    }

    public static string EvalInOrigin(string wsUrl, string originPageUrl, string expectedOrigin, string jsAsyncExpr, int timeoutSec) {
        JavaScriptSerializer ser = new JavaScriptSerializer();
        ser.MaxJsonLength = 67108864;
        int msgId = 0;
        string targetId = null;

        CancellationTokenSource cts = new CancellationTokenSource(Math.Max(5, timeoutSec) * 1000);
        ClientWebSocket ws = new ClientWebSocket();
        try {
            ws.ConnectAsync(new Uri(wsUrl), cts.Token).GetAwaiter().GetResult();

            Dictionary<string, object> createP = new Dictionary<string, object>();
            createP["url"] = originPageUrl;
            Dictionary<string, object> createRes = SendCmd(ws, ser, ref msgId, "Target.createTarget", createP, null, cts.Token);
            Dictionary<string, object> cr = (Dictionary<string, object>)createRes["result"];
            targetId = Convert.ToString(cr["targetId"]);

            Dictionary<string, object> attP = new Dictionary<string, object>();
            attP["targetId"] = targetId;
            attP["flatten"] = true;
            Dictionary<string, object> attRes = SendCmd(ws, ser, ref msgId, "Target.attachToTarget", attP, null, cts.Token);
            Dictionary<string, object> ar = (Dictionary<string, object>)attRes["result"];
            string sid = Convert.ToString(ar["sessionId"]);

            bool ready = false;
            for (int i = 0; i < 60; i++) {
                Dictionary<string, object> chkP = new Dictionary<string, object>();
                chkP["expression"] = "location.origin";
                chkP["returnByValue"] = true;
                Dictionary<string, object> chkRes = SendCmd(ws, ser, ref msgId, "Runtime.evaluate", chkP, sid, cts.Token);
                Dictionary<string, object> r1 = chkRes.ContainsKey("result") ? (chkRes["result"] as Dictionary<string, object>) : null;
                Dictionary<string, object> r2 = (r1 != null && r1.ContainsKey("result")) ? (r1["result"] as Dictionary<string, object>) : null;
                string curOrigin = (r2 != null && r2.ContainsKey("value")) ? Convert.ToString(r2["value"]) : "";
                if (string.Equals(curOrigin, expectedOrigin, StringComparison.OrdinalIgnoreCase)) {
                    ready = true;
                    break;
                }
                Thread.Sleep(150);
            }
            if (!ready) {
                throw new TimeoutException("Timed out waiting for Chrome tab origin: " + expectedOrigin);
            }

            Dictionary<string, object> evalP = new Dictionary<string, object>();
            evalP["expression"] = jsAsyncExpr;
            evalP["awaitPromise"] = true;
            evalP["returnByValue"] = true;
            Dictionary<string, object> evalRes = SendCmd(ws, ser, ref msgId, "Runtime.evaluate", evalP, sid, cts.Token);
            Dictionary<string, object> ev1 = (Dictionary<string, object>)evalRes["result"];
            if (ev1.ContainsKey("exceptionDetails")) {
                throw new Exception("Chrome JS exception: " + ser.Serialize(ev1["exceptionDetails"]));
            }
            Dictionary<string, object> ev2 = ev1.ContainsKey("result") ? (ev1["result"] as Dictionary<string, object>) : null;
            if (ev2 != null && ev2.ContainsKey("value") && ev2["value"] != null) {
                return Convert.ToString(ev2["value"]);
            }
            return "";
        } finally {
            if (!string.IsNullOrEmpty(targetId)) {
                try {
                    CancellationTokenSource closeCts = new CancellationTokenSource(3000);
                    Dictionary<string, object> closeP = new Dictionary<string, object>();
                    closeP["targetId"] = targetId;
                    SendCmd(ws, ser, ref msgId, "Target.closeTarget", closeP, null, closeCts.Token);
                } catch {}
            }
            try { ws.Dispose(); } catch {}
            try { cts.Dispose(); } catch {}
        }
    }
}
'@
}

$fnResolveCdp = {
    param([string]$ExplicitCdp = "")

    if (-not ("System.Net.Http.HttpClient" -as [type])) {
        Add-Type -AssemblyName System.Net.Http
    }

    $getWs = {
        param([string]$HttpBase)
        $base = $HttpBase.TrimEnd("/")
        $handler = [System.Net.Http.HttpClientHandler]::new()
        $handler.UseProxy = $false
        $client = [System.Net.Http.HttpClient]::new($handler)
        $client.Timeout = [TimeSpan]::FromSeconds(4)
        try {
            $resp = $client.GetAsync("$base/json/version").GetAwaiter().GetResult()
            [void]$resp.EnsureSuccessStatusCode()
            $txt = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $obj = $txt | ConvertFrom-Json
            if ($null -ne $obj -and -not [string]::IsNullOrWhiteSpace([string]$obj.webSocketDebuggerUrl)) {
                return [string]$obj.webSocketDebuggerUrl
            }
        } finally {
            $client.Dispose()
            $handler.Dispose()
        }
        return ""
    }

    if (-not [string]::IsNullOrWhiteSpace($ExplicitCdp)) {
        $val = $ExplicitCdp.Trim()
        if ($val -match '^wss?://') {
            return $val
        }
        if ($val -match '^\d+$') {
            $val = "http://127.0.0.1:$val"
        }
        if ($val -match '^https?://') {
            try {
                $ws = & $getWs $val
                if (-not [string]::IsNullOrWhiteSpace($ws)) { return $ws }
            } catch {
                throw "无法连接指定的 Chrome CDP 地址 ($ExplicitCdp)：$($_.Exception.Message)"
            }
        }
        throw "无效的 --cdp 参数值: '$ExplicitCdp'（请传如 http://127.0.0.1:9222 或 ws://...）"
    }

    $activePortFile = Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data\DevToolsActivePort"
    if (Test-Path -LiteralPath $activePortFile) {
        try {
            $lines = @(Get-Content -LiteralPath $activePortFile -Encoding UTF8 -ErrorAction Stop | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            if ($lines.Count -ge 2) {
                $port = $lines[0].Trim()
                $path = $lines[1].Trim()
                if (-not $path.StartsWith("/")) { $path = "/$path" }
                if ($port -match '^\d+$') {
                    return ("ws://127.0.0.1:{0}{1}" -f $port, $path)
                }
            }
        } catch {}
    }

    foreach ($probePort in @(19222, 9222)) {
        try {
            $ws = & $getWs "http://127.0.0.1:$probePort"
            if (-not [string]::IsNullOrWhiteSpace($ws)) { return $ws }
        } catch {}
    }

    throw "798.moe 回放需要复用本机 Chrome 会话，但未检测到开启远程调试的 Chrome（未找到有效的 DevToolsActivePort 或 9222/19222 CDP 端口）。请在 Chrome 地址栏打开 chrome://inspect/#remote-debugging 启用远程调试并先在 Chrome 中打开该 798.moe 页面，或通过 --cdp http://127.0.0.1:9222 指定端口。"
}

$resolveMetaScript = {
    param([string]$TargetUrl, [hashtable]$Ctx)

    if ($TargetUrl -notmatch '[?&]replay=(\d+)') {
        throw "无法从 798.moe 链接中提取 replay ID: $TargetUrl"
    }
    $replayId = $Matches[1]
    $slugFallback = ""
    if ($TargetUrl -match '(?i)798\.moe/cut/([^/?#]+)') {
        $slugFallback = $Matches[1]
    }

    & $fnEnsureCdp
    $wsUrl = & $fnResolveCdp ([string]$Ctx["Cdp"])

    $js = @"
(async () => {
    const r1 = await fetch('https://api.798.moe/v1/replays/$replayId', { credentials: 'include' });
    const t1 = await r1.text();
    if (r1.status !== 200) {
        return JSON.stringify({ errorStage: 'metadata', status: r1.status, body: t1.slice(0, 300) });
    }
    const r2 = await fetch('https://api.798.moe/v1/replays/$replayId/playback', { method: 'POST', credentials: 'include' });
    const t2 = await r2.text();
    if (r2.status !== 200) {
        return JSON.stringify({ errorStage: 'playback', status: r2.status, body: t2.slice(0, 300) });
    }
    return JSON.stringify({ status: 200, meta: JSON.parse(t1), playback: JSON.parse(t2) });
})()
"@

    $rawJson = [VideoDlCdpClient]::EvalInOrigin($wsUrl, "https://798.moe/robots.txt", "https://798.moe", $js, 25)
    if ([string]::IsNullOrWhiteSpace($rawJson)) {
        throw "通过 Chrome CDP 获取 798.moe 回放元数据返回空响应。"
    }
    $payload = $rawJson | ConvertFrom-Json
    $st = [int]$payload.status
    if ($st -ne 200) {
        $stage = [string]$payload.errorStage
        if ($st -eq 429 -or $st -eq 403) {
            throw "798.moe 接口返回 HTTP $st（$stage 需要浏览器会话校验）。请先在本机 Chrome 中直接打开 $TargetUrl 确认视频能正常播放后，再重新执行本工具。"
        }
        throw "798.moe 接口 ($stage) 请求失败: HTTP $st $($payload.body)"
    }

    $meta = $payload.meta
    $playback = $payload.playback
    $playlists = $playback.playlists

    $title = [string]$meta.title
    if ([string]::IsNullOrWhiteSpace($title)) { $title = "798moe_$replayId" }
    $uploader = [string]$meta.streamerId
    if ([string]::IsNullOrWhiteSpace($uploader)) {
        $uploader = if (-not [string]::IsNullOrWhiteSpace($slugFallback)) { $slugFallback } else { "未知" }
    }

    $uploadDate = ""
    if ($null -ne $meta.startedAt) {
        try {
            $epochSec = [double]$meta.startedAt
            $uploadDate = ([datetime]::SpecifyKind([datetime]"1970-01-01", [DateTimeKind]::Utc)).AddSeconds($epochSec).ToLocalTime().ToString("yyyyMMdd")
        } catch {}
    }

    $durSec = 0.0
    $fmts = New-Object System.Collections.Generic.List[object]
    $tracks = @($meta.tracks)
    foreach ($tr in $tracks) {
        $key = [string]$tr.key
        if ([string]::IsNullOrWhiteSpace($key) -or $null -eq $playlists) { continue }
        $plProp = $playlists.PSObject.Properties[$key]
        if ($null -eq $plProp -or [string]::IsNullOrWhiteSpace([string]$plProp.Value)) { continue }
        $plPath = [string]$plProp.Value
        $plUrl = if ($plPath -match '^https?://') { $plPath } else { "https://api.798.moe$plPath" }
        $tSec = if ($null -ne $tr.seconds) { [double]$tr.seconds } else { 0.0 }
        if ($tSec -gt $durSec) { $durSec = $tSec }
        $br = if ($null -ne $tr.bitrate) { [double]$tr.bitrate } else { 0.0 }
        $lbl = [string]$tr.label
        if ([string]::IsNullOrWhiteSpace($lbl)) { $lbl = $key }

        $fmts.Add([pscustomobject]@{
            format_id       = $key
            resolution      = $lbl
            format_note     = $lbl
            ext             = "mp4"
            protocol        = "m3u8_native"
            tbr             = $br
            height          = 0
            vcodec          = "h264"
            acodec          = "aac"
            filesize_approx = $(if ($br -gt 0 -and $tSec -gt 0) { [double]($br * 125.0 * $tSec) } else { $null })
            url             = $plUrl
        })
    }

    if ($durSec -le 0 -and $null -ne $meta.startedAt -and $null -ne $meta.endedAt) {
        $durSec = [math]::Max(0.0, ([double]$meta.endedAt - [double]$meta.startedAt))
    }

    return [pscustomobject]@{
        id            = $replayId
        extractor_key = "798moe"
        title         = $title
        uploader      = $uploader
        upload_date   = $uploadDate
        duration      = $durSec
        formats       = @($fmts.ToArray())
    }
}.GetNewClosure()

$fetchPlaylistScript = {
    param([string]$PlaylistUrl, [hashtable]$Ctx)

    & $fnEnsureCdp
    $wsUrl = & $fnResolveCdp ([string]$Ctx["Cdp"])
    $escapedUrl = $PlaylistUrl.Replace("\", "\\").Replace("'", "\'")

    $js = @"
(async () => {
    const r = await fetch('$escapedUrl', { credentials: 'include' });
    const txt = await r.text();
    return JSON.stringify({ status: r.status, text: txt });
})()
"@
    $rawJson = [VideoDlCdpClient]::EvalInOrigin($wsUrl, "https://798.moe/robots.txt", "https://798.moe", $js, 30)
    if ([string]::IsNullOrWhiteSpace($rawJson)) {
        throw "通过 Chrome CDP 拉取 798.moe HLS 清单失败（返回空响应）。"
    }
    $payload = $rawJson | ConvertFrom-Json
    $st = [int]$payload.status
    if ($st -ne 200 -or [string]::IsNullOrWhiteSpace([string]$payload.text)) {
        if ($st -eq 403 -or $st -eq 429) {
            throw "798.moe 播放清单返回 HTTP $st（会话失效或需要校验）。请先在 Chrome 中刷新该回放页面后重试。"
        }
        throw "拉取 798.moe HLS 播放清单失败: HTTP $st"
    }
    return [string]$payload.text
}.GetNewClosure()

@{
    Name                 = "798moe"
    DisplayName          = "798 直播雷达 (798.moe)"
    Match                = {
        param([string]$TargetUrl)
        return ($TargetUrl -match '(?i)(^|//|\.)798\.moe/.*[?&]replay=\d+')
    }
    PreferDirectMetadata = $true
    OptimizeLabel        = "Chrome 会话解析 + HLS 断流同步"
    OptimizeStreamUrl    = {
        param([string]$StreamUrl, [bool]$DisableOptimize)
        return $StreamUrl
    }
    ProxyHint            = '提示：798.moe 回放接口依赖本机 Chrome 已通过验证的会话；若返回 429/403，请先在 Chrome 中打开该回放页面待正常加载后再重试，或通过 --cdp 指定调试端口。'
    ResolveMetadata      = $resolveMetaScript
    FetchPlaylistText    = $fetchPlaylistScript
}
