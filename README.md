# Huya Video Downloader（虎牙视频便携下载工具集）

自包含的虎牙录播 / 点播视频下载与无损封装工具仓库：内置便携版 `yt-dlp` 与 `GPAC`（`gpac` / `mp4box`），无需额外安装 `ffmpeg` 或配置系统环境变量即可开箱使用。

## 目录结构

```text
huya-video-downloader/
├── download.bat            # CMD 一键入口
├── downloads/              # 预留本地下载目录（已忽略媒体文件）
├── scripts/
│   ├── huya_dl.ps1         # 核心下载、CDN 优选、无损封装与校验脚本
│   └── set_proxy.ps1       # 可选：当前会话代理环境变量开关脚本
└── tools/
    ├── yt-dlp/
    │   └── yt-dlp.exe      # 便携版 yt-dlp
    └── gpac/               # 便携版 GPAC 运行时（gpac.exe / mp4box.exe 及最小依赖 DLL）
```

## 快速开始

### 方式一：命令行一键下载（默认直连，无需代理）

```bat
download.bat "https://www.huya.com/video/play/1234567890.html"
```

指定清晰度（可选 `1080P` / `720P` / `360P`，默认 `1080P`），以及可选的第 3 个参数（代理地址）：

```bat
download.bat "https://www.huya.com/video/play/1234567890.html" 720P
download.bat "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
```

### 方式二：PowerShell 高级参数调用

```powershell
# 默认直连下载 1080P 到当前用户的 Downloads 目录
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html"

# 自定义输出目录、并发数（如本地网络被限速，可按需加上 -Proxy）
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -Quality 1080P -OutDir ".\downloads" -Threads 24

# 仅校验工具、解析元数据与流地址，不实际下载
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -DryRun
```

常用参数说明：
- `-Quality`：清晰度，支持 `1080P`、`720P`、`360P`（默认 `1080P`）。
- `-Proxy`：可选代理地址，默认为空（直连，无需代理）。若所在网络直连虎牙 CDN 超时或被限速，可手动传入例如 `-Proxy "http://127.0.0.1:7890"`。
- `-OutDir`：保存目录，默认 `$env:USERPROFILE\Downloads`。
- `-Threads`：HLS 分片并发下载线程数，默认 `24`。
- `-KeepTs`：封装完成后保留原始 `.raw.ts` 文件。
- `-NoAliCdn`：禁用自动从 `videotx-platform` 切换到 `videoal-platform`。
- `-DryRun`：演习模式，只输出工具路径、视频信息与流地址。

## 加速与封装说明

1. **为什么默认直连且保留 `-Proxy` 选项**：在常规网络下直接连接即可正常下载，无需任何代理。但在部分受限/办公网络环境下，直连虎牙视频 CDN（`videotx-platform` / `videoal-platform`）可能出现超时或限速（`200~400 KiB/s`），此时传入 `-Proxy "http://127.0.0.1:7890"` 可恢复高速下载（`4~10 MiB/s`）；另外部分腾讯云节点（`videotx-platform.cdn.huya.com`）较慢，脚本默认自动切换到阿里云节点（`videoal-platform.cdn.huya.com`）并开启 24 线程分片并发。
2. **为什么使用 GPAC 无损封装**：虎牙点播流为 HLS MPEG-TS 分片。脚本先使用 ASCII 临时文件名下载原始 `.ts` 流，再通过 `gpac -i ... -o ...:store=fstart` 无损转封装为 Fast-Start 标准 MP4（不重编码），经 `mp4box -info` 校验音视频轨道与时长无误后，再重命名为最终中文标题并清理临时文件。
