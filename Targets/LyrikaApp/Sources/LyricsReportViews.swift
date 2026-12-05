import LyricsEngineKit
import LyrikaPlatformKit
import SwiftUI

struct LyricsReportSettingsSection: View {
    static let key = "lyrika.v1.report.endpoint"
    @AppStorage(LyricsReportSettingsSection.key, store: LyrikaSettingsStore.current.defaults) private var endpoint = ""
    let featureEnabled: Bool

    var body: some View {
        Section("歌词报错") {
            TextField("HTTPS 上报端点", text: $endpoint)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !featureEnabled {
                Text("远程配置中的歌词上报开关处于关闭状态。").foregroundStyle(.secondary)
            } else if !endpoint.isEmpty, (try? CustomHTTPProvider.validatedEndpoint(endpoint)) == nil {
                Text("请输入有效的 HTTPS 上报端点。").foregroundStyle(.secondary)
            }
        }
    }
}

extension LyricsReportType {
    var label: LocalizedStringKey {
        switch self {
        case .delay: "歌词延迟"
        case .wrongLyrics: "歌词错误"
        case .pureMusic: "应标记为纯音乐"
        }
    }
}
