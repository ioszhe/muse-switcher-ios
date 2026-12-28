import SwiftUI
import UniformTypeIdentifiers

struct CookieExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .json] }
    var text: String

    init(text: String) {
        self.text = text
    }

    init(configuration: ReadConfiguration) throws {
        if let data = configuration.file.regularFileContents {
            text = String(data: data, encoding: .utf8) ?? ""
        } else {
            text = ""
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

struct ImportSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var emailHint = ""
    @State private var rawText = ""
    var onPickFile: () -> Void
    var onImportPaste: (String, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onPickFile()
                        }
                    } label: {
                        Label("从「文件」选择 .txt / .json 导入", systemImage: "folder")
                            .font(.body.weight(.medium))
                    }
                } header: {
                    Text("文件导入")
                }

                Section {
                    TextField("账号邮箱/标识（粘贴纯 Cookie JSON 时必填）", text: $emailHint)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextEditor(text: $rawText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(minHeight: 160)
                } header: {
                    Text("粘贴导入")
                } footer: {
                    Text("支持粘贴 Cookie JSON 数组，或账号行：邮箱----链接、邮箱----密码----client_id----refresh_token")
                }
            }
            .navigationTitle("导入账号 / Cookie")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        onImportPaste(emailHint.trimmingCharacters(in: .whitespacesAndNewlines),
                                      rawText.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct RenameSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let email: String
    @State var name: String
    var onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(email)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    TextField("备注名（留空则显示邮箱）", text: $name)
                        .textInputAutocapitalization(.never)
                }
            }
            .navigationTitle("修改备注名")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(name.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                }
            }
        }
    }
}

struct PromoteBlankSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let existingEmails: [String]
    @State private var email = ""
    @State private var name = ""
    @State private var errorMsg: String? = nil
    var onSave: (String, String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("邮箱 / 账号标识（例如 user@example.com）", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .onChange(of: email) { _, _ in errorMsg = nil }
                    TextField("备注名（可选，留空显示邮箱）", text: $name)
                        .textInputAutocapitalization(.never)
                    if let err = errorMsg {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("将当前空白隔离页的 Cookie 与 localStorage（muse.ai）保存为正式持久化账号，后续自动落盘到 imported_cookies/ 与 runtime_cookies/。")
                }
            }
            .navigationTitle("改邮箱并转为正式账号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存并转换") {
                        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            errorMsg = "邮箱 / 账号标识不能为空"
                            return
                        }
                        if existingEmails.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                            errorMsg = "邮箱已存在：\(trimmed)"
                            return
                        }
                        onSave(trimmed, name.trimmingCharacters(in: .whitespacesAndNewlines))
                        dismiss()
                    }
                    .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct ChangeEmailSheetView: View {
    @Environment(\.dismiss) private var dismiss
    let currentEmail: String
    let existingEmails: [String]
    @State private var email: String
    @State private var errorMsg: String? = nil
    var onSave: (String) -> Void

    init(currentEmail: String, existingEmails: [String], onSave: @escaping (String) -> Void) {
        self.currentEmail = currentEmail
        self.existingEmails = existingEmails
        self._email = State(initialValue: currentEmail)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("新邮箱 / 账号标识", text: $email)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.emailAddress)
                        .onChange(of: email) { _, _ in errorMsg = nil }
                    if let err = errorMsg {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } footer: {
                    Text("将同步迁移该账号的 Cookie 文件、localStorage（设备 ID）与额度缓存，并释放旧的隔离数据存储。")
                }
            }
            .navigationTitle("修改邮箱（账号标识）")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
                        if trimmed.isEmpty {
                            errorMsg = "邮箱 / 账号标识不能为空"
                            return
                        }
                        if trimmed != currentEmail &&
                            existingEmails.contains(where: { $0 != currentEmail && $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                            errorMsg = "邮箱已存在：\(trimmed)"
                            return
                        }
                        onSave(trimmed)
                        dismiss()
                    }
                    .disabled(email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct SettingsSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var keepAlive: Int
    var isRefreshingQuotas: Bool
    var onRefreshAllQuotas: () -> Void
    var onOpenLogs: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper("同时保活会话数：\(keepAlive)", value: $keepAlive, in: 1...10)
                } header: {
                    Text("会话池")
                } footer: {
                    Text("基于 iOS 17+ WKWebsiteDataStore(forIdentifier:) 实现多账号独立 Cookie 与 WebStorage 持久化隔离。")
                }

                Section {
                    HStack {
                        Text("隔离引擎")
                        Spacer()
                        Text("WKWebsiteDataStore UUID")
                            .foregroundStyle(MuseColors.statusGreen)
                            .font(.subheadline.weight(.medium))
                    }
                    HStack {
                        Text("系统版本")
                        Spacer()
                        Text(UIDevice.current.systemVersion)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        onRefreshAllQuotas()
                        dismiss()
                    } label: {
                        Label(isRefreshingQuotas ? "正在批量刷新额度…" : "批量刷全部额度", systemImage: "arrow.clockwise.circle")
                    }
                    .disabled(isRefreshingQuotas)
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                            onOpenLogs()
                        }
                    } label: {
                        Label("查看运行日志", systemImage: "doc.text.magnifyingglass")
                    }
                } header: {
                    Text("诊断")
                }
            }
            .navigationTitle("设置与诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct LogSheetView: View {
    @Environment(\.dismiss) private var dismiss
    @State var logText: String

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(logText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color(white: 0.90))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color(red: 0.067, green: 0.094, blue: 0.153))
            .navigationTitle("运行日志")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("清空", role: .destructive) {
                        AppPaths.clearLogs()
                        logText = "暂无日志"
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }
}
