import Foundation

enum StoreService {
    static let deviceCredentialNames: Set<String> = [
        "__Host-hatch_one_tap", "hatch_native_auth_device", "hatch_gw", "datr"
    ]

    static let resetPreservedDeviceCookies: Set<String> = [
        "datr", "hatch_native_auth_device", "__Host-hatch_one_tap", "ig_did"
    ]

    static func loadAccounts() -> [Account] {
        guard let data = try? Data(contentsOf: AppPaths.accountsFile),
              let arr = try? JSONDecoder().decode([Account].self, from: data) else {
            return []
        }
        return arr
    }

    static func saveAccounts(_ accounts: [Account]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(accounts) {
            try? data.write(to: AppPaths.accountsFile, options: .atomic)
        }
    }

    static func loadConfig() -> AppConfig {
        guard let data = try? Data(contentsOf: AppPaths.configFile),
              let cfg = try? JSONDecoder().decode(AppConfig.self, from: data) else {
            return AppConfig(keepAlive: 2)
        }
        return AppConfig(keepAlive: min(max(cfg.keepAlive, 1), 10), cookieDomains: cfg.cookieDomains)
    }

    static func saveConfig(_ config: AppConfig) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        if let data = try? enc.encode(config) {
            try? data.write(to: AppPaths.configFile, options: .atomic)
        }
    }

    static func loadSyncMeta() -> (deleted: [String: Int64], lastSyncAt: Int64, orderUpdatedAt: Int64) {
        guard let data = try? Data(contentsOf: AppPaths.syncMetaFile),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ([:], 0, 0)
        }
        var del: [String: Int64] = [:]
        if let rawDel = obj["deleted"] as? [String: Any] {
            for (k, v) in rawDel {
                if let n = v as? NSNumber { del[k] = n.int64Value }
            }
        }
        let last = (obj["lastSyncAt"] as? NSNumber)?.int64Value ?? 0
        let ord = (obj["orderUpdatedAt"] as? NSNumber)?.int64Value ?? 0
        return (del, last, ord)
    }

    static func saveSyncMeta(deleted: [String: Int64], lastSyncAt: Int64? = nil, orderUpdatedAt: Int64? = nil) {
        let cur = loadSyncMeta()
        var obj: [String: Any] = [
            "deleted": deleted,
            "lastSyncAt": lastSyncAt ?? cur.lastSyncAt,
            "orderUpdatedAt": orderUpdatedAt ?? cur.orderUpdatedAt,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted]) {
            try? data.write(to: AppPaths.syncMetaFile, options: .atomic)
        }
    }

    static func recordDeleted(_ email: String, ts: Int64? = nil) {
        guard !email.isEmpty else { return }
        var m = loadSyncMeta()
        m.deleted[email] = ts ?? Int64(Date().timeIntervalSince1970)
        saveSyncMeta(deleted: m.deleted, lastSyncAt: m.lastSyncAt, orderUpdatedAt: m.orderUpdatedAt)
    }

    static func clearDeleted(_ email: String) {
        guard !email.isEmpty else { return }
        var m = loadSyncMeta()
        if m.deleted.removeValue(forKey: email) != nil {
            saveSyncMeta(deleted: m.deleted, lastSyncAt: m.lastSyncAt, orderUpdatedAt: m.orderUpdatedAt)
        }
    }

    static func touchOrderUpdated(ts: Int64? = nil) {
        let m = loadSyncMeta()
        let next = ts ?? max(Int64(Date().timeIntervalSince1970), m.orderUpdatedAt + 1)
        saveSyncMeta(deleted: m.deleted, lastSyncAt: m.lastSyncAt, orderUpdatedAt: next)
    }

    static func parseAccountLine(_ rawLine: String) -> Account? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard !line.isEmpty, !line.hasPrefix("#") else { return nil }
        let parts = line.components(separatedBy: "----").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard parts.count >= 2, parts[0].contains("@") else { return nil }
        let email = parts[0]

        if parts.count == 2 {
            return Account(email: email, type: "link", secret: parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")))
        } else if parts.count == 4 {
            return Account(email: email, type: "oauth", secret: "", password: parts[1], clientId: parts[2], refreshToken: parts[3])
        }
        return nil
    }

    static func parseCookiesJSON(_ rawText: String, filterExpired: Bool = true) -> [CookieItem] {
        guard let start = rawText.firstIndex(of: "["),
              let end = rawText.lastIndex(of: "]"),
              end > start else { return [] }
        let slice = String(rawText[start...end])
        guard let data = slice.data(using: .utf8),
              let list = try? JSONDecoder().decode([CookieItem].self, from: data) else { return [] }
        let now = Date().timeIntervalSince1970
        return list.filter { c in
            !c.name.isEmpty && (!filterExpired || c.expires <= 0 || c.expires > now)
        }
    }

    static func loadCookies(from url: URL?, filterExpired: Bool = true) -> [CookieItem] {
        guard let url = url, let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parseCookiesJSON(raw, filterExpired: filterExpired)
    }

    static func serializeCookies(_ cookies: [CookieItem]) -> String {
        let sorted = cookies.sorted {
            let d0 = $0.domain.lowercased()
            let d1 = $1.domain.lowercased()
            if d0 != d1 { return d0 < d1 }
            return $0.name.lowercased() < $1.name.lowercased()
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(sorted),
              let str = String(data: data, encoding: .utf8) else { return "[]" }
        return str
    }

    static func saveCookies(_ cookies: [CookieItem], to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? serializeCookies(cookies).write(to: url, atomically: true, encoding: .utf8)
    }

    static func normalizedDomainKey(domain: String, name: String) -> String {
        let clean = domain.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return "\(clean)|\(name)"
    }

    static func deviceExpiry(from url: URL?) -> (date: Date, name: String)? {
        let now = Date().timeIntervalSince1970
        return loadCookies(from: url)
            .filter { deviceCredentialNames.contains($0.name) && $0.expires > now }
            .min { $0.expires < $1.expires }
            .map { (Date(timeIntervalSince1970: $0.expires), $0.name) }
    }

    /// 清空重登时重建 runtime_cookies：以原始导入快照为准，保留缺失的设备 ID Cookie，不改动 localStorage.json。
    @discardableResult
    static func resetRuntimeCookiePreservingDeviceIds(for account: Account) -> Int {
        let rtURL = AppPaths.runtimeCookieURL(account.email)
        let savedDeviceCookies = loadCookies(from: rtURL)
            .filter { resetPreservedDeviceCookies.contains($0.name) }

        try? FileManager.default.removeItem(at: rtURL)

        let srcURL = AppPaths.resolveSourceCookieURL(for: account)
        var merged = loadCookies(from: srcURL)
        var keys = Set(merged.map { normalizedDomainKey(domain: $0.domain, name: $0.name) })

        for dc in savedDeviceCookies {
            let k = normalizedDomainKey(domain: dc.domain, name: dc.name)
            if keys.insert(k).inserted {
                merged.append(dc)
            }
        }

        if !merged.isEmpty {
            saveCookies(merged, to: rtURL)
        }
        AppPaths.log("\(account.email): reset runtime cookie (preserved device IDs, total=\(merged.count))")
        return merged.count
    }

    static func readLocalStorageJSON(_ email: String) -> String? {
        guard let raw = try? String(contentsOf: AppPaths.localStorageURL(email), encoding: .utf8) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed.isEmpty || trimmed == "{}") ? nil : trimmed
    }

    static func saveLocalStorageJSON(_ email: String, json: String) {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != "{}" else { return }
        try? trimmed.write(to: AppPaths.localStorageURL(email), atomically: true, encoding: .utf8)
    }

    static func savedDeviceId(_ email: String) -> String? {
        guard let raw = readLocalStorageJSON(email),
              let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = obj["hatch:debug:device-id"] as? String,
              !id.isEmpty else { return nil }
        return id
    }
}
