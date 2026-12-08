# Video Downloader（多平台便携视频下载工具集）

自包含的多平台视频下载与无损封装工具仓库：内置便携版 `yt-dlp` 与 `GPAC`（`gpac` / `mp4box`），无需额外安装 `ffmpeg` 或配置系统环境变量即可开箱使用。采用可扩展的平台适配器架构，目前**首个专属优化支持虎牙（Huya）**，后续可平滑扩展 Bilibili、抖音、YouTube 等平台。

## 目录结构

```text
video-downloader/
├── download.bat                # CMD 一键入口（透传所有命名/位置参数）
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

### 方式一：命令行一键调用（任意顺序、任意组合传参）

`download.bat` 支持**命名参数（短参 / 长参 / PowerShell 参数）**以及**传统位置简写**，只传一个或任意组合都可以：

```bat
:: 查看完整参数说明
download.bat -h

:: 最简用法：只传链接（弹窗选目录 + 查询分辨率后手动选择）
download.bat "https://www.huya.com/video/play/1234567890.html"

:: 只指定分辨率（仍弹窗选目录）
download.bat "https://www.huya.com/video/play/1234567890.html" -q 720P

:: 只指定保存目录（仍列出可选分辨率供手动选择）
download.bat "https://www.huya.com/video/play/1234567890.html" -o "D:\Videos"

:: 任意顺序组合：例如代理 + 线程数 + 无交互 + 链接放最后
download.bat -p "http://127.0.0.1:7890" -t 16 --no-dialog "https://www.huya.com/video/play/1234567890.html"

:: GNU 长参数 = 赋值写法也支持
download.bat --quality=720P --out "D:\Videos" --dry-run "https://www.huya.com/video/play/1234567890.html"

:: 也兼容裸传位置简写
download.bat "https://www.huya.com/video/play/1234567890.html" "D:\Videos" 720P
```

### 方式二：PowerShell 直接调用

```powershell
.\scripts\download.ps1 -Url "https://www.huya.com/video/play/1234567890.html" -q 720P -o ".\downloads" -t 16 -v
```

### 全部参数一览

| 短参 / 长参 / PowerShell 参数 | 说明 | 默认值 |
| --- | --- | --- |
| `-u`, `--url`, `-Url` | 视频链接（也可直接裸传，位置任意） | 必填 |
| `-o`, `--out`, `--outdir`, `-OutDir` | 保存目录 | 未传时弹窗选择（起始为 `shell:Downloads`） |
| `-q`, `--quality`, `-Quality` | 分辨率或格式 ID（如 `1080P`/`720P`/`4K`/`best`） | 未传时查询后手动选择 |
| `-p`, `--proxy`, `-Proxy` | 代理地址（如 `http://127.0.0.1:7890`） | 空（直连） |
| `-t`, `--threads`, `-Threads` | 并发下载线程数 | `24` |
| `--no-dialog`, `-NoDialog` | 禁止弹窗与交互提示（使用 `shell:Downloads` + 最高画质） | 关闭 |
| `--keep-ts`, `-KeepTs` | HLS 封装完成后保留原始 `.raw.ts` | 关闭 |
| `--no-cdn-optimize`, `-NoCdnOptimize` | 禁用平台适配器 CDN 优化（兼容别名 `-NoAliCdn`） | 关闭 |
| `--dry-run`, `-DryRun` | 演习模式：只解析信息与流地址，不弹窗、不下载 | 关闭 |
| `-v`, `--verbose`, `-VerboseLog` | 输出工具完整路径、`yt-dlp -v` 与完整 `mp4box -info` | 关闭 |
| `-h`, `--help`, `/?`, `-Help` | 显示帮助信息 | - |

## 实时进度与封装说明

1. **实时进度与分阶段统计**：实时输出带时间戳的进度条、分片计数、瞬时/全程均速（`MiB/s` 与 `Mbps`）、ETA 与预计完成时刻、GPAC 封装进度与各阶段耗时汇总。
2. **为什么默认直连且保留 `-Proxy` 选项**：常规网络下直接连接即可正常下载，无需代理；若在受限/办公网络遇到直连超时或限速，按需传入 `-p "http://127.0.0.1:7890"` 即可。
3. **GPAC 无损封装**：对于 HLS（`.m3u8`）分片流，先以 ASCII 临时文件名下载原始 `.ts`，再通过 `gpac -r=mp4mx -i ... -o ...:store=fstart` 无损转封装为 Fast-Start 标准 MP4（不重编码），经 `mp4box -info` 校验音视频轨道无误后重命名并清理临时文件。
