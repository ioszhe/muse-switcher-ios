import SwiftUI

struct WebDavSyncSheet: View {
    @Environment(\.dismiss) private var dismiss

    @State var config: WebDavConfig
    let isWorking: Bool
    let statusText: String
    let isError: Bool

    var onSave: (WebDavConfig) -> Void
    var onTest: (WebDavConfig) -> Void
    var onPull: (WebDavConfig) -> Void
    var onPush: (WebDavConfig, Bool) -> Void

    @State private var showPasswords = false
    @State private var confirmOverwrite = false

    private var lastSyncLabel: String {
        guard config.lastSyncAt > 0 else { return "从未同步" }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df.string(from: Date(timeIntervalSince1970: TimeInterval(config.lastSyncAt)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("WebDAV 地址")
                            .font(.subheadline)
                        Spacer()
                        Button("填入坚果云模板") {
                            config.url = "https://dav.jianguoyun.com/dav/"
                            if config.remotePath.isEmpty {
                                config.remotePath = "MuseSwitcher/accounts.musesync"
                            }
                        }
                        .font(.caption)
                    }
                    TextField("https://dav.jianguoyun.com/dav/", text: $config.url)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("用户名", text: $config.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Group {
                        if showPasswords {
                            TextField("WebDAV 密码 / 应用密码", text: $config.password)
                        } else {
                            SecureField("WebDAV 密码 / 应用密码", text: $config.password)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    TextField("远程路径（如 MuseSwitcher/accounts.musesync）", text: $config.remotePath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("本机名称（记录账号创建来源）", text: $config.deviceName)
                        .autocorrectionDisabled()
                } header: {
                    Text("服务器配置")
                } footer: {
                    Text("上次同步：\(lastSyncLabel)。密码仅保存在本机，不会随同步包上传。")
                }

                Section {
                    Group {
                        if showPasswords {
                            TextField("同步加密密码（两端一致，至少 4 位）", text: $config.syncPassword)
                        } else {
                            SecureField("同步加密密码（两端一致，至少 4 位）", text: $config.syncPassword)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Toggle("显示密码", isOn: $showPasswords)
                } header: {
                    Text("端到端加密（AES-256-GCM）")
                }

                if !statusText.isEmpty {
                    Section {
                        HStack(spacing: 8) {
                            if isWorking { ProgressView() }
                            Text(statusText)
                                .font(.footnote)
                                .foregroundStyle(isError ? .red : MuseColors.textPrimary)
                        }
                    }
                }

                Section {
                    Button("测试连接") {
                        onSave(config)
                        onTest(config)
                    }
                    .disabled(isWorking || config.url.trimmingCharacters(in: .whitespaces).isEmpty)

                    Button("保存配置") {
                        onSave(config)
                    }
                    .disabled(isWorking)

                    Button("拉取合并") {
                        onSave(config)
                        onPull(config)
                    }
                    .disabled(isWorking || !config.isReady)

                    Button("推送合并") {
                        onSave(config)
                        onPush(config, false)
                    }
                    .fontWeight(.semibold)
                    .disabled(isWorking || !config.isReady)

                    Button("强制覆盖远端", role: .destructive) {
                        confirmOverwrite = true
                    }
                    .disabled(isWorking || !config.isReady)
                }
            }
            .navigationTitle("WebDAV 同步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .disabled(isWorking)
                }
            }
            .alert("确认覆盖远端同步包？", isPresented: $confirmOverwrite) {
                Button("取消", role: .cancel) {}
                Button("确认覆盖", role: .destructive) {
                    onSave(config)
                    onPush(config, true)
                }
            } message: {
                Text("将直接用本机账号与顺序覆盖远端「\(config.remotePath)」，不合并远端独有账号。")
            }
        }
    }
}
