# Lyrika

[![Swift Core Tests](https://github.com/Cham1229/Lyrika/actions/workflows/core-tests.yml/badge.svg)](https://github.com/Cham1229/Lyrika/actions/workflows/core-tests.yml)
[![Build Unsigned IPA](https://github.com/Cham1229/Lyrika/actions/workflows/ios-build-ipa.yml/badge.svg)](https://github.com/Cham1229/Lyrika/actions/workflows/ios-build-ipa.yml)

适用于 iOS 17+ / iPadOS 的实时动态歌词应用，将当前播放的歌词同步到灵动岛、锁屏、桌面小组件与画中画悬浮窗。全功能开放，支持 Apple Music、Spotify 与本地歌词。

## 功能

- **灵动岛与锁屏**：通过实时活动同步滚动歌词，支持译文、封面取色、手动刷新与播控。
- **桌面与 StandBy 小组件**：提供歌词、封面播控两款小组件，支持四种尺寸、五套主题与黑胶样式。
- **画中画悬浮歌词**：切出播放器后继续悬浮展示歌词，提供三种条形尺寸，支持自动切回音乐 App。
- **全屏歌词与微调**：支持逐字 / 逐行高亮、双语译文、手动换词、单曲时间偏移与纯音乐标记。
- **多源与本地歌词**：聚合 AMLL-TTML-DB、网易云、QQ 音乐、酷狗、LRCLIB 与自定义 HTTP 源，支持 `.lrc` / `.lrcx` / `.ttml` / `YRC` / `QRC` / `KRC` 解析及本地导入导出。

## 安装与构建

### 下载未签名 IPA 自签安装

1. 在 **Actions → [Build unsigned iOS IPA](https://github.com/Cham1229/Lyrika/actions/workflows/ios-build-ipa.yml)** 下载最新构建的 `Lyrika-unsigned` 工件，解压得到 `Lyrika-unsigned.ipa`。
2. 使用 Sideloadly 等工具通过 Apple ID 签名安装到 iOS 17+ 设备（保留内含的 `LyrikaWidgetExtension.appex`）。
3. 首次打开前在系统设置中信任开发者证书并开启开发者模式。

> 免费 Apple ID 自签有效期为 7 天，到期前使用同一账号续签即可。

### 使用 Xcode 构建

需要 Xcode 16+ 与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：

```bash
git clone https://github.com/Cham1229/Lyrika.git
cd Lyrika
xcodegen generate
open Lyrika.xcodeproj
```

打开工程后，为 `Lyrika` 与 `LyrikaWidgetExtension` 配置签名团队与 App Group 即可编译运行。

## 音乐源配置

- **Apple Music**：授予媒体库权限即可同步播放状态与封面。
- **Spotify**：支持快捷模式（App Remote，需在 Spotify Developer Dashboard 登记 Bundle ID 与回调 `lyrika-spotify-sdk://callback`）与完整模式（Web PKCE，登记回调 `lyrika-spotify-web://callback` 后直接在应用内填入 Client ID 授权）。
- **本地歌词**：支持在「文件」App 中选择「用 Lyrika 打开」或在应用内导入 `.lrc` / `.lrcx` / `.ttml` 文件；首次打开也可直接使用内置离线演示。

## 仓库结构

仅使用 Apple 公开 API，核心逻辑与界面扩展分离：

- [`Packages/LyricsEngineKit`](Packages/LyricsEngineKit) — 歌词格式解析、多源检索打分、时间轴调度与配置（纯 Swift）
- [`Packages/LyrikaPlatformKit`](Packages/LyrikaPlatformKit) — 音乐源适配、共享快照、音频会话与深链路由
- [`Targets/LyrikaApp`](Targets/LyrikaApp) — 主应用界面、实时活动管理与画中画悬浮窗
- [`Targets/LyrikaWidgetExtension`](Targets/LyrikaWidgetExtension) — 实时活动与桌面 / StandBy 小组件（快捷交互位于 [`Targets/LyrikaIntents`](Targets/LyrikaIntents)）

规格查找、CI 验证和并行工单交接见[开发协作指南](CONTRIBUTING.md)。

---

<sub>Lyrika 仅用于个人学习与日常听歌辅助，在线歌词内容归对应来源与版权方所有。</sub>
