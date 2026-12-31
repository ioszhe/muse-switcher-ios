import SwiftUI

let sourceNoneKey = "__NONE__"

struct SourceOption: Identifiable, Equatable {
    let key: String
    let label: String
    let count: Int
    var id: String { key }
}

private var appVersionLabel: String {
    (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "2.0.14"
}

struct AccountRowItem: Identifiable {
    var id: String { account.email }
    let account: Account
    let quota: QuotaInfo?
    let isActive: Bool
    let loginOk: Bool?
    let deviceExpiryText: String?
    let hasDeviceId: Bool
}

struct AccountListView: View {
    let items: [AccountRowItem]
    let totalCount: Int
    let activeCount: Int
    let sourceOptions: [SourceOption]
    @Binding var selectedSource: String?
    @Binding var searchQuery: String
    let isRefreshingQuotas: Bool
    let statusMessage: String

    var onOpenAccount: (Account) -> Void
    var onOpenBlank: () -> Void
    var onOpenImport: () -> Void
    var onOpenSync: () -> Void
    var onOpenSettings: () -> Void
    var onRefreshAccounts: () -> Void
    var onRefreshSingleQuota: (Account) -> Void
    var onResetAccount: (Account) -> Void
    var onExportCookie: (Account) -> Void
    var onRenameAccount: (Account) -> Void
    var onChangeEmail: (Account) -> Void
    var onDeleteAccount: (Account) -> Void
    var onMoveAccount: (Account, Int) -> Void

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            LinearGradient(
                colors: [MuseColors.bgStart, MuseColors.bgEnd],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(spacing: 10) {
                // 顶部栏
                HStack(spacing: 10) {
                    Image("BrandIcon")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 9))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("上号器 v\(appVersionLabel)")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(MuseColors.textPrimary)
                            Text("iOS")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(MuseColors.accentBlue)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MuseColors.accentBlueSoft, in: Capsule())
                        }
                        Text("\(totalCount) 个账号 · \(activeCount) 个已开 · \(statusMessage)")
                            .font(.system(size: 11))
                            .foregroundStyle(MuseColors.textMuted)
                            .lineLimit(1)
                    }

                    Spacer()

                    Button(action: onOpenBlank) {
                        Image(systemName: "plus.rectangle.on.rectangle")
                            .font(.system(size: 15))
                            .foregroundStyle(MuseColors.textPrimary)
                            .frame(width: 32, height: 32)
                    }

                    Button(action: onRefreshAccounts) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(MuseColors.accentBlue)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("刷新账号状态")

                    Button(action: onOpenSync) {
                        Image(systemName: "arrow.triangle.2.circlepath.icloud")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(MuseColors.accentBlue)
                            .frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("WebDAV 同步")

                    Button(action: onOpenSettings) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 15))
                            .foregroundStyle(MuseColors.textPrimary)
                            .frame(width: 32, height: 32)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(MuseColors.cardBg, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white, lineWidth: 1))
                .shadow(color: Color.indigo.opacity(0.06), radius: 8, y: 2)

                if isRefreshingQuotas {
                    ProgressView()
                        .progressViewStyle(.linear)
                        .tint(MuseColors.accentBlue)
                }

                // 搜索框
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(MuseColors.textMuted)
                        .font(.system(size: 14))
                    TextField("按备注名或邮箱搜索…", text: $searchQuery)
                        .font(.system(size: 14))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchQuery.isEmpty {
                        Button { searchQuery = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(MuseColors.dotIdle)
                                .font(.system(size: 14))
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(MuseColors.cardBg, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white, lineWidth: 1))

                // 来源筛选（按 createdBy）
                if !sourceOptions.isEmpty || selectedSource != nil {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            HStack(spacing: 3) {
                                Image(systemName: "desktopcomputer")
                                    .font(.system(size: 10.5))
                                Text("来源")
                                    .font(.system(size: 11))
                            }
                            .foregroundStyle(MuseColors.textMuted)
                            .padding(.trailing, 2)

                            sourcePill(label: "全部 \(totalCount)", selected: selectedSource == nil) {
                                selectedSource = nil
                            }
                            ForEach(sourceOptions) { opt in
                                sourcePill(label: "\(opt.label) \(opt.count)", selected: selectedSource == opt.key) {
                                    selectedSource = opt.key
                                }
                            }
                        }
                    }
                }

                // 账号列表
                if items.isEmpty {
                    Spacer()
                    VStack(spacing: 8) {
                        Text(totalCount == 0 ? "还没有账号" : "未匹配到账号")
                            .font(.headline)
                            .foregroundStyle(MuseColors.textPrimary)
                        Text(totalCount == 0 ? "点击右下角 + 导入 Cookie 文件或粘贴 JSON" : "换个关键词试试")
                            .font(.caption)
                            .foregroundStyle(MuseColors.textMuted)
                        if totalCount == 0 {
                            Button("立即导入账号", action: onOpenImport)
                                .buttonStyle(.borderedProminent)
                                .tint(MuseColors.accentBlue)
                                .padding(.top, 4)
                        }
                    }
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(spacing: 8) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                AccountCardView(
                                    item: item,
                                    canMoveUp: searchQuery.isEmpty && selectedSource == nil && index > 0,
                                    canMoveDown: searchQuery.isEmpty && selectedSource == nil && index < items.count - 1,
                                    onOpen: { onOpenAccount(item.account) },
                                    onRefreshQuota: { onRefreshSingleQuota(item.account) },
                                    onReset: { onResetAccount(item.account) },
                                    onExport: { onExportCookie(item.account) },
                                    onRename: { onRenameAccount(item.account) },
                                    onChangeEmail: { onChangeEmail(item.account) },
                                    onDelete: { onDeleteAccount(item.account) },
                                    onMoveUp: { onMoveAccount(item.account, -1) },
                                    onMoveDown: { onMoveAccount(item.account, +1) }
                                )
                            }
                        }
                        .padding(.bottom, 84)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)

            // 悬浮导入按钮
            Button(action: onOpenImport) {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 56, height: 56)
                    .background(MuseColors.accentBlue, in: RoundedRectangle(cornerRadius: 18))
                    .shadow(color: MuseColors.accentBlue.opacity(0.32), radius: 10, y: 4)
            }
            .padding(.trailing, 18)
            .padding(.bottom, 18)
        }
    }

    private func sourcePill(label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? MuseColors.accentBlue : MuseColors.textMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(selected ? MuseColors.accentBlueSoft : MuseColors.cardBg, in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(selected ? MuseColors.accentBlue.opacity(0.4) : Color.white, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct AccountCardView: View {
    let item: AccountRowItem
    let canMoveUp: Bool
    let canMoveDown: Bool
    var onOpen: () -> Void
    var onRefreshQuota: () -> Void
    var onReset: () -> Void
    var onExport: () -> Void
    var onRename: () -> Void
    var onChangeEmail: () -> Void
    var onDelete: () -> Void
    var onMoveUp: () -> Void
    var onMoveDown: () -> Void

    private var dotColor: Color {
        if item.loginOk == true { return MuseColors.statusGreen }
        if item.loginOk == false { return MuseColors.statusRed }
        if item.isActive { return MuseColors.accentBlue }
        return MuseColors.dotIdle
    }

    private var quotaColor: Color {
        guard let q = item.quota else { return MuseColors.textMuted }
        if !q.ok { return MuseColors.statusRed }
        if let p = q.percent {
            if p <= 15 { return MuseColors.statusRed }
            if p <= 40 { return MuseColors.statusAmber }
        }
        return MuseColors.statusGreen
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(item.account.displayName)
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(MuseColors.textPrimary)
                            .lineLimit(1)

                        if item.isActive {
                            Text("已开")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(MuseColors.accentBlue)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(MuseColors.accentBlueSoft, in: RoundedRectangle(cornerRadius: 5))
                        }

                        if item.hasDeviceId {
                            Text("ID")
                                .font(.system(size: 9.5, weight: .medium))
                                .foregroundStyle(MuseColors.statusGreen)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(MuseColors.statusGreenSoft, in: RoundedRectangle(cornerRadius: 5))
                        }
                    }

                    if let n = item.account.name, !n.isEmpty, n != item.account.email {
                        Text(item.account.email)
                            .font(.system(size: 11))
                            .foregroundStyle(MuseColors.textMuted)
                            .lineLimit(1)
                    }

                    HStack(spacing: 8) {
                        Text(item.quota.map { $0.ok ? $0.listDisplayText : ($0.error ?? "失败") } ?? "未查额度")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(quotaColor)
                            .lineLimit(1)

                        if let exp = item.deviceExpiryText {
                            Text("凭证至 \(exp)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(MuseColors.textMuted)
                        }

                        if let cb = item.account.createdBy, !cb.isEmpty {
                            Text("· \(cb)")
                                .font(.system(size: 10.5))
                                .foregroundStyle(MuseColors.textMuted)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                Menu {
                    Button(action: onOpen) {
                        Label("打开内置页", systemImage: "safari")
                    }
                    Button(action: onReset) {
                        Label("清空重登", systemImage: "arrow.counterclockwise")
                    }
                    Button(action: onRefreshQuota) {
                        Label("刷额度", systemImage: "arrow.clockwise.circle")
                    }
                    Button(action: onExport) {
                        Label("导出 Cookie", systemImage: "square.and.arrow.up")
                    }
                    Button(action: onRename) {
                        Label("修改备注名", systemImage: "pencil")
                    }
                    Button(action: onChangeEmail) {
                        Label("修改邮箱", systemImage: "at")
                    }
                    if canMoveUp {
                        Button(action: onMoveUp) {
                            Label("上移", systemImage: "arrow.up")
                        }
                    }
                    if canMoveDown {
                        Button(action: onMoveDown) {
                            Label("下移", systemImage: "arrow.down")
                        }
                    }
                    Divider()
                    Button(role: .destructive, action: onDelete) {
                        Label("删除账号", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(MuseColors.textMuted)
                        .frame(width: 34, height: 34)
                }
            }

            if let q = item.quota, q.ok, let pct = q.percent {
                ProgressView(value: Double(min(max(pct, 0), 100)), total: 100.0)
                    .tint(quotaColor)
                    .scaleEffect(x: 1, y: 0.55, anchor: .center)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(item.isActive ? MuseColors.selectedCardBg : MuseColors.cardBg, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(item.isActive ? MuseColors.accentBlue.opacity(0.42) : Color.white, lineWidth: 1)
        )
        .shadow(color: Color.indigo.opacity(0.05), radius: 5, y: 1.5)
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .onTapGesture(perform: onOpen)
    }
}
