import Foundation
import CryptoKit
import Security
import UIKit
import zlib

// MARK: - WebDAV 配置（仅本地保存，不随同步包上传）
struct WebDavConfig: Codable, Equatable {
    var url: String = ""
    var username: String = ""
    var password: String = ""
    var remotePath: String = "MuseSwitcher/accounts.musesync"
    var syncPassword: String = ""
    var deviceName: String = UIDevice.current.name
    var lastSyncAt: Int64 = 0

    static var defaultDeviceName: String {
        let n = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? "iPhone" : n
    }

    var effectiveDeviceName: String {
        let n = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty ? Self.defaultDeviceName : n
    }

    enum CodingKeys: String, CodingKey {
        case url, username, password, remotePath, syncPassword, deviceName, lastSyncAt
    }

    init(url: String = "", username: String = "", password: String = "",
         remotePath: String = "MuseSwitcher/accounts.musesync", syncPassword: String = "",
         deviceName: String = "", lastSyncAt: Int64 = 0) {
        self.url = url
        self.username = username
        self.password = password
        self.remotePath = remotePath
        self.syncPassword = syncPassword
        self.deviceName = deviceName.isEmpty ? Self.defaultDeviceName : deviceName
        self.lastSyncAt = lastSyncAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
        password = try c.decodeIfPresent(String.self, forKey: .password) ?? ""
        remotePath = try c.decodeIfPresent(String.self, forKey: .remotePath) ?? "MuseSwitcher/accounts.musesync"
        syncPassword = try c.decodeIfPresent(String.self, forKey: .syncPassword) ?? ""
        let dn = try c.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        deviceName = dn.isEmpty ? Self.defaultDeviceName : dn
        lastSyncAt = try c.decodeIfPresent(Int64.self, forKey: .lastSyncAt) ?? 0
    }

    static var fileURL: URL {
        AppPaths.dataDir.appendingPathComponent("webdav.json")
    }

    static func load() -> WebDavConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let cfg = try? JSONDecoder().decode(WebDavConfig.self, from: data) else {
            return WebDavConfig()
        }
        return cfg
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        try data.write(to: Self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    var isReady: Bool {
        !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !remotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        syncPassword.count >= 4
    }

    func normalizedBaseURL() -> URL? {
        var raw = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        if !raw.contains("://") { raw = "https://" + raw }
        if !raw.hasSuffix("/") { raw += "/" }
        return URL(string: raw)
    }

    func pathSegments() -> [String] {
        let cleaned = remotePath
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        return cleaned.split(separator: "/").map { String($0) }.filter { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    func targetURL() -> URL? {
        guard let base = normalizedBaseURL() else { return nil }
        let segs = pathSegments()
        guard !segs.isEmpty else { return nil }
        var u = base
        for s in segs {
            u = u.appendingPathComponent(s, isDirectory: false)
        }
        return u
    }

    func parentDirURLs() -> [URL] {
        guard let base = normalizedBaseURL() else { return [] }
        let segs = pathSegments()
        guard segs.count > 1 else { return [] }
        var u = base
        var dirs: [URL] = []
        for s in segs.dropLast() {
            u = u.appendingPathComponent(s, isDirectory: true)
            dirs.append(u)
        }
        return dirs
    }
}

// MARK: - 跨端加密信封（与 Mac / Android / Windows 字节级一致）
enum MuseSyncCryptoError: LocalizedError {
    case emptyPassword
    case badFormat
    case decryptFailed
    case compressFailed

    var errorDescription: String? {
        switch self {
        case .emptyPassword: return "请先设置至少 4 位的同步加密密码"
        case .badFormat: return "远端文件不是有效的 .musesync 同步包"
        case .decryptFailed: return "解密失败：同步加密密码不正确或文件已损坏"
        case .compressFailed: return "数据压缩/解压失败"
        }
    }
}

enum MuseSyncCrypto {
    static let magic = Data([0x4D, 0x53, 0x59, 0x4E, 0x43, 0x30, 0x31, 0x00]) // "MSYNC01\0"
    static let saltLen = 16
    static let nonceLen = 12
    static let tagLen = 16
    static let iterations = 100_000

    static func deriveKey(password: String, salt: Data) -> SymmetricKey {
        let hmacKey = SymmetricKey(data: Data(password.utf8))
        var blockInput = Data(salt)
        blockInput.append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        var u = Data(HMAC<SHA256>.authenticationCode(for: blockInput, using: hmacKey))
        var t = u
        for _ in 1..<iterations {
            u = Data(HMAC<SHA256>.authenticationCode(for: u, using: hmacKey))
            for i in 0..<32 { t[i] ^= u[i] }
        }
        return SymmetricKey(data: t)
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    static func gzip(_ input: Data) throws -> Data {
        var stream = z_stream()
        let rc = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY,
                               ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw MuseSyncCryptoError.compressFailed }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        let ok: Bool = input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            repeat {
                let status: Int32 = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_STREAM_ERROR { return false }
            } while stream.avail_out == 0
            return true
        }
        guard ok else { throw MuseSyncCryptoError.compressFailed }
        return output
    }

    static func gunzip(_ input: Data) throws -> Data {
        guard !input.isEmpty else { throw MuseSyncCryptoError.compressFailed }
        var stream = z_stream()
        let rc = inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard rc == Z_OK else { throw MuseSyncCryptoError.compressFailed }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 32_768
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        let ok: Bool = input.withUnsafeBytes { inBuf in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inBuf.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count)
            var status: Int32 = Z_OK
            repeat {
                status = buffer.withUnsafeMutableBytes { outBuf in
                    stream.next_out = outBuf.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 { output.append(buffer, count: produced) }
                if status == Z_NEED_DICT || status == Z_DATA_ERROR || status == Z_MEM_ERROR || status == Z_STREAM_ERROR {
                    return false
                }
            } while status != Z_STREAM_END && (stream.avail_out == 0 || stream.avail_in > 0)
            return status == Z_STREAM_END
        }
        guard ok else { throw MuseSyncCryptoError.compressFailed }
        return output
    }

    static func encrypt(jsonData: Data, password: String) throws -> Data {
        guard password.count >= 4 else { throw MuseSyncCryptoError.emptyPassword }
        let compressed = try gzip(jsonData)
        let salt = randomBytes(saltLen)
        let nonceBytes = randomBytes(nonceLen)
        let key = deriveKey(password: password, salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let sealed = try AES.GCM.seal(compressed, using: key, nonce: nonce, authenticating: magic)

        var out = Data()
        out.append(magic)
        out.append(salt)
        out.append(nonceBytes)
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    static func decrypt(blob: Data, password: String) throws -> Data {
        guard password.count >= 4 else { throw MuseSyncCryptoError.emptyPassword }
        let minLen = magic.count + saltLen + nonceLen + tagLen
        guard blob.count > minLen, blob.prefix(magic.count) == magic else {
            throw MuseSyncCryptoError.badFormat
        }
        var idx = magic.count
        let salt = blob.subdata(in: idx..<(idx + saltLen))
        idx += saltLen
        let nonceBytes = blob.subdata(in: idx..<(idx + nonceLen))
        idx += nonceLen
        let cipherAndTag = blob.subdata(in: idx..<blob.count)
        let ciphertext = cipherAndTag.prefix(cipherAndTag.count - tagLen)
        let tag = cipherAndTag.suffix(tagLen)

        let key = deriveKey(password: password, salt: salt)
        let nonce = try AES.GCM.Nonce(data: nonceBytes)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag)
        do {
            let compressed = try AES.GCM.open(box, using: key, authenticating: magic)
            return try gunzip(compressed)
        } catch let e as MuseSyncCryptoError {
            throw e
        } catch {
            throw MuseSyncCryptoError.decryptFailed
        }
    }
}

// MARK: - WebDAV 同步与合并服务
struct SyncMergeResult {
    let accounts: [Account]
    let config: AppConfig
    let quotas: [String: QuotaInfo]
    let added: Int
    let updated: Int
    let removed: Int
    let skipped: Int
    let orderChanged: Bool
    let changedEmails: [String]
    let lastSyncAt: Int64

    var summary: String {
        "新增 \(added) · 更新 \(updated) · 删除 \(removed) · 无变化 \(skipped)\(orderChanged ? " · 顺序已更新" : "")"
    }
}

enum WebDavError: LocalizedError {
    case invalidURL
    case missingRemoteFile
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "WebDAV 地址或远程路径无效"
        case .missingRemoteFile: return "远端尚无同步文件（请先在一台设备上点「推送合并」）"
        case .httpStatus(let code, let action):
            if code == 401 { return "HTTP 401：用户名或应用密码错误（坚果云需使用「应用密码」）" }
            if code == 403 { return "HTTP 403：没有访问权限" }
            if code == 404 { return "HTTP 404：路径不存在" }
            if code == 409 { return "HTTP 409：远端目录冲突，请检查 WebDAV 地址" }
            return "HTTP \(code)：\(action)失败"
        }
    }
}

enum WebDavSyncService {
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 25
        cfg.timeoutIntervalForResource = 60
        return URLSession(configuration: cfg)
    }()

    private static func applyAuth(_ req: inout URLRequest, cfg: WebDavConfig) {
        let user = cfg.username.trimmingCharacters(in: .whitespacesAndNewlines)
        if !user.isEmpty || !cfg.password.isEmpty {
            let encoded = Data("\(user):\(cfg.password)".utf8).base64EncodedString()
            req.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }
        req.setValue("MuseSwitcher-iOS/2.0", forHTTPHeaderField: "User-Agent")
    }

    static func testConnection(cfg: WebDavConfig) async throws -> String {
        guard let base = cfg.normalizedBaseURL() else { throw WebDavError.invalidURL }
        var req = URLRequest(url: base)
        req.httpMethod = "PROPFIND"
        req.setValue("0", forHTTPHeaderField: "Depth")
        applyAuth(&req, cfg: cfg)
        let (_, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw WebDavError.httpStatus(code, "连接检查") }
        return "连接成功（HTTP \(code)）"
    }

    static func download(cfg: WebDavConfig) async throws -> Data? {
        guard let target = cfg.targetURL() else { throw WebDavError.invalidURL }
        var req = URLRequest(url: target)
        req.httpMethod = "GET"
        req.cachePolicy = .reloadIgnoringLocalCacheData
        applyAuth(&req, cfg: cfg)
        let (data, resp) = try await session.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { return nil }
        guard (200...299).contains(code) else { throw WebDavError.httpStatus(code, "下载") }
        return data
    }

    static func upload(cfg: WebDavConfig, data: Data) async throws {
        guard let target = cfg.targetURL() else { throw WebDavError.invalidURL }
        for dir in cfg.parentDirURLs() {
            var mkReq = URLRequest(url: dir)
            mkReq.httpMethod = "MKCOL"
            applyAuth(&mkReq, cfg: cfg)
            let (_, mkResp) = try await session.data(for: mkReq)
            let mkCode = (mkResp as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...399).contains(mkCode) || mkCode == 405 || mkCode == 409 else {
                throw WebDavError.httpStatus(mkCode, "创建目录")
            }
        }
        var putReq = URLRequest(url: target)
        putReq.httpMethod = "PUT"
        putReq.httpBody = data
        putReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        applyAuth(&putReq, cfg: cfg)
        let (_, resp) = try await session.data(for: putReq)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(code) else { throw WebDavError.httpStatus(code, "上传") }
    }

    private static func fileMTime(_ url: URL?) -> Int64 {
        guard let url = url,
              let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
              let d = attr[.modificationDate] as? Date else { return 0 }
        return Int64(d.timeIntervalSince1970)
    }

    private static func setFileMTime(_ url: URL, ts: Int64) {
        guard ts > 0 else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(ts))], ofItemAtPath: url.path)
    }

    static func buildManifest(accounts: [Account], config: AppConfig, quotas: [String: QuotaInfo], deviceName: String = "", bumpOrder: Bool = false) throws -> Data {
        let now = Int64(Date().timeIntervalSince1970)
        let effDevice = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? WebDavConfig.defaultDeviceName : deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        var meta = StoreService.loadSyncMeta()
        if bumpOrder || meta.orderUpdatedAt <= 0 {
            meta.orderUpdatedAt = max(now, meta.orderUpdatedAt + 1)
            StoreService.saveSyncMeta(deleted: meta.deleted, lastSyncAt: meta.lastSyncAt, orderUpdatedAt: meta.orderUpdatedAt)
        }

        var entries: [[String: Any]] = []
        var order: [String] = []
        for a in accounts where a.type != "blank" {
            let site = (a.site?.isEmpty == false) ? a.site! : "muse"
            order.append(a.email)
            var item: [String: Any] = [
                "email": a.email,
                "type": a.type,
                "profileId": a.profileId,
                "lastUsed": Int64(a.lastUsed),
                "updatedAt": Int64(a.updatedAt > 0 ? a.updatedAt : a.lastUsed),
                "site": site,
            ]
            if let n = a.name, !n.isEmpty { item["name"] = n }
            if let cb = a.createdBy, !cb.isEmpty { item["createdBy"] = cb }
            if let hu = a.homeUrl, !hu.isEmpty { item["homeUrl"] = hu }
            if site == "google" { item["googleApps"] = a.googleApps ?? [] }
            if let pw = a.password, !pw.isEmpty { item["password"] = pw }
            if let cid = a.clientId, !cid.isEmpty { item["client_id"] = cid }
            if let rt = a.refreshToken, !rt.isEmpty { item["refresh_token"] = rt }

            if a.type == "cookie" {
                let rtURL = AppPaths.runtimeCookieURL(a.email)
                let best = FileManager.default.fileExists(atPath: rtURL.path) ? rtURL : AppPaths.resolveSourceCookieURL(for: a)
                let cookies = StoreService.loadCookies(from: best, filterExpired: false)
                item["cookies"] = cookies.map { c -> [String: Any] in
                    var d: [String: Any] = [
                        "name": c.name,
                        "value": c.value,
                        "domain": c.domain,
                        "path": c.path,
                        "expires": c.expires,
                        "httpOnly": c.httpOnly,
                        "secure": c.secure,
                    ]
                    if let ss = c.sameSite, !ss.isEmpty { d["sameSite"] = ss }
                    return d
                }
                item["cookieUpdatedAt"] = fileMTime(best)
                if site == "muse", let lsRaw = StoreService.readLocalStorageJSON(a.email),
                   let lsData = lsRaw.data(using: .utf8),
                   let lsObj = try? JSONSerialization.jsonObject(with: lsData) as? [String: Any] {
                    item["localStorage"] = lsObj
                }
            } else if a.type == "link" && !a.secret.isEmpty && !a.secret.hasPrefix("/") {
                item["secretInline"] = a.secret
            }

            if let q = quotas[a.email], q.ts > 0 {
                var qd: [String: Any] = [
                    "ok": q.ok,
                    "plan": q.plan,
                    "text": q.text,
                    "detail": q.detail,
                    "extra": q.extra,
                    "status": q.status,
                    "ts": Int64(q.ts),
                ]
                if let p = q.percent { qd["percent"] = p } else { qd["percent"] = NSNull() }
                if let s = q.source, !s.isEmpty { qd["source"] = s }
                item["quota"] = qd
            }
            entries.append(item)
        }

        let manifest: [String: Any] = [
            "version": 1,
            "exportedAt": now,
            "device": "ios",
            "deviceName": effDevice,
            "config": [
                "KeepAlive": config.keepAlive,
                "CookieDomains": config.cookieDomains,
            ],
            "accounts": entries,
            "order": order,
            "orderUpdatedAt": meta.orderUpdatedAt,
            "deleted": meta.deleted,
        ]
        return try JSONSerialization.data(withJSONObject: manifest, options: [])
    }

    static func mergeManifest(
        remoteData: Data,
        localAccounts: [Account],
        localConfig: AppConfig,
        localQuotas: [String: QuotaInfo],
        applyRemoteOrderIfUntracked: Bool = false
    ) throws -> SyncMergeResult {
        guard let remote = try JSONSerialization.jsonObject(with: remoteData) as? [String: Any],
              let remoteArr = remote["accounts"] as? [[String: Any]] else {
            throw MuseSyncCryptoError.badFormat
        }
        let now = Int64(Date().timeIntervalSince1970)
        var meta = StoreService.loadSyncMeta()
        var localDeleted = meta.deleted
        var remoteDeleted: [String: Int64] = [:]
        if let rawDel = remote["deleted"] as? [String: Any] {
            for (k, v) in rawDel {
                if let n = v as? NSNumber {
                    let ts = n.int64Value
                    if ts > 0 {
                        remoteDeleted[k] = ts
                        if ts > (localDeleted[k] ?? 0) { localDeleted[k] = ts }
                    }
                }
            }
        }

        var quotas = localQuotas
        var changedEmails: [String] = []
        var added = 0, updated = 0, removed = 0, skipped = 0

        // 1. 应用远端删除记录
        var merged: [Account] = []
        for a in localAccounts {
            let delTs = remoteDeleted[a.email] ?? 0
            let best: URL? = a.type == "cookie"
                ? (FileManager.default.fileExists(atPath: AppPaths.runtimeCookieURL(a.email).path) ? AppPaths.runtimeCookieURL(a.email) : AppPaths.resolveSourceCookieURL(for: a))
                : nil
            let localTs = max(Int64(a.updatedAt), max(Int64(a.lastUsed), fileMTime(best)))
            if delTs > 0 && delTs > localTs {
                quotas.removeValue(forKey: a.email)
                AppPaths.removeAccountData(a.email)
                changedEmails.append(a.email)
                removed += 1
                continue
            }
            merged.append(a)
        }
        var byIndex: [String: Int] = Dictionary(uniqueKeysWithValues: merged.enumerated().map { ($0.element.email, $0.offset) })

        // 2. 合并远端账号
        for r in remoteArr {
            let em = (r["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rType = (r["type"] as? String ?? "cookie").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !em.isEmpty, rType != "blank" else { continue }

            let rUpdated = (r["updatedAt"] as? NSNumber)?.int64Value ?? (r["lastUsed"] as? NSNumber)?.int64Value ?? 0
            let rLastUsed = (r["lastUsed"] as? NSNumber)?.int64Value ?? 0
            let rCookieTs = (r["cookieUpdatedAt"] as? NSNumber)?.int64Value ?? 0
            let lDelTs = localDeleted[em] ?? 0
            if lDelTs > 0 && lDelTs > max(rUpdated, max(rLastUsed, rCookieTs)) {
                skipped += 1
                continue
            }

            let rSite = (r["site"] as? String ?? "muse").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let normSite = rSite.isEmpty ? "muse" : rSite
            let rHome = (r["homeUrl"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rApps = (r["googleApps"] as? [String])?.map { $0.lowercased() }
            let rCookies = parseCookies(r["cookies"] as? [[String: Any]])
            let rLs = r["localStorage"] as? [String: Any]
            let rQuota = parseQuota(r["quota"] as? [String: Any])

            if let idx = byIndex[em] {
                var cur = merged[idx]
                var changed = false
                let lUpdated = max(Int64(cur.updatedAt), Int64(cur.lastUsed))
                let remoteMetaNewer = rUpdated > lUpdated

                if Double(rLastUsed) > cur.lastUsed {
                    cur.lastUsed = Double(rLastUsed)
                    changed = true
                }
                if remoteMetaNewer {
                    let rn = (r["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    cur.name = rn.isEmpty ? nil : rn
                    cur.site = normSite
                    cur.homeUrl = rHome.isEmpty ? nil : rHome
                    cur.googleApps = normSite == "google" ? rApps : nil
                    if let pid = r["profileId"] as? String, !pid.isEmpty { cur.profileId = pid }
                    if let pw = r["password"] as? String, !pw.isEmpty { cur.password = pw }
                    if let cid = r["client_id"] as? String, !cid.isEmpty { cur.clientId = cid }
                    if let rt = r["refresh_token"] as? String, !rt.isEmpty { cur.refreshToken = rt }
                    cur.updatedAt = Double(rUpdated)
                    changed = true
                } else {
                    if (cur.name ?? "").isEmpty, let rn = r["name"] as? String, !rn.isEmpty { cur.name = rn; changed = true }
                    if (cur.site ?? "").isEmpty { cur.site = normSite; changed = true }
                    if (cur.homeUrl ?? "").isEmpty, !rHome.isEmpty { cur.homeUrl = rHome; changed = true }
                }
                if (cur.createdBy ?? "").isEmpty, let cb = r["createdBy"] as? String, !cb.isEmpty {
                    cur.createdBy = cb
                    changed = true
                }

                if rType == "cookie" && !rCookies.isEmpty {
                    let rtURL = AppPaths.runtimeCookieURL(em)
                    let best = FileManager.default.fileExists(atPath: rtURL.path) ? rtURL : AppPaths.resolveSourceCookieURL(for: cur)
                    let lCookieTs = fileMTime(best)
                    let lCookies = StoreService.loadCookies(from: best, filterExpired: false)
                    if lCookies.isEmpty || rCookieTs > lCookieTs + 2 {
                        let impURL = AppPaths.importedCookieURL(em)
                        StoreService.saveCookies(rCookies, to: impURL)
                        StoreService.saveCookies(rCookies, to: rtURL)
                        setFileMTime(impURL, ts: rCookieTs)
                        setFileMTime(rtURL, ts: rCookieTs)
                        cur.secret = impURL.path
                        changed = true
                    }
                }

                if normSite == "muse", let ls = rLs, !ls.isEmpty {
                    var mergedLs: [String: Any] = [:]
                    if let curRaw = StoreService.readLocalStorageJSON(em),
                       let d = curRaw.data(using: .utf8),
                       let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                        mergedLs = obj
                    }
                    var lsChanged = false
                    for (k, v) in ls {
                        if mergedLs[k] == nil || (remoteMetaNewer && "\(mergedLs[k]!)" != "\(v)") {
                            mergedLs[k] = v
                            lsChanged = true
                        }
                    }
                    if lsChanged, let d = try? JSONSerialization.data(withJSONObject: mergedLs, options: [.prettyPrinted]),
                       let str = String(data: d, encoding: .utf8) {
                        StoreService.saveLocalStorageJSON(em, json: str)
                        changed = true
                    }
                }

                if let rq = rQuota, rq.ts > (quotas[em]?.ts ?? 0) {
                    quotas[em] = rq
                    changed = true
                }

                merged[idx] = cur
                if changed {
                    changedEmails.append(em)
                    updated += 1
                } else {
                    skipped += 1
                }
            } else {
                var newSecret = ""
                if rType == "cookie" {
                    let impURL = AppPaths.importedCookieURL(em)
                    let rtURL = AppPaths.runtimeCookieURL(em)
                    StoreService.saveCookies(rCookies, to: impURL)
                    StoreService.saveCookies(rCookies, to: rtURL)
                    setFileMTime(impURL, ts: rCookieTs)
                    setFileMTime(rtURL, ts: rCookieTs)
                    newSecret = impURL.path
                    if normSite == "muse", let ls = rLs, !ls.isEmpty,
                       let d = try? JSONSerialization.data(withJSONObject: ls, options: [.prettyPrinted]),
                       let str = String(data: d, encoding: .utf8) {
                        StoreService.saveLocalStorageJSON(em, json: str)
                    }
                } else if rType == "link" {
                    newSecret = (r["secretInline"] as? String) ?? (r["secret"] as? String) ?? ""
                }
                let rn = (r["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let newAcc = Account(
                    email: em,
                    type: rType,
                    secret: newSecret,
                    profileId: r["profileId"] as? String ?? "",
                    lastUsed: Double(rLastUsed),
                    updatedAt: Double(rUpdated > 0 ? rUpdated : now),
                    name: rn.isEmpty ? nil : rn,
                    createdBy: (r["createdBy"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                    site: normSite,
                    homeUrl: rHome.isEmpty ? nil : rHome,
                    googleApps: normSite == "google" ? rApps : nil,
                    password: (r["password"] as? String)?.isEmpty == false ? (r["password"] as? String) : nil,
                    clientId: (r["client_id"] as? String)?.isEmpty == false ? (r["client_id"] as? String) : nil,
                    refreshToken: (r["refresh_token"] as? String)?.isEmpty == false ? (r["refresh_token"] as? String) : nil
                )
                byIndex[em] = merged.count
                merged.append(newAcc)
                if localDeleted[em] != nil && max(rUpdated, max(rLastUsed, rCookieTs)) >= lDelTs {
                    localDeleted.removeValue(forKey: em)
                }
                if let rq = rQuota, rq.ts > 0 { quotas[em] = rq }
                changedEmails.append(em)
                added += 1
            }
        }

        // 3. 合并账号顺序
        var orderChanged = false
        let rOrder: [String]
        if let rawOrder = remote["order"] as? [String], !rawOrder.isEmpty {
            rOrder = rawOrder.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        } else {
            rOrder = remoteArr.compactMap { r in
                let em = (r["email"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return (!em.isEmpty && (r["type"] as? String ?? "cookie") != "blank") ? em : nil
            }
        }
        let rOrderTs = (remote["orderUpdatedAt"] as? NSNumber)?.int64Value ?? 0
        var newOrderTs = meta.orderUpdatedAt
        let shouldApplyOrder = !rOrder.isEmpty && (rOrderTs > meta.orderUpdatedAt || (applyRemoteOrderIfUntracked && rOrderTs == 0 && meta.orderUpdatedAt == 0))
        if shouldApplyOrder {
            let before = merged.map { $0.email }
            let rank = Dictionary(uniqueKeysWithValues: rOrder.enumerated().map { ($0.element, $0.offset) })
            let nonBlank = merged.filter { $0.type != "blank" }
            let blanks = merged.filter { $0.type == "blank" }
            let pos = Dictionary(uniqueKeysWithValues: nonBlank.enumerated().map { ($0.element.email, $0.offset) })
            let sorted = nonBlank.sorted { a, b in
                let ra = rank[a.email], rb = rank[b.email]
                if let ra = ra, let rb = rb { return ra < rb }
                if ra != nil { return true }
                if rb != nil { return false }
                return (pos[a.email] ?? 0) < (pos[b.email] ?? 0)
            }
            merged = sorted + blanks
            if merged.map({ $0.email }) != before { orderChanged = true }
            if rOrderTs > newOrderTs { newOrderTs = rOrderTs }
        }

        // 4. 合并 CookieDomains
        var domains = localConfig.cookieDomains
        if let rCfg = remote["config"] as? [String: Any], let rDomains = rCfg["CookieDomains"] as? [String] {
            for d in rDomains {
                let t = d.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && !domains.contains(t) { domains.append(t) }
            }
        }
        let mergedConfig = AppConfig(keepAlive: localConfig.keepAlive, cookieDomains: domains.isEmpty ? ["muse.ai", "meta.com"] : domains)

        StoreService.saveAccounts(merged)
        StoreService.saveConfig(mergedConfig)
        QuotaService.saveCached(quotas)
        StoreService.saveSyncMeta(deleted: localDeleted, lastSyncAt: now, orderUpdatedAt: newOrderTs)

        return SyncMergeResult(
            accounts: merged,
            config: mergedConfig,
            quotas: quotas,
            added: added,
            updated: updated,
            removed: removed,
            skipped: skipped,
            orderChanged: orderChanged,
            changedEmails: changedEmails,
            lastSyncAt: now
        )
    }

    private static func parseCookies(_ arr: [[String: Any]]?) -> [CookieItem] {
        guard let arr = arr else { return [] }
        return arr.compactMap { o in
            let name = (o["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return nil }
            let exp = (o["expires"] as? NSNumber)?.doubleValue ?? (o["expirationDate"] as? NSNumber)?.doubleValue ?? -1
            let domain = (o["domain"] as? String ?? "muse.ai").trimmingCharacters(in: .whitespacesAndNewlines)
            let path = (o["path"] as? String ?? "/").trimmingCharacters(in: .whitespacesAndNewlines)
            let ss = (o["sameSite"] as? String).flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
            return CookieItem(
                name: name,
                value: o["value"] as? String ?? "",
                domain: domain.isEmpty ? "muse.ai" : domain,
                path: path.isEmpty ? "/" : path,
                expires: exp,
                httpOnly: o["httpOnly"] as? Bool ?? false,
                secure: o["secure"] as? Bool ?? false,
                sameSite: ss
            )
        }
    }

    private static func parseQuota(_ o: [String: Any]?) -> QuotaInfo? {
        guard let o = o else { return nil }
        let ts = (o["ts"] as? NSNumber)?.doubleValue ?? 0
        guard ts > 0 else { return nil }
        return QuotaInfo(
            ok: o["ok"] as? Bool ?? true,
            plan: o["plan"] as? String ?? "",
            text: o["text"] as? String ?? "",
            percent: (o["percent"] as? NSNumber)?.intValue,
            detail: o["detail"] as? String ?? "",
            extra: o["extra"] as? String ?? "",
            status: o["status"] as? String ?? "",
            source: o["source"] as? String,
            ts: ts
        )
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
