# 离线验证抖音适配器，不要求 Chrome 或外部测试框架。
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$adapter = . (Join-Path $PSScriptRoot "..\scripts\platforms\douyin.ps1")

# 作品 ID 超过 JavaScript 安全整数范围，解析时必须保留原始字符串。
$id = "7123456789012345678"
$valid = @(
    "https://www.douyin.com/search/%E6%B5%8B%E8%AF%95?modal_id=$id"
    "https://www.douyin.com/search/测试?type=video&modal_id=$id&source=web"
    "https://douyin.com/video/$id"
    "https://www.douyin.com/video/$id/?modal_id=123#comments"
)
foreach ($url in $valid) {
    if (-not (& $adapter.Match $url) -or (& $getDouyinId $url) -cne $id) {
        throw "未识别正确的作品 ID：$url"
    }
}

$invalid = @(
    "https://www.douyin.com/search/test"
    "https://www.douyin.com/search/test?modal_id=123abc"
    "https://www.douyin.com/search/test?q=example?modal_id=$id"
    "https://www.douyin.com/search/test#modal_id=$id"
    "https://www.douyin.com/video/$id/other"
    "https://www.douyin.com/user/example?modal_id=$id"
    "https://www.douyin.com.example.org/video/$id"
    "https://example.org/?url=https://www.douyin.com/video/$id"
    "ftp://www.douyin.com/video/$id"
)
foreach ($url in $invalid) {
    if (& $adapter.Match $url) { throw "误匹配：$url" }
}

try {
    & $adapter.ResolveMetadata $valid[0] @{ Cdp = "https://example.org" }
    throw "不应接受非本机中继"
} catch {
    if ($_.Exception.Message -notlike "*本机 chrome-cdp-relay*") { throw }
}
Write-Output "Douyin OK ($($valid.Count) valid, $($invalid.Count) invalid, non-local relay rejected)"
