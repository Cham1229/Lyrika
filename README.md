<div align="center">

# Lyrika

**优雅、高可用的 iOS 实时动态歌词伴侣**

*Real-time dynamic lyrics for iOS with Live Activities, Dynamic Island, Widgets, StandBy, and Picture-in-Picture.*

<p>
  <img src="https://img.shields.io/badge/Platform-iOS%2017%2B%20%7C%20iPadOS%2017%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="Platform" />
  <img src="https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
  <img src="https://img.shields.io/badge/APIs-100%25%20Public%20APIs-34C759?style=flat-square" alt="Public APIs Only" />
  <img src="https://img.shields.io/badge/Build-No--Mac%20GitHub%20Actions-2088FF?style=flat-square&logo=githubactions&logoColor=white" alt="No-Mac CI Build" />
  <a href="https://github.com/Cham1229/Lyrika/issues/9">
    <img src="https://img.shields.io/badge/Stage-P0%20Active%20Dev-7C3AED?style=flat-square" alt="Stage" />
  </a>
  <a href="https://github.com/Cham1229/Lyrika/issues">
    <img src="https://img.shields.io/github/issues/Cham1229/Lyrika?style=flat-square&color=0EA5E9" alt="GitHub Issues" />
  </a>
</p>

<p>
  <a href="#features">核心特性</a> ·
  <a href="#support-matrix">支持矩阵</a> ·
  <a href="#architecture">架构设计</a> ·
  <a href="#engineering">工程亮点</a> ·
  <a href="#getting-started">无 Mac 构建与安装</a> ·
  <a href="#roadmap">开发路线图</a>
</p>

</div>

---

> [!NOTE]
> **项目状态**：Lyrika 是一款面向个人自用与开源交流的洁净室（Clean-Room）原生 Swift 应用，坚持 **100% Apple 公开 API**、**无商业付费墙**，并针对 **无本地 Mac + 免费 Apple ID 自签** 场景进行了全链路工程优化。当前核心代码正在 [`integration/lyrika-p0`](https://github.com/Cham1229/Lyrika/tree/integration/lyrika-p0) 分支按 [P0 总规格 #9](https://github.com/Cham1229/Lyrika/issues/9) 持续落地，稳定后合入 `main`。

---

<a id="features"></a>
## ✨ 核心特性

### 🎭 多端实时歌词载体
- **灵动岛与锁屏实时活动（Live Activities & Dynamic Island）**：支持紧凑态、最小化态、展开态与独立宽度切换，锁屏半透明磨砂底色与全天候显示（AOD）适配，封面主题取色与双语译文同屏展示。
- **桌面与待机显示双小组件（Widgets & StandBy）**：同时提供 **歌词小组件** 与 **封面播控小组件**，覆盖 4 种尺寸（`Small` / `Medium` / `Large` / `ExtraLarge`）与 5 套精选主题，支持静态黑胶盘面与交互式 `AppIntents` 后台刷新播控。
- **画中画悬浮歌词窗（Picture-in-Picture）**：基于 `AVPictureInPictureVideoCallViewController` 提供 3 种悬浮形态，支持单行/双行切换、横竖屏自适应与拉起后自动切回原音乐应用，切出前台依然持续滚动。
- **沉浸式全屏歌词页**：支持逐字卡拉 OK 高亮与景深模糊、译文一键切换、单曲时间偏移微调（`±0.5s`）、纯音乐标记与手动搜词选词。

### 🎧 多音乐源无感同步
- **Apple Music**：基于 `MusicKit`（`SystemMusicPlayer`）实时感知切歌与进度，内置本地曲库封面回退与边界异常（如 `NaN` 进度）防护。
- **Spotify 双模式**：
  - **快捷模式（App Remote）**：直连本机 Spotify 客户端，低延迟同步播放状态与切歌事件。
  - **完整模式（原生 Web PKCE）**：基于 `ASWebAuthenticationSession` 实现纯客户端 OAuth 2.0 PKCE（零 `Client Secret`、零自建后端），自适应轮询并适配最新 `/v1/me/library` 收藏接口。
- **本地歌词管理**：支持系统「用 Lyrika 打开」、文件 App 共享目录与应用内选择器导入 `.lrc` / `.lrcx` / `.ttml`，支持同名覆盖刷新及烘焙单曲偏移后的 `.lrc` 导出。

### ⚡ 高可用五源歌词引擎
- **分层并行竞速 + 早到采纳**：
  1. **Tier 0（离线毫秒级命中）**：本地导入文件 → 按平台曲目持久化的**选词记忆** → 磁盘缓存。
  2. **Tier 1A（平台 ID 精准直击）**：直连开源社区 `AMLL-TTML-DB`，按 Apple Music / Spotify 平台曲目 ID 静态拉取标准逐字 TTML 与人工校对双语译文，零模糊错配。
  3. **Tier 1B（全曲库并行竞速）**：纯 HTTPS 并行检索 **网易云（`YRC` + 译文）**、**QQ 音乐（`QRC` + 译文）**、**酷狗（`KRC` + 译文）** 与 **`LRCLIB`**，综合元数据、时长偏差、逐字与译文维度自动打分选优。
- **源级熔断器与别名检索**：单源异常自动进入 `Closed → Open → HalfOpen` 冷却隔离，保护切歌响应预算；支持歌手双语别名并集检索与多规则制作人元信息正则清洗。
- **零成本热配置与逃生舱**：内置包内默认配置 + GitHub 静态 JSON 远程热配置（校验后原子切换，失败自动回退）；预留标准 **自定义 HTTP 歌词源逃生舱**，随时可挂接个人边缘代理（如 Cloudflare Workers）热修协议，无需重新编译装机。

---

<a id="support-matrix"></a>
## 🎵 支持矩阵

### 音乐源与同步能力

| 音乐源 | 同步方式 | 核心特性 | 阶段 |
| :--- | :--- | :--- | :---: |
| **Apple Music** | `MusicKit` (`SystemMusicPlayer`) | 切歌/进度监听、本地曲库封面回退、优雅收藏降级 | `P0-A` |
| **Spotify（快捷模式）** | `SpotifyiOS` App Remote | 低延迟本地 IPC 同步、锁屏休眠识别与断连重连 | `P0-A` |
| **Spotify（完整模式）** | 原生 `ASWebAuthenticationSession` PKCE | 零后端、自适应轮询、Token 单写者续期、`/v1/me/library` 点赞 | `P0-A` |
| **本地歌词** | 文件共享 / `UTType` 系统打开 / 内置选择器 | `.lrc` / `.lrcx` / `.ttml` 导入、覆盖刷新与偏移烘焙导出 | `P0-B` |
| **环境识歌** | `ShazamKit` (`SHManagedSession`) | 连续识歌与时间轴偏移推演 | `P2` |

### 歌词格式解析能力

| 格式 | 逐行时间轴 | 逐字 / 音节高亮 | 内嵌译文 / 双行归并 | 说明 |
| :--- | :---: | :---: | :---: | :--- |
| **`.lrc`** | ✅ | — | ✅ | 支持多时间戳展开与同时间戳双行译文归并 |
| **`.lrcx`** | ✅ | ✅ | ✅ | 扩展逐字时间戳与双语扩展格式 |
| **`.ttml`** | ✅ | ✅ | ✅ | W3C / AMLL 音节级标准逐字格式 |
| **`YRC`** | ✅ | ✅ | ✅ | 网易云逐字格式与 `tlyric` 译文对齐 |
| **`QRC`** | ✅ | ✅ | ✅ | QQ 音乐逐字格式与 `trans` 译文对齐 |
| **`KRC`** | ✅ | ✅ | ✅ | 酷狗逐字格式（本地解码）与译文对齐 |

---

<a id="architecture"></a>
## 🏛️ 架构设计

Lyrika 采用 **核心逻辑与平台严格解耦** 的模块化 Swift 架构：纯 Swift 核心包不依赖 UIKit，可直接在 Linux CI 中高频运行单元测试；跨进程边界坚持 **主进程单写者 + Widget 扩展只读消费**。

```mermaid
flowchart LR
    subgraph Sources["音乐源与配置"]
        AM["Apple Music (MusicKit)"]
        SP["Spotify (App Remote / PKCE)"]
        LOCAL["本地歌词 (.lrc / .lrcx / .ttml)"]
        CFG["静态 JSON 热配置 / 自定义逃生舱"]
    end

    subgraph Engine["LyricsEngineKit (纯 Swift Package)"]
        PARSER["六格式统一解析器"]
        RACING["五源并行竞速 + 源级熔断器"]
        WINDOW["前瞻窗口切片与防回绕算法"]
    end

    subgraph Platform["LyrikaPlatformKit (iOS 适配层)"]
        AUDIO["AudioSessionCoordinator 租约仲裁"]
        STORE["动态 App Group 共享存储 (单写者)"]
    end

    subgraph Surfaces["多端实时歌词展示"]
        APP["LyrikaApp (全屏页 / 首页 / PiP 悬浮窗 / 后台 Intent)"]
        EXT["LyrikaWidgetExtension (只读: 灵动岛 / 锁屏 / 桌面与 StandBy 小组件)"]
    end

    AM --> Platform
    SP --> Platform
    LOCAL --> PARSER
    CFG --> RACING

    Platform <--> Engine
    PARSER --> WINDOW
    RACING --> PARSER

    STORE --> APP
    STORE -. "NSFileCoordinator 只读快照" .-> EXT
    AUDIO --> APP
```

### 模块划分

| 模块 | 定位与职责 | 测试环境 |
| :--- | :--- | :--- |
| **`LyricsEngineKit`** | 纯 Swift 核心引擎（无 UIKit 依赖）：核心领域模型、6 格式解析器、5 源并行竞速与熔断打分、正则清洗、热配置校验、前瞻窗口切片与防回绕调度 | Linux / macOS (`swift test`) |
| **`LyrikaPlatformKit`** | iOS 平台适配层：Apple Music / Spotify 适配器、`AudioSessionCoordinator` 音频会话租约管理、动态 App Group 文件协调存储、结构化验收日志器 | iOS Simulator / 真机 |
| **`LyrikaApp`** | SwiftUI 主程序：三载体实时预览首页、全屏歌词页、Live Activity 调度、PiP 悬浮歌词管理器、后台 `LiveActivityIntent` / `AudioPlaybackIntent` 宿主 | iOS 17+ / iPadOS 17+ |
| **`LyrikaWidgetExtension`** | 轻量只读渲染扩展：严格控制扩展内存上限，仅消费主进程写入的共享快照与缩略图，渲染灵动岛、锁屏实时活动、桌面与 StandBy 双小组件 | iOS 17+ / iPadOS 17+ |

---

<a id="engineering"></a>
## 🛡️ 关键工程机制

<details open>
<summary><strong>1. 防 60 秒幽灵回绕双层防线 & 锁屏退化三态</strong></summary>

- **有界前瞻窗口（Lookahead Window）**：单次下发给 Live Activity 的时间窗口严格控制在 `≤ 30.0s` 且载荷 `< 2 KB`，并绑定 `ActivityContent(state:staleDate:)` 到窗口终点。
- **双层防回绕**：窗口内采用有界截断的 `Text(timerInterval:)` 驱动免唤醒推进，彻底消除无界计时器带来的 60 秒周期回绕；暂停时立即切换为纯静态文本渲染。
- **锁屏退化三态**：明确区分 **「待同步」**（切歌暂未读出曲目）、**「重连中」**（Spotify App Remote 断连）与 **「待刷新」**（主进程挂起导致窗口耗尽，`context.isStale == true` 时卸载旧歌词层并提供一键刷新入口）。

</details>

<details>
<summary><strong>2. 主进程单写者模型与播放轮次隔离</strong></summary>

- 所有播放器状态采集、Spotify OAuth Refresh Token 续期与歌词检索均收敛在主 App 后台进程 Actor 内执行，彻底杜绝主进程与 Widget 扩展并发刷新 Token 触发 `invalid_grant` 互踢。
- 每次切歌或切换音源递增单调的 **播放轮次（`playbackGeneration`）**，所有异步网络与解析回调写入前均核对轮次与**平台曲目**键，自动丢弃快速连切（如 `A → B → A`）遗留的迟到结果。

</details>

<details>
<summary><strong>3. 统一音频会话租约仲裁（AudioSessionCoordinator）</strong></summary>

- 后台混音静音保活、PiP 悬浮歌词窗（以及规划中的 ShazamKit 环境识歌）统一向 `AudioSessionCoordinator` 申请和释放**音频会话租约**。
- 避免关闭 PiP 时误杀后台保活会话，并与 `CallKit`（`CXCallObserver`）来电中断、系统音频打断及 CarPlay 路由变化联动恢复。

</details>

<details>
<summary><strong>4. 免费 Apple ID 自签友好设计</strong></summary>

- **动态 App Group 读取**：禁止在代码中硬编码 App Group Suite Name，统一从 `Info.plist` 动态读取，兼容 Sideloadly / AltStore / SideStore 等工具在免费 Apple ID 重签时自动改写 Bundle ID 与 App Group ID 的行为。
- **零凭据入库**：仓库不保存任何 Apple 签名证书、私钥或 Spotify `Client Secret`，通过 GitHub Actions 直接输出纯净未签名 `.ipa` 供个人本地自签。

</details>

---

<a id="getting-started"></a>
## 🚀 快速开始与无 Mac 构建

Lyrika 从立项之初即面向 **Windows / Linux 开发者无本地 Mac 交付** 设计，借助公开仓库免费的 GitHub Actions Linux & macOS Runner 完成测试与打包。

规格查找、CI 验证和并行工单交接见[开发协作指南](CONTRIBUTING.md)。

> [!TIP]
> 源码与 CI 工作流当前在 [`integration/lyrika-p0`](https://github.com/Cham1229/Lyrika/tree/integration/lyrika-p0) 分支持续集成，以下命令适用于该开发分支（合入 `main` 后将直接可用）。

### 1. 环境要求
- **目标设备**：iPhone / iPad（iOS / iPadOS **17.0+**，部分控制中心与离线翻译特性需要 iOS 18+）
- **核心包测试**：Swift **5.10+**（Linux / macOS 均可）
- **云端构建**：GitHub Actions `macos-15` + [`XcodeGen`](https://github.com/yonaskolb/XcodeGen)

### 2. 运行纯 Swift 核心单元测试（Linux / macOS）

```bash
git clone -b integration/lyrika-p0 https://github.com/Cham1229/Lyrika.git
cd Lyrika
swift test --package-path Packages/LyricsEngineKit
```

### 3. 无 Mac 云端构建未签名 IPA & 自签安装

1. 在 GitHub 仓库的 **Actions** 页面运行 **Build unsigned iOS IPA** 工作流（由 `XcodeGen` 生成 `Lyrika.xcodeproj` 并以 `CODE_SIGNING_ALLOWED=NO` 打包）。
2. 在构建产物（Artifacts）中下载 **`Lyrika-unsigned.ipa`**（已校验主 App 与 `LyrikaWidgetExtension.appex` 结构完整且无残留签名）。
3. 使用 **Sideloadly**、**AltStore** 或 **SideStore** 配合免费 Apple ID 重签安装到 iPhone 即可体验（Windows 与 macOS 均支持）。

---

<a id="roadmap"></a>
## 🗺️ 开发路线图

开发任务已拆解并公开追踪在 [GitHub Issues](https://github.com/Cham1229/Lyrika/issues) 中，核心规格详见 [P0 总规格 #9](https://github.com/Cham1229/Lyrika/issues/9)（含子规格 [#10](https://github.com/Cham1229/Lyrika/issues/10) / [#11](https://github.com/Cham1229/Lyrika/issues/11) / [#12](https://github.com/Cham1229/Lyrika/issues/12) / [#13](https://github.com/Cham1229/Lyrika/issues/13)）。

- [ ] **P0-A — 核心同步与高可用歌词闭环**
  - `LyricsEngineKit` 6 格式解析、5 源并行竞速与源级熔断器
  - GitHub 静态 JSON 热配置与自定义 HTTP 逃生舱
  - Apple Music & Spotify（App Remote + 原生 PKCE）双源同步
  - 主 App 首页、全屏歌词页、Live Activity（防回绕 + 锁屏退化三态）
  - 内置结构化验收日志导出（JSONL）与无 Mac 云端 IPA 构建闭环
- [ ] **P0-B — 多端载体与本地歌词闭环**
  - 桌面与 StandBy 双小组件（5 主题 × 4 尺寸 + 静态黑胶）
  - PiP 悬浮歌词窗（3 形态 + 自动回跳）
  - 本地 `.lrc` / `.lrcx` / `.ttml` 导入、覆盖刷新与偏移烘焙导出
  - 7 个核心 `AppIntents` 与 `lyrika://` 深链路由
- [ ] **P1 — 全场景系统集成与语言增强**
  - iOS 18 控制中心双开关、CarPlay 独立延迟与兼容模式、Apple Watch Smart Stack
  - Siri 快捷指令短语、OpenCC 繁简转换、日语假名注音、iOS 18 端侧离线翻译、8 语种本地化
- [ ] **P2 — 外围体验补齐与平台扩展**
  - `ShazamKit` 环境识歌、4 画幅歌词海报分享、TipKit 引导、Apple Silicon Mac 适配

---

## ⚠️ 声明与致谢

- **声明**：本项目仅供个人学习、技术研究与自用，采用 100% 公开 API 洁净室实现，不包含任何受版权保护的音频或歌词数据；文中提及的 Apple Music、Spotify 等商标与服务均归其各自权利人所有。
- **致谢**：感谢开源歌词社区 [`AMLL-TTML-DB`](https://github.com/amll-dev/amll-ttml-db) 与 [`LRCLIB`](https://lrclib.net/) 为跨平台高质量歌词生态做出的贡献。
