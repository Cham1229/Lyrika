# Windows 自签安装 Lyrika 离线演示

本文记录工单 #14 的未签名 IPA 构建与离线演示，以及工单 #29 的自签共享快照验收步骤。

## 取得安装包

1. 在 **Actions → Build unsigned iOS IPA** 找到目标提交的构建。向主分支或集成分支推送 iOS 工程变更会自动触发构建。工作流进入默认分支后，也可用 **Run workflow** 选择分支手动运行。[GitHub 手动运行工作流说明](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
2. 构建成功后，从运行详情的 **Artifacts** 下载 `Lyrika-unsigned`，解压外层 ZIP，取出 `Lyrika-unsigned.ipa`。IPA 内含 `Payload/Lyrika.app` 和 `Payload/Lyrika.app/PlugIns/LyrikaWidgetExtension.appex`。

## 用 Sideloadly 签名并安装

1. 在 Windows 安装 Sideloadly 及官方下载页提供的桌面版 iTunes 和 iCloud。用 USB 连接 iOS 17 或以上的 iPhone 或 iPadOS 17 或以上的 iPad，解锁设备，在出现提示时信任电脑。[Sideloadly 下载与 Windows 依赖](https://sideloadly.io/faq)
2. 在 Sideloadly 选中设备，拖入 `Lyrika-unsigned.ipa`，填写个人 Apple ID。检查高级选项中保留 `LyrikaWidgetExtension.appex`，然后点击 **Start**，在 Sideloadly 内完成登录及签名。重新安装或续签时使用相同 Apple ID 和 Bundle ID。[Sideloadly 安装与续签说明](https://sideloadly.io/faq)
3. 如果设备提示开启开发者模式，进入 **设置 → 隐私与安全性 → 开发者模式**，启用后重启并确认。如果打开 App 时出现不受信任提示，进入 **设置 → 通用 → VPN 与设备管理**，信任对应 Apple ID 的开发者证书。[Apple 开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Sideloadly 信任与配对说明](https://sideloadly.io/faq)
4. 免费签名有效期为七天。主应用和小组件各有一个 Bundle ID，需预留两个 App ID 名额。到期前可用同一账号续签。[Sideloadly 免费签名期限与配额](https://sideloadly.io/faq)

## 装机验收

1. 断开网络后打开 Lyrika。首次启动时选择「暂时跳过」，再从首页打开「离线歌词预览」。确认曲目显示为《晨光》，位置为 `0.00` 秒，当前歌词为「晨光落在窗边」。
2. 将滑块分别拖到 `4.00` 和 `4.25` 秒，确认在 `4.25` 秒切换到「风从街角经过」。点击播放以内置时钟推进进度，确认 `8.50` 秒切换到「脚步跟着天亮」。点击暂停，确认进度和歌词同时停住。
3. 在主屏幕的添加小组件界面搜索 **Lyrika**，添加小号小组件。首次安装且尚无播放快照时，小组件显示「打开 Lyrika 同步歌词」。

## 自签后的共享快照验收

主 App 与 Widget 使用 `LYRIKA_APP_GROUP_ID` 声明共享容器。重签时让两个目标的 App Groups entitlement 使用同一个有效组 ID，并同步更新两个 `Info.plist` 中的值。若签名工具只更新 entitlement 和 Bundle ID，运行时也会尝试由签名后的主 App Bundle ID 推导组 ID。

1. 安装重签的 IPA 并添加小号 Lyrika 小组件。播放一首能在主 App 全屏页显示歌词的歌曲，确认小组件显示同一曲目、当前歌词和可用封面。
2. 在设备控制台筛选子系统 `com.lyrika.app`、类别 `app-group`，并显示信息级日志。主 App 和 Widget 的 `container_resolved` 应记录相同的 `group` 与 `container`。对照 `snapshot_written` 和 `snapshot_read` 的 `id` 与 `generation`，确认小组件读到了主 App 提交的快照。
3. 切换到另一首歌曲，确认快照轮次更新，旧歌词和封面随旧曲目撤下。若出现 `container_unavailable`，检查签名后两个目标的 entitlement 及 `Info.plist`，再重试。
4. 联网将主 App 切回前台，等 `remote-config` 类别记录 `config_refreshed`，再切歌触发小组件读取。对照 `app-group` 类别的 `config_read`，确认两个进程记录同一个 `revision`。

WSL 的 SwiftPM 测试覆盖配置解析、只读端回读、并发更新和重启。签名后的容器授权与 WidgetKit 刷新由上述真机步骤验收。

## Spotify 授权配置

- 快捷模式使用 Spotify iOS SDK。在 Spotify Developer Dashboard 登记自签后的 App Bundle ID 和 lyrika-spotify-sdk://callback，再将 Client ID 设置为 GitHub Actions 仓库变量 LYRIKA_SPOTIFY_APP_REMOTE_CLIENT_ID 并构建 IPA。安装后从「设置 → Spotify」选择「快捷模式」。[Spotify iOS SDK 配置](https://developer.spotify.com/documentation/ios/getting-started)
- 完整模式在 Spotify Developer Dashboard 登记 lyrika-spotify-web://callback。安装后从「设置 → Spotify → 完整模式」输入该应用的 Client ID，并在系统授权页确认。[Spotify PKCE 配置](https://developer.spotify.com/documentation/web-api/tutorials/code-pkce-flow)
