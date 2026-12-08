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

### 方式一：命令行一键下载（默认直连，未传目录时弹窗选择）

```bat
:: 不传目录：自动弹出 Windows 文件夹选择窗口（默认定位到系统“下载”文件夹）
download.bat "https://www.huya.com/video/play/1234567890.html"

:: 直接传目录参数（跳过弹窗）
download.bat "https://www.huya.com/video/play/1234567890.html" "D:\Videos"

:: 指定目录 + 清晰度（可选 1080P / 720P / 360P，默认 1080P）
download.bat "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P

:: 弹窗选目录 + 指定代理（当本地网络直连虎牙 CDN 限速/超时时按需使用）
download.bat "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
```

### 方式二：PowerShell 高级参数调用

```powershell
# 未指定 -OutDir 时，会弹出 Windows 文件夹选择窗口（默认定位到系统“下载”文件夹）
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html"

# 跳过弹窗，直接保存到 Windows 系统“下载”文件夹（shell:Downloads）
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -NoDialog

# 自定义输出目录、并发数与详细日志（如本地网络被限速，可按需加上 -Proxy）
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -Quality 1080P -OutDir ".\downloads" -Threads 24 -VerboseLog

# 仅校验工具、解析元数据与流地址，不实际下载
.\scripts\huya_dl.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -DryRun
```

常用参数说明：
- `-OutDir`：保存目录。**不传时默认弹出 Windows 文件夹选择窗口**（起始目录自动定位到系统 `shell:Downloads`）；传入目录则直接保存，不再弹窗。
- `-NoDialog`：禁止弹窗（适合无人值守/批处理，未传 `-OutDir` 时自动保存到系统 `shell:Downloads`）。
- `-Quality`：清晰度，支持 `1080P`、`720P`、`360P`（默认 `1080P`）。
- `-Proxy`：可选代理地址，默认为空（直连，无需代理）。若所在网络直连虎牙 CDN 超时或被限速，可手动传入例如 `-Proxy "http://127.0.0.1:7890"`。
- `-Threads`：HLS 分片并发下载线程数，默认 `24`。
- `-KeepTs`：封装完成后保留原始 `.raw.ts` 文件。
- `-NoAliCdn`：禁用自动从 `videotx-platform` 切换到 `videoal-platform`。
- `-DryRun`：演习模式，只输出工具路径、视频信息与流地址（不弹窗、不下载）。
- `-VerboseLog`：输出更详细的诊断信息（工具完整路径、`yt-dlp -v` 日志与 `mp4box -info` 完整文本）。

## 实时进度与统计输出

下载全过程会在控制台与窗口标题栏实时展示详细状态：
1. **启动与解析阶段**：支持未指定目录时弹窗选择（或直接传参跳过），显示目标磁盘剩余空间、工具版本、所有可用清晰度列表、CDN 节点切换情况以及是否检测到 `.part` 断点续传缓存。
2. **分片下载阶段（每秒刷新）**：带时间戳的进度条、百分比、已下载/预估总大小/剩余大小、分片计数（`分片 x/y(剩z)`）、瞬时速度（`MiB/s` 与 `Mbps`）、全程均速、已用时间、剩余 ETA 与预计完成时刻，并自动统计网络重试次数。
3. **无损封装与校验阶段**：启用 `gpac -r=mp4mx` 实时输出封装进度，展示 TS->MP4 体积变化、处理吞吐与 `mp4box -info` 轨道摘要，最后打印各阶段耗时明细汇总。

## 加速与封装说明

1. **为什么默认直连且保留 `-Proxy` 选项**：在常规网络下直接连接即可正常下载，无需任何代理。但在部分受限/办公网络环境下，直连虎牙视频 CDN（`videotx-platform` / `videoal-platform`）可能出现超时或限速（`200~400 KiB/s`），此时传入 `-Proxy "http://127.0.0.1:7890"` 可恢复高速下载（`4~10 MiB/s`）；另外部分腾讯云节点（`videotx-platform.cdn.huya.com`）较慢，脚本默认自动切换到阿里云节点（`videoal-platform.cdn.huya.com`）并开启 24 线程分片并发。
2. **为什么使用 GPAC 无损封装**：虎牙点播流为 HLS MPEG-TS 分片。脚本先使用 ASCII 临时文件名下载原始 `.ts` 流，再通过 `gpac -r=mp4mx -i ... -o ...:store=fstart` 无损转封装为 Fast-Start 标准 MP4（不重编码），经 `mp4box -info` 校验音视频轨道与时长无误后，再重命名为最终中文标题并清理临时文件。
