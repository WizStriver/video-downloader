# Video Downloader（多平台便携视频下载工具集）

自包含的多平台视频下载与无损封装工具仓库：内置便携版 `yt-dlp` 与 `GPAC`（`gpac` / `mp4box`），无需额外安装 `ffmpeg` 或配置系统环境变量即可开箱使用。采用可扩展的平台适配器架构，目前**首个专属优化支持虎牙（Huya）**，后续可平滑扩展 Bilibili、抖音、YouTube 等平台。

## 目录结构

```text
video-downloader/
├── download.bat                # CMD 一键入口
├── downloads/                  # 预留本地下载目录（已忽略媒体文件）
├── scripts/
│   ├── download.ps1            # 统一多平台下载、进度展示、无损封装与校验入口
│   ├── set_proxy.ps1           # 可选：当前会话代理环境变量开关脚本
│   └── platforms/
│       └── huya.ps1            # 虎牙平台专属适配（链接匹配 / 直连解析 / 阿里云 CDN 优选）
└── tools/
    ├── yt-dlp/
    │   └── yt-dlp.exe          # 便携版 yt-dlp
    └── gpac/                   # 便携版 GPAC 运行时（gpac.exe / mp4box.exe 及最小依赖 DLL）
```

## 支持平台与扩展方式

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| 虎牙 (`huya.com`) | ✅ 已内置专属优化 | 自动直连解析元数据、优选阿里云 CDN、HLS 无损封装 |
| 其他 `yt-dlp` 支持站点 | 🔧 通用模式支持 | 未命中专属适配器时自动按通用模式解析与下载，后续可按需添加专属适配 |

新增平台适配只需在 `scripts/platforms/` 下添加一个 `.ps1` 文件（例如 `bilibili.ps1`），返回包含 `Name`、`DisplayName`、`Match`、`PreferDirectMetadata`、`OptimizeStreamUrl` 等字段的哈希表即可，[download.ps1](scripts/download.ps1) 会自动扫描加载。

## 快速开始

### 方式一：命令行一键下载（默认直连，未传目录/分辨率时自动提示选择）

```bat
:: 查看帮助
download.bat -h

:: 最简用法：弹窗选择保存目录 + 查询可用分辨率后手动选择
download.bat "https://www.huya.com/video/play/1234567890.html"

:: 直接传目录参数（跳过目录弹窗，仍会列出可选分辨率供手动选择）
download.bat "https://www.huya.com/video/play/1234567890.html" "D:\Videos"

:: 指定目录 + 分辨率（跳过全部交互；支持 1080P / 720P / 480P / 360P / 2K / 4K / best）
download.bat "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P

:: 弹窗选目录 + 指定分辨率 + 代理（当本地网络直连 CDN 限速/超时时按需使用）
download.bat "https://www.huya.com/video/play/1234567890.html" 1080P "http://127.0.0.1:7890"
```

### 方式二：PowerShell 高级参数调用

```powershell
# 未指定 -OutDir / -Quality 时：弹窗选目录 + 查询分辨率列表后手动选择
.\scripts\download.ps1 -Url "https://www.huya.com/video/play/1234567890.html"

# 跳过全部交互弹窗，直接保存到 Windows 系统“下载”文件夹（shell:Downloads）+ 最高画质
.\scripts\download.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -NoDialog

# 自定义输出目录、分辨率、并发数与详细日志（如本地网络被限速，可按需加上 -Proxy）
.\scripts\download.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -Quality 1080P -OutDir ".\downloads" -Threads 24 -VerboseLog

# 仅校验工具、解析可选分辨率与流地址，不实际下载
.\scripts\download.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -DryRun
```

常用参数说明：
- `-OutDir`：保存目录。**不传时默认弹出 Windows 文件夹选择窗口**（起始目录自动定位到系统 `shell:Downloads`）；传入目录则直接保存，不再弹窗。
- `-Quality`：目标画质/分辨率。**不传时自动查询 `yt-dlp` 返回的所有可用分辨率列表并提示输入序号选择**（直接回车默认选最高画质 `[1]`）；传入例如 `1080P`、`720P`、`4K`、`best` 则直接匹配下载。
- `-NoDialog`：禁止一切交互提示（适合无人值守/批处理，未传 `-OutDir` 时用 `shell:Downloads`，未传 `-Quality` 时自动选最高画质）。
- `-Proxy`：可选代理地址，默认为空（直连，无需代理）。若所在网络直连视频 CDN 超时或被限速，可手动传入例如 `-Proxy "http://127.0.0.1:7890"`。
- `-Threads`：并发下载线程数，默认 `24`。
- `-KeepTs`：HLS 封装完成后保留原始 `.raw.ts` 文件。
- `-NoCdnOptimize`（兼容旧别名 `-NoAliCdn`）：禁用平台适配器对流地址的 CDN 节点优化。
- `-DryRun`：演习模式，只输出工具路径、可选分辨率与流地址（不弹窗、不下载）。
- `-VerboseLog`：输出更详细的诊断信息（工具完整路径、`yt-dlp -v` 日志与 `mp4box -info` 完整文本）。

## 实时进度与封装说明

1. **实时进度与分阶段统计**：实时输出带时间戳的进度条、分片计数、瞬时/全程均速（`MiB/s` 与 `Mbps`）、ETA 与预计完成时刻、GPAC 封装进度与各阶段耗时汇总。
2. **为什么默认直连且保留 `-Proxy` 选项**：常规网络下直接连接即可正常下载，无需代理；若在受限/办公网络遇到直连超时或限速，按需传入 `-Proxy` 即可。
3. **GPAC 无损封装**：对于 HLS（`.m3u8`）分片流，先以 ASCII 临时文件名下载原始 `.ts`，再通过 `gpac -r=mp4mx -i ... -o ...:store=fstart` 无损转封装为 Fast-Start 标准 MP4（不重编码），经 `mp4box -info` 校验音视频轨道无误后重命名并清理临时文件。
