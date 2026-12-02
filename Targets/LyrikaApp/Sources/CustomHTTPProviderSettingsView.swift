import LyricsEngineKit
import SwiftUI

@MainActor
struct CustomHTTPProviderSettingsView: View {
    @State private var enabled = false
    @State private var endpoint = ""
    @State private var bearerToken = ""
    @State private var hasBearerToken = false
    @State private var removeToken = false
    @State private var loaded = false
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                Toggle("啟用自訂歌詞來源", isOn: $enabled)
                TextField("HTTPS 端點", text: $endpoint)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(hasBearerToken ? String(localized: "替換已儲存的 Bearer 令牌") : String(localized: "Bearer 令牌（選填）"), text: $bearerToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if hasBearerToken, bearerToken.isEmpty {
                    Toggle("移除已儲存的令牌", isOn: $removeToken)
                }
            } footer: {
                Text("啟用後，取詞時會將目前歌曲的資料傳送至此端點。變更端點時請重新輸入所需的令牌。")
            }
            .disabled(!loaded)

            Button("儲存", action: save)
                .disabled(!loaded)
            if let message {
                Text(message)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("自訂歌詞來源")
        .task {
            do {
                apply(try CustomHTTPSettingsStore.load())
                loaded = true
            } catch {
                message = String(localized: "無法讀取自訂歌詞來源設定。")
            }
        }
    }

    private func save() {
        do {
            apply(try CustomHTTPSettingsStore.save(
                enabled: enabled, endpoint: endpoint, bearerToken: bearerToken, removeToken: removeToken
            ))
            message = String(localized: "設定已儲存。")
        } catch CustomHTTPProvider.ConfigurationError.invalidEndpoint {
            message = String(localized: "請輸入有效的 HTTPS 端點，不含帳密、查詢參數或片段。")
        } catch CustomHTTPProvider.ConfigurationError.invalidBearerToken {
            message = String(localized: "Bearer 令牌格式無效。")
        } catch {
            message = String(localized: "無法儲存自訂歌詞來源設定。")
        }
    }

    private func apply(_ settings: CustomHTTPSettingsStore.Settings) {
        enabled = settings.enabled
        endpoint = settings.endpoint
        hasBearerToken = settings.hasBearerToken
        bearerToken = ""
        removeToken = false
    }
}
