<#
.SYNOPSIS
    当前 PowerShell 会话代理开关脚本
.DESCRIPTION
    为 CLI 工具（curl、yt-dlp、git、python 等）及 PowerShell 原生请求设置或清除代理。
#>
[CmdletBinding()]
param(
    [string]$Proxy = "http://127.0.0.1:7890",
    [switch]$Disable
)

$vars = @("http_proxy", "https_proxy", "all_proxy", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY")

if ($Disable -or [string]::IsNullOrWhiteSpace($Proxy)) {
    foreach ($v in $vars) {
        Remove-Item "Env:$v" -ErrorAction SilentlyContinue
    }
    if ($global:PSDefaultParameterValues) {
        $global:PSDefaultParameterValues.Remove("Invoke-WebRequest:Proxy")
        $global:PSDefaultParameterValues.Remove("Invoke-RestMethod:Proxy")
    }
    Write-Host "已清除当前会话代理环境变量。" -ForegroundColor Yellow
} else {
    foreach ($v in $vars) {
        Set-Item "Env:$v" -Value $Proxy
    }
    $global:PSDefaultParameterValues["Invoke-WebRequest:Proxy"] = $Proxy
    $global:PSDefaultParameterValues["Invoke-RestMethod:Proxy"] = $Proxy
    Write-Host "已启用当前会话代理: $Proxy" -ForegroundColor Green
}
