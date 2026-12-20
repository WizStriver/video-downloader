# 抖音单作品下载。搜索页只取 modal_id，避免把推荐视频当成目标作品。
$relayScript = Join-Path $PSScriptRoot "..\chrome-cdp-relay.ps1"

$getDouyinId = {
    param([string]$TargetUrl)

    $uri = $null
    if (-not [uri]::TryCreate($TargetUrl, [UriKind]::Absolute, [ref]$uri) -or
        $uri.Scheme -notin @("http", "https") -or $uri.Host -notin @("douyin.com", "www.douyin.com")) {
        return
    }
    if ($uri.AbsolutePath -match '^/video/([0-9]+)/?$') { return $Matches[1] }
    if ($uri.AbsolutePath -match '^/search(/|$)' -and $uri.Query -match '(?:^\?|&)modal_id=([0-9]+)(&|$)') {
        return $Matches[1]
    }
}

$resolveDouyinMetadata = {
    param([string]$TargetUrl, [hashtable]$Ctx)

    $videoId = & $getDouyinId $TargetUrl
    if (-not $videoId) { throw "抖音链接中没有有效的作品 ID。" }
    $page = "https://www.douyin.com/video/$videoId"
    $js = @'
(async () => {
    const id = '__VIDEO_ID__';
    // 等待作品页初始化。播放器可能使用 blob: 地址，直接读取同源详情里的 MP4 档位。
    const deadline = Date.now() + 10000;
    while (document.readyState !== 'complete' && !document.querySelector('video') && Date.now() < deadline) {
        await new Promise(resolve => setTimeout(resolve, 250));
    }
    const response = await fetch('/aweme/v1/web/aweme/detail/?device_platform=webapp&aid=6383&aweme_id=' + id,
        { credentials: 'same-origin', signal: AbortSignal.timeout(12000) }).catch(() => null);
    if (!response) return { error: '作品详情请求失败或超时' };
    if (!response.ok) return { error: 'HTTP ' + response.status };
    const data = await response.json().catch(() => null);
    const item = data?.aweme_detail;
    if (!item || item.aweme_id !== id || !item.video || item.images?.length) {
        return { error: '无法读取指定视频，状态码 ' + (data?.status_code ?? '未知') };
    }

    const video = item.video;
    const formats = [];
    const seen = new Set();
    const rates = Array.isArray(video.bit_rate) ? video.bit_rate : [];
    for (const rate of [...rates, { play_addr: video.play_addr }]) {
        const addr = rate.play_addr;
        if (!addr || (rate.format && rate.format !== 'mp4')) continue;
        const url = addr.url_list?.find(u => /^https:\/\/[a-z0-9.-]+\.douyinvod\.com\//i.test(u));
        if (!url || seen.has(url)) continue;
        seen.add(url);
        const width = addr.width || video.width;
        const height = addr.height || video.height;
        formats.push({
            format_id: rate.gear_name || 'default',
            format_note: Math.min(width, height) + 'p',
            resolution: width + 'x' + height, width, height,
            fps: rate.FPS, tbr: (rate.bit_rate || 0) / 1000, filesize: addr.data_size,
            protocol: 'https', ext: 'mp4', url
        });
    }
    return {
        id, extractor_key: 'Douyin', title: item.desc || item.item_title,
        uploader: item.author?.nickname, duration: video.duration / 1000,
        upload_date: item.create_time ? new Date(item.create_time * 1000 + 8 * 3600000)
            .toISOString().slice(0, 10).replaceAll('-', '') : '',
        formats
    };
})()
'@
    $info = & $relayScript -Cdp $Ctx["Cdp"] -PageUrl $page -Expression $js.Replace("__VIDEO_ID__", $videoId)
    if (-not $info) { throw "未能读取抖音作品 $videoId，请确认在 Chrome 中可以播放 $page。" }
    if ($info.PSObject.Properties["error"]) {
        throw "抖音作品解析失败（$($info.error)）。请在 Chrome 中确认 $page 可以正常播放。"
    }
    if ($info.id -cne $videoId -or -not $info.formats) {
        throw "未找到抖音作品 $videoId 的可用视频流，请在 Chrome 中检查 $page 的播放状态。"
    }
    return $info
}.GetNewClosure()

@{
    Name                 = "douyin"
    DisplayName          = "抖音 (Douyin)"
    Match                = { param([string]$TargetUrl) return [bool](& $getDouyinId $TargetUrl) }.GetNewClosure()
    PreferDirectMetadata = $true
    NoPlaylist           = $true
    HideStreamUrl        = $true
    PreferMuxedFormats   = $true
    OptimizeLabel        = "Chrome 中继解析 + MP4"
    OptimizeStreamUrl    = { param([string]$StreamUrl, [bool]$DisableOptimize) return $StreamUrl }
    ResolveMetadata      = $resolveDouyinMetadata
}
