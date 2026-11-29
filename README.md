# Lyrika

适用于 iOS 17+ / iPadOS / Apple Silicon 的实时动态歌词应用，支持灵动岛与实时活动（Live Activities）、桌面与待机显示小组件（Widgets / StandBy）、画中画悬浮歌词（Picture-in-Picture）以及多音乐源同步。

## 核心特性规划

- **多音乐源同步**：支持 Apple Music（`MusicKit`）、Spotify（iOS SDK 与 OAuth 2.0 + PKCE Web API）、环境识歌（`ShazamKit`）以及本地 `.lrc` / `.ttml` 歌词导入。
- **多端歌词展示**：
  - 锁屏与灵动岛实时歌词（`ActivityKit`）
  - 桌面与 StandBy 小组件（`WidgetKit`），支持控制中心/交互式组件（`AppIntents`）
  - 画中画（PiP）悬浮歌词窗，适配前台切换至其他音乐客户端后持续展示
- **歌词引擎与增强**：精确时间轴解析与检索、元数据正则清洗、繁简转换与多语种翻译支持、App Group 跨进程缓存共享。
- **后台同步保活**：基于混音音频会话与 `ContinuousClock` 精确调度歌词切换，兼容来电让路（`CallKit`）与 CarPlay 音频路由切换。

## 架构概览

本项目采用模块化、全公开 API 的洁净室工程架构：

- `LyricsEngineKit`：核心模型、LRC/TTML 解析与时间轴匹配、正则清洗、App Group 共享缓存层
- `MusicSourceAdapters`：Apple Music、Spotify、Shazam 与本地歌词适配器
- `LyrikaApp`：主程序界面、后台保活调度与 PiP 悬浮歌词管理器
- `LyrikaWidgetExtension`：Live Activity、桌面/StandBy 小组件及 `AppIntents` 交互扩展

## 开发路线图

- **Phase 1：核心模型与共享底座**
  - 搭建 `LyricsEngineKit`（曲目/播放状态模型、LRC/TTML 解析器、正则过滤器、App Group 并发安全缓存）。
- **Phase 2：多路音乐源适配器**
  - 实现 Apple Music、Spotify（App Remote + PKCE Web API）、Shazam 与本地文件导入适配器及进度去抖。
- **Phase 3：后台保活与调度引擎**
  - 实现混音后台保活、`ContinuousClock` 切行调度、通话暂停恢复与 CarPlay 路由监听。
- **Phase 4：多端延伸界面与 AppIntents**
  - 实现 Live Activity（锁屏/灵动岛）、桌面/StandBy 小组件、控制中心开关、`AppIntents` 与 PiP 悬浮窗。
- **Phase 5：多语种与体验打磨**
  - 完善本地化、繁简转换、端侧翻译、新手引导与歌词海报分享渲染。
