# 离线验证 B 站适配器，不要求 Chrome、网络或外部测试框架。
Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"
$adapter = . (Join-Path $PSScriptRoot "..\scripts\platforms\bilibili.ps1")

$valid = @(
    @{ Url = "https://www.bilibili.com/video/BV1xx411c7mD"; Id = "BV1xx411c7mD" }
    @{ Url = "https://www.bilibili.com/video/BV1xx411c7mD/?spm_id_from=333.337&p=1"; Id = "BV1xx411c7mD" }
    @{ Url = "https://bilibili.com/video/av12345"; Id = "av12345" }
    @{ Url = "https://m.bilibili.com/video/BV1xx411c7mD/"; Id = "BV1xx411c7mD" }
    @{ Url = "https://www.bilibili.com/bangumi/play/ep12345"; Id = "ep12345" }
    @{ Url = "https://www.bilibili.com/bangumi/play/ss67890"; Id = "ss67890" }
    @{ Url = "https://b23.tv/abc123"; Id = "abc123" }
)
foreach ($case in $valid) {
    $u = $case.Url
    $expected = $case.Id
    if (-not (& $adapter.Match $u) -or (& $getBilibiliMatch $u) -cne $expected) {
        throw "未识别正确的 B 站链接：$u"
    }
}

$invalid = @(
    "https://www.bilibili.com/space/12345"
    "https://www.bilibili.com/"
    "https://www.bilibili.com.example.org/video/BV1xx411c7mD"
    "https://example.org/?url=https://www.bilibili.com/video/BV1xx411c7mD"
    "ftp://www.bilibili.com/video/BV1xx411c7mD"
    "https://b23.tv/"
)
foreach ($u in $invalid) {
    if (& $adapter.Match $u) {
        throw "误匹配：$u"
    }
}

try {
    [void](& $adapter.PrepareCookies @{ Cdp = "https://example.org"; Cookies = ""; NoCdnOptimize = $false })
    throw "不应接受非本机中继"
} catch {
    if ($_.Exception.Message -notlike "*本机 chrome-cdp-relay*") { throw }
}

$skipExplicit = & $adapter.PrepareCookies @{ Cdp = "https://example.org"; Cookies = "D:\dummy.txt"; NoCdnOptimize = $false }
if ($null -ne $skipExplicit) { throw "传入显式 Cookies 时应跳过自动读取" }

$skipOpt = & $adapter.PrepareCookies @{ Cdp = "https://example.org"; Cookies = ""; NoCdnOptimize = $true }
if ($null -ne $skipOpt) { throw "禁用优化时应跳过自动读取 Chrome 会话" }

Write-Output "Bilibili OK ($($valid.Count) valid, $($invalid.Count) invalid, non-local relay rejected)"
