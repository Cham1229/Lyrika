# Windows 自签安装 Lyrika 离线演示

本文记录工单 #14 的未签名 IPA 构建、Windows 自签和离线演示验收步骤。

## 取得安装包

1. 在 **Actions → Build unsigned iOS IPA** 找到目标提交的构建。向主分支或集成分支推送 iOS 工程变更会自动触发构建。工作流进入默认分支后，也可用 **Run workflow** 选择分支手动运行。[GitHub 手动运行工作流说明](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow)
2. 构建成功后，从运行详情的 **Artifacts** 下载 `Lyrika-unsigned`，解压外层 ZIP，取出 `Lyrika-unsigned.ipa`。IPA 内含 `Payload/Lyrika.app` 和 `Payload/Lyrika.app/PlugIns/LyrikaWidgetExtension.appex`。

## 用 Sideloadly 签名并安装

1. 在 Windows 安装 Sideloadly 及官方下载页提供的桌面版 iTunes 和 iCloud。用 USB 连接 iOS 17 或以上的 iPhone 或 iPadOS 17 或以上的 iPad，解锁设备，在出现提示时信任电脑。[Sideloadly 下载与 Windows 依赖](https://sideloadly.io/faq)
2. 在 Sideloadly 选中设备，拖入 `Lyrika-unsigned.ipa`，填写个人 Apple ID。检查高级选项中保留 `LyrikaWidgetExtension.appex`，然后点击 **Start**，在 Sideloadly 内完成登录及签名。重新安装或续签时使用相同 Apple ID 和 Bundle ID。[Sideloadly 安装与续签说明](https://sideloadly.io/faq)
3. 如果设备提示开启开发者模式，进入 **设置 → 隐私与安全性 → 开发者模式**，启用后重启并确认。如果打开 App 时出现不受信任提示，进入 **设置 → 通用 → VPN 与设备管理**，信任对应 Apple ID 的开发者证书。[Apple 开发者模式说明](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Sideloadly 信任与配对说明](https://sideloadly.io/faq)
4. 免费签名有效期为七天。主应用和小组件各有一个 Bundle ID，需预留两个 App ID 名额。到期前可用同一账号续签。[Sideloadly 免费签名期限与配额](https://sideloadly.io/faq)

## 装机验收

1. 断开网络后打开 Lyrika，确认曲目显示为《晨光》，位置为 `0.00` 秒，当前歌词为「晨光落在窗边」。
2. 将滑块分别拖到 `4.00` 和 `4.25` 秒，确认在 `4.25` 秒切换到「风从街角经过」。点击播放以内置时钟推进进度，确认 `8.50` 秒切换到「脚步跟着天亮」。点击暂停，确认进度和歌词同时停住。
3. 在主屏幕的添加小组件界面搜索 **Lyrika**，添加小号小组件，确认显示「打开 App 查看离线歌词」。小组件独立显示这条入口提示，曲目与播放时钟位于主 App。
