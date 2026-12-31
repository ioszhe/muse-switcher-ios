import SwiftUI
import UniformTypeIdentifiers

@main
struct MuseSwitcherApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var pool = SessionPool()

    @State private var accounts: [Account] = StoreService.loadAccounts()
    @State private var quotas: [String: QuotaInfo] = QuotaService.loadCached()
    @State private var appConfig: AppConfig = StoreService.loadConfig()
    @State private var keepAlive: Int = StoreService.loadConfig().keepAlive
    @State private var searchQuery: String = ""
    @State private var selectedSource: String? = {
        let raw = (UserDefaults.standard.string(forKey: "ui.selectedSource") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }()
    @State private var activeSessionKey: String? = nil
    @State private var isRefreshingQuotas = false
    @State private var refreshRevision = 0

    @State private var showImportSheet = false
    @State private var showWebDavSheet = false
    @State private var webDavConfig: WebDavConfig = WebDavConfig.load()
    @State private var webDavWorking = false
    @State private var webDavStatus = ""
    @State private var webDavIsError = false
    @State private var showFileImporter = false
    @State private var showFileExporter = false
    @State private var exportDoc = CookieExportDocument(text: "[]")
    @State private var exportFilename = "cookies.txt"
    @State private var showSettingsSheet = false
    @State private var showLogsSheet = false
    @State private var renameTarget: Account? = nil
    @State private var changeEmailTarget: Account? = nil
    @State private var promoteTargetSession: IsolatedSession? = nil
    @State private var resetTarget: Account? = nil
    @State private var deleteTarget: Account? = nil

    var body: some Scene {
        WindowGroup {
            Group {
                if let key = activeSessionKey, let session = pool.session(for: key) {
                    let currentAcc = accounts.first { $0.email == session.email }
                    BrowserView(
                        session: session,
                        onBackToList: {
                            activeSessionKey = nil
                            if let acc = currentAcc, !session.isBlank {
                                session.autoPersist {
                                    refreshSingleQuotaSilently(acc)
                                }
                            } else {
                                session.autoPersist()
                            }
                        },
                        onCopyURL: { copyURL($0) },
                        onResetAccount: {
                            if let acc = currentAcc { resetTarget = acc }
                        },
                        onRefreshQuota: {
                            if let acc = currentAcc { refreshSingleQuota(acc) }
                        },
                        onExportCookie: {
                            if let acc = currentAcc {
                                exportCookie(for: acc)
                            } else if session.isBlank {
                                exportCookie(from: session)
                            }
                        },
                        onPromoteBlank: {
                            if session.isBlank {
                                promoteTargetSession = session
                            }
                        },
                        onChangeEmail: {
                            if let acc = currentAcc {
                                changeEmailTarget = acc
                            }
                        },
                        onCloseSession: {
                            activeSessionKey = nil
                            if !session.isBlank {
                                session.autoPersistCookiesOnly {
                                    pool.closeSession(session.email, persist: false)
                                    if let acc = currentAcc {
                                        refreshSingleQuotaSilently(acc)
                                    }
                                }
                            } else {
                                pool.closeSession(session.email, persist: false)
                            }
                        }
                    )
                } else {
                    AccountListView(
                        items: filteredItems,
                        totalCount: accounts.count,
                        activeCount: pool.activeCount,
                        sourceOptions: sourceOptions,
                        selectedSource: $selectedSource,
                        searchQuery: $searchQuery,
                        isRefreshingQuotas: isRefreshingQuotas,
                        statusMessage: pool.statusMessage,
                        onOpenAccount: { acc in
                            let s = pool.openAccount(acc)
                            if let idx = accounts.firstIndex(where: { $0.email == acc.email }) {
                                accounts[idx].lastUsed = Date().timeIntervalSince1970
                                StoreService.saveAccounts(accounts)
                            }
                            activeSessionKey = s.email
                        },
                        onOpenBlank: {
                            let s = pool.openBlank()
                            activeSessionKey = s.email
                        },
                        onOpenImport: { showImportSheet = true },
                        onOpenSync: {
                            webDavConfig = WebDavConfig.load()
                            webDavStatus = ""
                            webDavIsError = false
                            showWebDavSheet = true
                        },
                        onOpenSettings: { showSettingsSheet = true },
                        onRefreshAccounts: { refreshAccountsStatus() },
                        onRefreshSingleQuota: { refreshSingleQuota($0) },
                        onResetAccount: { resetTarget = $0 },
                        onExportCookie: { exportCookie(for: $0) },
                        onRenameAccount: { renameTarget = $0 },
                        onChangeEmail: { changeEmailTarget = $0 },
                        onDeleteAccount: { deleteTarget = $0 },
                        onMoveAccount: { acc, delta in moveAccount(acc, delta: delta) }
                    )
                }
            }
            .onAppear {
                pool.keepAlive = keepAlive
            }
            .onChange(of: keepAlive) { _, next in
                pool.keepAlive = next
                appConfig.keepAlive = next
                StoreService.saveConfig(appConfig)
            }
            .onChange(of: sourceOptions) { _, next in
                if !accounts.isEmpty, let cur = selectedSource, !next.contains(where: { $0.key == cur }) {
                    selectedSource = nil
                }
            }
            .onChange(of: selectedSource) { _, next in
                if let next = next, !next.isEmpty {
                    UserDefaults.standard.set(next, forKey: "ui.selectedSource")
                } else {
                    UserDefaults.standard.removeObject(forKey: "ui.selectedSource")
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background || phase == .inactive {
                    pool.persistAll()
                }
            }
            .sheet(item: Binding(
                get: { pool.popupStack.last },
                set: { val in
                    if val == nil { pool.closeTopPopup() }
                }
            )) { popup in
                PopupSheetView(
                    controller: popup,
                    onCopyURL: { copyURL($0) },
                    onClose: { pool.closeTopPopup() }
                )
                .interactiveDismissDisabled(false)
            }
            .sheet(isPresented: $showImportSheet) {
                ImportSheetView(
                    onPickFile: { showFileImporter = true },
                    onImportPaste: { hint, raw in importFromText(emailHint: hint, rawText: raw) }
                )
            }
            .sheet(isPresented: $showWebDavSheet) {
                WebDavSyncSheet(
                    config: webDavConfig,
                    isWorking: webDavWorking,
                    statusText: webDavStatus,
                    isError: webDavIsError,
                    onSave: { cfg in
                        webDavConfig = cfg
                        do {
                            try cfg.save()
                            webDavIsError = false
                            webDavStatus = "已保存到本机"
                        } catch {
                            webDavIsError = true
                            webDavStatus = "保存失败：\(error.localizedDescription)"
                        }
                    },
                    onTest: { cfg in testWebDav(cfg) },
                    onPull: { cfg in pullWebDav(cfg) },
                    onPush: { cfg, force in pushWebDav(cfg, forceOverwrite: force) }
                )
            }
            .sheet(item: $renameTarget) { acc in
                RenameSheetView(email: acc.email, name: acc.name ?? "") { newName in
                    if let idx = accounts.firstIndex(where: { $0.email == acc.email }) {
                        accounts[idx].name = newName.isEmpty ? nil : newName
                        accounts[idx].updatedAt = Date().timeIntervalSince1970
                        StoreService.saveAccounts(accounts)
                    }
                }
            }
            .sheet(item: $changeEmailTarget) { acc in
                ChangeEmailSheetView(currentEmail: acc.email, existingEmails: accounts.map { $0.email }) { newEmail in
                    renameEmail(account: acc, newEmail: newEmail)
                }
            }
            .sheet(item: $promoteTargetSession) { blankSession in
                PromoteBlankSheetView(existingEmails: accounts.map { $0.email }) { newEmail, customName in
                    promoteBlank(session: blankSession, newEmail: newEmail, customName: customName)
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                SettingsSheetView(
                    keepAlive: $keepAlive,
                    isRefreshingQuotas: isRefreshingQuotas,
                    onRefreshAllQuotas: { refreshAllQuotas() }
                ) {
                    showLogsSheet = true
                }
            }
            .sheet(isPresented: $showLogsSheet) {
                LogSheetView(logText: AppPaths.readRecentLogs())
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.plainText, .json, .data],
                allowsMultipleSelection: true
            ) { result in
                handleFileImport(result)
            }
            .fileExporter(
                isPresented: $showFileExporter,
                document: exportDoc,
                contentType: .plainText,
                defaultFilename: exportFilename
            ) { res in
                switch res {
                case .success:
                    pool.statusMessage = "已导出 \(exportFilename)"
                case .failure(let err):
                    pool.statusMessage = "导出失败：\(err.localizedDescription)"
                }
            }
            .alert("清空重登", isPresented: Binding(
                get: { resetTarget != nil },
                set: { if !$0 { resetTarget = nil } }
            )) {
                Button("取消", role: .cancel) { resetTarget = nil }
                Button("清空重登") {
                    guard let acc = resetTarget else { return }
                    resetTarget = nil
                    pool.resetAccount(acc)
                    let s = pool.openAccount(acc)
                    activeSessionKey = s.email
                }
            } message: {
                Text("确定清空「\(resetTarget?.displayName ?? "")」的本地会话 Cookie 与缓存并重注快照吗？\n\n设备 ID（hatch:debug:device-id）与设备凭证 Cookie（datr、hatch_native_auth_device、__Host-hatch_one_tap、ig_did）将被保留。")
            }
            .alert("删除账号", isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            )) {
                Button("取消", role: .cancel) { deleteTarget = nil }
                Button("删除", role: .destructive) {
                    guard let acc = deleteTarget else { return }
                    deleteTarget = nil
                    if activeSessionKey == acc.email { activeSessionKey = nil }
                    pool.deleteAccountData(acc.email)
                    StoreService.recordDeleted(acc.email)
                    accounts.removeAll { $0.email == acc.email }
                    quotas.removeValue(forKey: acc.email)
                    StoreService.saveAccounts(accounts)
                    QuotaService.saveCached(quotas)
                    pool.statusMessage = "已删除 \(acc.displayName)"
                }
            } message: {
                Text("确定删除「\(deleteTarget?.displayName ?? "")」及其本地隔离数据吗？此操作不可撤销。")
            }
        }
    }

    private var sourceOptions: [SourceOption] {
        _ = refreshRevision
        var counts: [String: Int] = [:]
        var noneCount = 0
        for acc in accounts {
            let cb = (acc.createdBy ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if cb.isEmpty {
                noneCount += 1
            } else {
                counts[cb, default: 0] += 1
            }
        }
        var out = counts.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
            .map { SourceOption(key: $0, label: $0, count: counts[$0] ?? 0) }
        if noneCount > 0 {
            out.append(SourceOption(key: sourceNoneKey, label: "无来源", count: noneCount))
        }
        return out
    }

    private var effectiveSource: String? {
        guard let cur = selectedSource else { return nil }
        return sourceOptions.contains(where: { $0.key == cur }) ? cur : nil
    }

    private var filteredItems: [AccountRowItem] {
        _ = refreshRevision
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let src = effectiveSource
        return accounts.filter { acc in
            let matchSearch = q.isEmpty ||
                acc.email.lowercased().contains(q) ||
                acc.displayName.lowercased().contains(q)
            let cb = (acc.createdBy ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let matchSource: Bool
            if let src {
                matchSource = (src == sourceNoneKey) ? cb.isEmpty : (cb == src)
            } else {
                matchSource = true
            }
            return matchSearch && matchSource
        }.map { acc in
            let rtURL = AppPaths.ensureRuntimeCookie(for: acc)
            let exp = StoreService.deviceExpiry(from: rtURL).map { formatExpiryShort($0.date) }
            return AccountRowItem(
                account: acc,
                quota: quotas[acc.email],
                isActive: pool.hasSession(acc.email),
                loginOk: pool.loginStatus[acc.email],
                deviceExpiryText: exp,
                hasDeviceId: StoreService.savedDeviceId(acc.email) != nil
            )
        }
    }

    private func copyURL(_ url: String) {
        guard !url.isEmpty else { return }
        UIPasteboard.general.string = url
        pool.statusMessage = "已复制链接"
    }

    private func upsertCookieAccount(email: String, rawJSON: String) -> Bool {
        let cookies = StoreService.parseCookiesJSON(rawJSON, filterExpired: false)
        guard !cookies.isEmpty else { return false }
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty else { return false }

        let impURL = AppPaths.importedCookieURL(cleanEmail)
        let rtURL = AppPaths.runtimeCookieURL(cleanEmail)
        StoreService.saveCookies(cookies, to: impURL)
        StoreService.saveCookies(cookies, to: rtURL)

        let now = Date().timeIntervalSince1970
        StoreService.clearDeleted(cleanEmail)
        if let idx = accounts.firstIndex(where: { $0.email.caseInsensitiveCompare(cleanEmail) == .orderedSame }) {
            accounts[idx].type = "cookie"
            accounts[idx].secret = impURL.path
            accounts[idx].updatedAt = now
        } else {
            accounts.append(Account(email: cleanEmail, type: "cookie", secret: impURL.path, updatedAt: now, createdBy: WebDavConfig.load().effectiveDeviceName))
        }
        StoreService.saveAccounts(accounts)
        return true
    }

    private func importFromText(emailHint: String, rawText: String) {
        let cleaned = rawText.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
        if cleaned.hasPrefix("[") {
            let email = emailHint.isEmpty ? "acct_\(Int(Date().timeIntervalSince1970) % 100000)@cookie" : emailHint
            if upsertCookieAccount(email: email, rawJSON: cleaned) {
                pool.statusMessage = "已导入 \(email)"
            } else {
                pool.statusMessage = "未解析到有效 Cookie JSON"
            }
            return
        }

        var added = 0
        for line in cleaned.components(separatedBy: .newlines) {
            guard let acc = StoreService.parseAccountLine(line) else { continue }
            if let idx = accounts.firstIndex(where: { $0.email.caseInsensitiveCompare(acc.email) == .orderedSame }) {
                accounts[idx] = acc
            } else {
                accounts.append(acc)
            }
            added += 1
        }
        if added > 0 {
            StoreService.saveAccounts(accounts)
            pool.statusMessage = "已导入 \(added) 个账号"
        } else {
            pool.statusMessage = "未识别到有效账号行或 Cookie JSON"
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else {
            pool.statusMessage = "文件选择取消或失败"
            return
        }
        var imported = 0
        for url in urls {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let cleaned = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}").union(.whitespacesAndNewlines))
            let stem = url.deletingPathExtension().lastPathComponent
            if cleaned.hasPrefix("[") {
                if upsertCookieAccount(email: stem, rawJSON: cleaned) { imported += 1 }
            } else {
                for line in cleaned.components(separatedBy: .newlines) {
                    guard let acc = StoreService.parseAccountLine(line) else { continue }
                    if let idx = accounts.firstIndex(where: { $0.email.caseInsensitiveCompare(acc.email) == .orderedSame }) {
                        accounts[idx] = acc
                    } else {
                        accounts.append(acc)
                    }
                    imported += 1
                }
            }
        }
        if imported > 0 {
            StoreService.saveAccounts(accounts)
            pool.statusMessage = "文件导入成功：\(imported) 个"
        } else {
            pool.statusMessage = "未解析到有效账号或 Cookie"
        }
    }

    private func exportCookie(for account: Account) {
        pool.persistAll()
        let rtURL = AppPaths.ensureRuntimeCookie(for: account)
        let cookies = StoreService.loadCookies(from: rtURL)
        exportDoc = CookieExportDocument(text: StoreService.serializeCookies(cookies))
        exportFilename = "\(account.email).txt"
        showFileExporter = true
    }

    private func exportCookie(from session: IsolatedSession) {
        session.exportCookies { cookies in
            exportDoc = CookieExportDocument(text: StoreService.serializeCookies(cookies))
            exportFilename = "\(session.email).txt"
            showFileExporter = true
        }
    }

    private func promoteBlank(session: IsolatedSession, newEmail: String, customName: String) {
        let cur = session.currentURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resumeURL = (cur.hasPrefix("http://") || cur.hasPrefix("https://")) ? cur : nil
        session.exportCookies { cookies in
            session.captureLocalStorageIfMuse { lsJSON in
                let impURL = AppPaths.importedCookieURL(newEmail)
                let rtURL = AppPaths.runtimeCookieURL(newEmail)
                StoreService.saveCookies(cookies, to: impURL)
                StoreService.saveCookies(cookies, to: rtURL)
                if let ls = lsJSON, !ls.isEmpty, ls != "{}" {
                    StoreService.saveLocalStorageJSON(newEmail, json: ls)
                }
                let newAcc = Account(
                    email: newEmail,
                    type: "cookie",
                    secret: impURL.path,
                    lastUsed: Date().timeIntervalSince1970,
                    updatedAt: Date().timeIntervalSince1970,
                    name: customName.isEmpty ? nil : customName,
                    createdBy: WebDavConfig.load().effectiveDeviceName
                )
                accounts.append(newAcc)
                StoreService.saveAccounts(accounts)
                pool.closeSession(session.email, persist: false)
                let opened = pool.openAccount(newAcc, initialURL: resumeURL)
                activeSessionKey = opened.email
                pool.statusMessage = "已转为正式账号 \(newEmail)（\(cookies.count) 条 Cookie）"
            }
        }
    }

    private func renameEmail(account: Account, newEmail: String) {
        let oldEmail = account.email
        guard oldEmail != newEmail else { return }
        let live = pool.session(for: oldEmail)
        let wasOpen = live != nil
        let cur = live?.currentURL.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resumeURL = (cur.hasPrefix("http://") || cur.hasPrefix("https://")) ? cur : nil

        let finish: ([CookieItem]?, String?) -> Void = { liveCookies, lsJSON in
            let fm = FileManager.default
            let oldImp = AppPaths.importedCookieURL(oldEmail)
            let newImp = AppPaths.importedCookieURL(newEmail)
            let oldRt = AppPaths.runtimeCookieURL(oldEmail)
            let newRt = AppPaths.runtimeCookieURL(newEmail)
            var newSecret = account.secret

            if account.type == "cookie" {
                if let cookies = liveCookies, !cookies.isEmpty {
                    StoreService.saveCookies(cookies, to: newImp)
                    StoreService.saveCookies(cookies, to: newRt)
                } else {
                    if fm.fileExists(atPath: oldImp.path) {
                        try? fm.removeItem(at: newImp)
                        try? fm.copyItem(at: oldImp, to: newImp)
                    }
                    if fm.fileExists(atPath: oldRt.path) {
                        try? fm.removeItem(at: newRt)
                        try? fm.copyItem(at: oldRt, to: newRt)
                    } else if fm.fileExists(atPath: newImp.path) {
                        try? fm.removeItem(at: newRt)
                        try? fm.copyItem(at: newImp, to: newRt)
                    }
                }
                if account.secret == oldImp.path || account.secret.isEmpty {
                    newSecret = newImp.path
                }
            }

            if let ls = lsJSON, !ls.isEmpty, ls != "{}" {
                StoreService.saveLocalStorageJSON(newEmail, json: ls)
            } else {
                let oldLs = AppPaths.localStorageURL(oldEmail)
                let newLs = AppPaths.localStorageURL(newEmail)
                if fm.fileExists(atPath: oldLs.path) {
                    try? fm.removeItem(at: newLs)
                    try? fm.copyItem(at: oldLs, to: newLs)
                }
            }

            pool.deleteAccountData(oldEmail)
            StoreService.recordDeleted(oldEmail)
            StoreService.clearDeleted(newEmail)
            var updated = account
            updated.email = newEmail
            updated.secret = newSecret
            updated.updatedAt = Date().timeIntervalSince1970
            if let idx = accounts.firstIndex(where: { $0.email == oldEmail }) {
                accounts[idx] = updated
                StoreService.saveAccounts(accounts)
            }
            if let q = quotas.removeValue(forKey: oldEmail) {
                quotas[newEmail] = q
                QuotaService.saveCached(quotas)
            }
            refreshRevision += 1
            if wasOpen && account.type == "cookie" {
                let reopened = pool.openAccount(updated, initialURL: resumeURL)
                activeSessionKey = reopened.email
            } else if activeSessionKey == oldEmail {
                activeSessionKey = nil
            }
            pool.statusMessage = "已将邮箱修改为 \(newEmail)"
        }

        if let session = live {
            session.exportCookies { cookies in
                session.captureLocalStorageIfMuse { lsJSON in
                    finish(cookies, lsJSON)
                }
            }
        } else {
            finish(nil, nil)
        }
    }

    private func refreshSingleQuota(_ account: Account) {
        Task {
            pool.persistAll()
            pool.statusMessage = "查询 \(account.displayName) 额度…"
            let res = await QuotaService.fetchQuota(cookieURL: AppPaths.ensureRuntimeCookie(for: account))
            if res.ok {
                quotas[account.email] = res
                QuotaService.saveCached(quotas)
                pool.statusMessage = "\(account.displayName): \(res.text)"
            } else {
                pool.statusMessage = "\(account.displayName): \(res.error ?? "失败")"
            }
        }
    }

    private func refreshSingleQuotaSilently(_ account: Account) {
        guard account.type == "cookie" else { return }
        Task {
            let res = await QuotaService.fetchQuota(cookieURL: AppPaths.ensureRuntimeCookie(for: account))
            if res.ok {
                quotas[account.email] = res
                QuotaService.saveCached(quotas)
            }
        }
    }

    private func refreshAccountsStatus() {
        pool.persistAll()
        accounts = StoreService.loadAccounts()
        refreshRevision += 1
        pool.statusMessage = "已刷新账号状态"
    }

    private func refreshAllQuotas() {
        guard !isRefreshingQuotas else { return }
        Task {
            isRefreshingQuotas = true
            pool.persistAll()
            pool.statusMessage = "批量查询额度…"
            let (updated, okCount, failCount) = await QuotaService.refreshAll(accounts: accounts)
            quotas = updated
            pool.statusMessage = "额度完成：成功 \(okCount)，失败 \(failCount)"
            isRefreshingQuotas = false
        }
    }

    private func moveAccount(_ account: Account, delta: Int) {
        guard let idx = accounts.firstIndex(where: { $0.email == account.email }) else { return }
        let target = idx + delta
        guard accounts.indices.contains(target) else { return }
        accounts.swapAt(idx, target)
        StoreService.saveAccounts(accounts)
        StoreService.touchOrderUpdated()
    }

    private func testWebDav(_ cfg: WebDavConfig) {
        webDavWorking = true; webDavIsError = false; webDavStatus = "正在测试连接…"
        Task {
            do {
                let msg = try await WebDavSyncService.testConnection(cfg: cfg)
                webDavWorking = false; webDavIsError = false; webDavStatus = msg
            } catch {
                webDavWorking = false; webDavIsError = true; webDavStatus = error.localizedDescription
            }
        }
    }

    private func applySyncResult(_ r: SyncMergeResult) {
        for em in r.changedEmails where pool.hasSession(em) {
            pool.closeSession(em, persist: false)
            if activeSessionKey == em { activeSessionKey = nil }
        }
        accounts = r.accounts
        appConfig = r.config
        keepAlive = r.config.keepAlive
        quotas = r.quotas
        refreshRevision += 1
        pool.statusMessage = "同步完成：\(r.summary)"
    }

    private func pullWebDav(_ cfg: WebDavConfig) {
        webDavWorking = true; webDavIsError = false; webDavStatus = "正在拉取…"
        Task {
            do {
                guard let blob = try await WebDavSyncService.download(cfg: cfg) else {
                    webDavWorking = false; webDavIsError = true
                    webDavStatus = WebDavError.missingRemoteFile.localizedDescription
                    return
                }
                let localAccs = accounts, localCfg = appConfig, localQ = quotas
                let r = try await Task.detached(priority: .userInitiated) {
                    let json = try MuseSyncCrypto.decrypt(blob: blob, password: cfg.syncPassword)
                    return try WebDavSyncService.mergeManifest(
                        remoteData: json, localAccounts: localAccs, localConfig: localCfg,
                        localQuotas: localQ, applyRemoteOrderIfUntracked: true
                    )
                }.value
                applySyncResult(r)
                var updated = cfg; updated.lastSyncAt = r.lastSyncAt
                webDavConfig = updated; try? updated.save()
                webDavWorking = false; webDavIsError = false
                webDavStatus = "拉取成功（\(r.summary)）"
            } catch {
                webDavWorking = false; webDavIsError = true; webDavStatus = error.localizedDescription
            }
        }
    }

    private func pushWebDav(_ cfg: WebDavConfig, forceOverwrite: Bool) {
        webDavWorking = true; webDavIsError = false
        webDavStatus = forceOverwrite ? "正在覆盖上传…" : "正在保存 Cookie 并合并上传…"
        pool.persistAll()
        Task {
            do {
                var prefix = "首次上传成功："
                if !forceOverwrite {
                    if let existing = try await WebDavSyncService.download(cfg: cfg) {
                        let localAccs = accounts, localCfg = appConfig, localQ = quotas
                        let r = try await Task.detached(priority: .userInitiated) {
                            let json = try MuseSyncCrypto.decrypt(blob: existing, password: cfg.syncPassword)
                            return try WebDavSyncService.mergeManifest(
                                remoteData: json, localAccounts: localAccs, localConfig: localCfg, localQuotas: localQ
                            )
                        }.value
                        applySyncResult(r)
                        prefix = "合并（\(r.summary)）并"
                    }
                } else {
                    prefix = "覆盖上传成功："
                }
                let curAccs = accounts, curCfg = appConfig, curQ = quotas
                let (enc, count, ts) = try await Task.detached(priority: .userInitiated) { () -> (Data, Int, Int64) in
                    let data = try WebDavSyncService.buildManifest(accounts: curAccs, config: curCfg, quotas: curQ, deviceName: cfg.effectiveDeviceName, bumpOrder: forceOverwrite)
                    let enc = try MuseSyncCrypto.encrypt(jsonData: data, password: cfg.syncPassword)
                    let cnt = curAccs.filter { $0.type != "blank" }.count
                    return (enc, cnt, Int64(Date().timeIntervalSince1970))
                }.value
                try await WebDavSyncService.upload(cfg: cfg, data: enc)
                let kb = String(format: "%.1f KB", Double(enc.count) / 1024.0)
                let msg = "\(prefix)已上传 \(count) 个账号（\(kb)）"
                var updated = cfg; updated.lastSyncAt = ts
                webDavConfig = updated; try? updated.save()
                webDavWorking = false; webDavIsError = false
                webDavStatus = msg; pool.statusMessage = msg
            } catch {
                webDavWorking = false; webDavIsError = true; webDavStatus = error.localizedDescription
            }
        }
    }
}
