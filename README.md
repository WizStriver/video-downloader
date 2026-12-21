# Video Downloader（多平台便携视频下载工具集）

仓库内置便携版 `yt-dlp` 与 `FFmpeg`（`ffmpeg` / `ffprobe`），无需配置这些工具的系统环境变量。现有平台适配器支持 **虎牙（Huya）**、**X / Twitter**、**798 直播雷达（798.moe）**、**抖音（Douyin）** 和 **哔哩哔哩（Bilibili）**。抖音解析另需本机已授权的 `chrome-cdp-relay`。

## 目录结构

```text
video-downloader/
├── download.bat                # CMD 一键入口（透传所有命名/位置参数）
├── downloads/                  # 预留本地下载目录（已忽略媒体文件）
├── scripts/
│   ├── download.ps1            # 统一多平台下载、进度展示、无损封装与校验入口
│   ├── chrome-cdp-relay.ps1    # 通过本机中继在临时 Chrome 标签页内查询数据
│   ├── set_proxy.ps1           # 可选：当前会话代理环境变量开关脚本
│   └── platforms/
│       ├── 798moe.ps1          # 798 直播雷达适配（Chrome CDP 会话解析 / 虎牙 CDN 切片直连）
│       ├── bilibili.ps1        # 哔哩哔哩适配（H.264 优先 / DASH 无损合流 / 可选 Chrome 登录态）
│       ├── douyin.ps1          # 抖音搜索页与视频直链适配
│       ├── huya.ps1            # 虎牙平台专属适配（直连解析 / 阿里云 CDN 优选）
│       └── x.ps1               # X / Twitter 平台专属适配（本地代理探测 / 单推文隔离 / 音画合一 MP4 优先）
└── tools/
    ├── yt-dlp/
    │   └── yt-dlp.exe          # 便携版 yt-dlp
    └── ffmpeg/                 # 便携版 FFmpeg 8.1 LGPL 运行时（ffmpeg.exe / ffprobe.exe 及依赖 DLL）
```

## 支持平台与扩展方式

| 平台 | 状态 | 说明 |
| --- | --- | --- |
| 虎牙 (`huya.com`) | ✅ 已内置专属优化 | 默认直连解析元数据、优选阿里云 CDN、HLS 无损封装 |
| X / Twitter (`x.com` / `twitter.com`) | ✅ 已内置专属优化 | 自动探测本地代理、`--no-playlist` 单视频隔离、优先音画合一 MP4、支持 `-c cookies.txt` |
| 798 直播雷达 (`798.moe`) | ✅ 已内置专属优化 | 自动读取 Chrome `DevToolsActivePort` / `--cdp` 解析回放元数据与 HLS 清单，直连虎牙 CDN 切片高并发下载与防漂移封装 |
| 抖音 (`douyin.com`) | ✅ 已内置专属优化 | 从搜索页的 `modal_id` 或视频直链提取作品 ID，复用本机 `chrome-cdp-relay` 获取各画质 MP4 |
| 哔哩哔哩 (`bilibili.com` / `b23.tv`) | ✅ 已内置专属优化 | 同分辨率优先 H.264、自动 DASH 音画无损合并、支持 `-q audio` 纯音频；可选复用 Chrome `SESSDATA` 解锁 720P/1080P/4K |
| 其他 `yt-dlp` 支持站点 | 🔧 通用模式支持 | 未命中专属适配器时自动按通用模式解析与下载，后续可按需添加专属适配 |

新增平台适配只需在 `scripts/platforms/` 下添加一个 `.ps1` 文件（例如 `bilibili.ps1`），返回包含 `Name`、`DisplayName`、`Match`、`PreferDirectMetadata`、`AutoDetectLocalProxy`、`NoPlaylist`、`PreferMuxedFormats`、`OptimizeStreamUrl` 等字段的哈希表即可，[download.ps1](scripts/download.ps1) 会自动扫描加载。

## 快速开始

### 方式一：命令行一键调用（任意顺序、任意组合传参）

`download.bat` 支持**命名参数（短参 / 长参 / PowerShell 参数）**以及**传统位置简写**，只传一个或任意组合都可以：

```bat
:: 查看完整参数说明
download.bat -h

:: 虎牙：只传链接（弹窗选目录 + 查询分辨率后手动选）
download.bat "https://www.huya.com/video/play/1234567890.html"

:: X / Twitter：只传链接（自动探测本地代理 + 弹窗选目录 + 列出音画合一 MP4 分辨率）
download.bat "https://x.com/example_user/status/1234567890123456789/video/1"

:: 798 直播雷达：只传回放链接（复用已开启远程调试的 Chrome 会话，直连虎牙 CDN 并发下载）
download.bat "https://798.moe/cut/example_streamer?replay=1234"

:: 哔哩哔哩：自动 DASH 音画无损合并（若 Chrome 已登录且中继可用，自动解锁高清）
download.bat "https://www.bilibili.com/video/BV1xx411c7mD"

:: 哔哩哔哩 / 任意 DASH 站点：仅下载纯音频（如 m4a）
download.bat "https://www.bilibili.com/video/BV1xx411c7mD" -q audio

:: 只指定分辨率（仍弹窗选目录）
download.bat "https://www.huya.com/video/play/1234567890.html" -q 720P

:: 只指定保存目录（仍列出可选分辨率供手动选择）
download.bat "https://x.com/example_user/status/1234567890123456789/video/1" -o "D:\Videos"

:: 任意顺序组合：例如手动指定代理 + 线程数 + 无交互 + 链接放最后
download.bat -p "http://127.0.0.1:7890" -t 16 --no-dialog "https://x.com/example_user/status/1234567890123456789/video/1"

:: 携带 cookies.txt 下载登录/年龄限制视频
download.bat "https://x.com/..." -c "D:\cookies.txt"

:: GNU 长参数 = 赋值写法也支持
download.bat --quality=720P --out "D:\Videos" --dry-run "https://www.huya.com/video/play/1234567890.html"
```

### 方式二：PowerShell 直接调用

```powershell
.\scripts\download.ps1 -Url "https://x.com/example_user/status/1234567890123456789/video/1" -o ".\downloads" -v
```

### 下载抖音单条视频

1. 打开日常使用的 Chrome，确认目标视频可播放。先运行本机 `chrome-cdp-relay` 提供的 `ensure_cdp_relay.py`，按 Chrome 提示授权。该中继需单独安装，下载器不导出浏览器 Cookie。
2. 从搜索结果中打开具体作品，复制带 `modal_id` 的链接，或直接复制 `/video/作品ID` 链接。仅有关键词的搜索页不支持批量下载。下例中的作品 ID 需替换为实际值。

```bat
download.bat "https://www.douyin.com/search/example?modal_id=1234567890123456789" -o ".\downloads" -q best --no-dialog
download.bat "https://www.douyin.com/video/1234567890123456789" --dry-run
```

下载器从 Chrome 的 `DevToolsActivePort` 读取端口并校验中继。也可以用 `--cdp` 传入中继实际返回的 `httpEndpoint`、`wsEndpoint` 或端口号。解析时会临时打开后台作品页，核对作品 ID 后关闭该标签页。支持详情页提供的 `douyinvod.com` HTTPS MP4 视频流，默认日志隐藏临时播放地址。若解析失败，请确认中继已连接，并在 Chrome 内检查该作品能否正常播放。

### 全部参数一览

| 短参 / 长参 / PowerShell 参数 | 说明 | 默认值 |
| --- | --- | --- |
| `-u`, `--url`, `-Url` | 视频链接（也可直接裸传，位置任意） | 必填 |
| `-o`, `--out`, `--outdir`, `-OutDir` | 保存目录 | 未传时弹窗选择（起始为 `shell:Downloads`） |
| `-q`, `--quality`, `-Quality` | 分辨率或格式 ID（如 `1080P`/`720P`/`4K`/`best`/`audio`） | 未传时查询后手动选择 |
| `-p`, `--proxy`, `-Proxy` | 代理地址（如 `http://127.0.0.1:7890`） | 虎牙直连；X 自动探测环境变量/系统代理/`7890`/`7897`/`10809`/`10808` |
| `--direct`, `-Direct` | 强制直连，禁用本地代理自动探测 | 关闭 |
| `-c`, `--cookies`, `-Cookies` | 指定 Netscape 格式 `cookies.txt` 文件路径 | 无 |
| `--cdp`, `-Cdp` | 指定 `798.moe` 的 Chrome CDP 地址或抖音的本机 `chrome-cdp-relay` 地址 | 自动读取 Chrome `DevToolsActivePort` |
| `-t`, `--threads`, `-Threads` | 并发下载线程数 | `24` |
| `--no-dialog`, `-NoDialog` | 禁止弹窗与交互提示（使用 `shell:Downloads` + 最高画质） | 关闭 |
| `--keep-ts`, `-KeepTs` | HLS 封装完成后保留原始 `.ts` 临时分片/文件 | 关闭 |
| `--copy-audio`, `-CopyAudio` | 非断流 HLS 仅执行纯 `-c copy` 封装（跳过音频重采样对齐） | 关闭 |
| `--no-cdn-optimize`, `-NoCdnOptimize` | 禁用平台适配器 CDN/流优化（兼容别名 `-NoAliCdn`） | 关闭 |
| `--dry-run`, `-DryRun` | 演习模式：只解析信息与流地址，不弹窗、不下载 | 关闭 |
| `-v`, `--verbose`, `-VerboseLog` | 输出工具完整路径、`yt-dlp -v` 与完整 FFprobe 容器信息 | 关闭 |
| `-h`, `--help`, `/?`, `-Help` | 显示帮助信息 | - |

## 实时进度与封装说明

1. **实时进度与分阶段统计**：实时输出双行原位刷新进度面板（带时间戳、进度条、分片计数、瞬时/全程均速 `MiB/s` 与 `Mbps`、ETA 与预计完成时刻）以及各阶段耗时汇总。
2. **智能代理策略**：虎牙等国内平台默认直连；X / Twitter 在未传 `-p` 且未传 `--direct` 时会自动探测本地代理，避免直接超时。
3. **HLS 断流防音画漂移与 DASH 音画无损合流**：对于 HLS（`.m3u8`）分片流，解析后自动预检 `#EXT-X-DISCONTINUITY` 断流边界——若存在主播断流重连导致的时间戳重置，会按连续区间分组并发下载所有分片，并通过 FFmpeg 分段保留视频 100% 无损直拷（`-c:v copy`）、按时间戳对齐音频（`aresample=async=1` / 纯画面段自动补齐静音轨）后再合并为 Fast-Start 标准 MP4，最后由 `ffprobe` 校验音视频轨时长差（对非断流且只需纯流复制的场景可加 `--copy-audio`）。对于 B 站等 DASH 音画分离流，选中视频画质后会自动搭配最佳音轨通过 `yt-dlp` 与内置 `ffmpeg` 无损合并为 Fast-Start MP4；传入 `-q audio` / `-q bestaudio` 可仅下载纯音频。若平台直接提供音画合一 MP4（如 X `http-*`），则跳过 TS 封装，直接经 `ffprobe` 校验后输出。
