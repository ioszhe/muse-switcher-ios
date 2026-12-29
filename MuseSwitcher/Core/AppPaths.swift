import Foundation
import CryptoKit

enum AppPaths {
    static var dataDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("MuseSwitcherData", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var accountsFile: URL { dataDir.appendingPathComponent("accounts.json") }
    static var configFile: URL { dataDir.appendingPathComponent("config.json") }
    static var quotasFile: URL { dataDir.appendingPathComponent("quotas.json") }
    static var syncMetaFile: URL { dataDir.appendingPathComponent("sync_meta.json") }
    static var actionCacheFile: URL { dataDir.appendingPathComponent("quota_action.txt") }
    static var logFile: URL { dataDir.appendingPathComponent("webview.log") }

    static var runtimeCookiesDir: URL { ensureDir(dataDir.appendingPathComponent("runtime_cookies", isDirectory: true)) }
    static var importedCookiesDir: URL { ensureDir(dataDir.appendingPathComponent("imported_cookies", isDirectory: true)) }
    static var webDataRootDir: URL { ensureDir(dataDir.appendingPathComponent("webdata", isDirectory: true)) }
    static var markersDir: URL { ensureDir(dataDir.appendingPathComponent("markers", isDirectory: true)) }

    private static let logQueue = DispatchQueue(label: "ai.muse.switcher.log")

    @discardableResult
    static func ensureDir(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func safeKey(_ email: String) -> String {
        let lower = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleaned = lower.map { ch in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_")) ? String(ch) : "_"
        }.joined()
        let digest = SHA256.hash(data: Data(lower.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
        let prefix = cleaned.isEmpty ? "acct" : String(cleaned.prefix(48))
        return "\(prefix)_\(digest)"
    }

    static func runtimeCookieURL(_ email: String) -> URL {
        runtimeCookiesDir.appendingPathComponent("\(safeKey(email)).json")
    }

    static func importedCookieURL(_ email: String) -> URL {
        importedCookiesDir.appendingPathComponent("\(safeKey(email)).json")
    }

    static func webDataDir(_ email: String) -> URL {
        ensureDir(webDataRootDir.appendingPathComponent(safeKey(email), isDirectory: true))
    }

    static func localStorageURL(_ email: String) -> URL {
        webDataDir(email).appendingPathComponent("localStorage.json")
    }

    static func pendingClearMarker(_ email: String) -> URL {
        markersDir.appendingPathComponent("\(safeKey(email)).pending_clear")
    }

    static func resolveSourceCookieURL(for account: Account) -> URL? {
        if !account.secret.isEmpty {
            let u = URL(fileURLWithPath: account.secret)
            if FileManager.default.fileExists(atPath: u.path) { return u }
        }
        let imp = importedCookieURL(account.email)
        return FileManager.default.fileExists(atPath: imp.path) ? imp : nil
    }

    @discardableResult
    static func ensureRuntimeCookie(for account: Account) -> URL? {
        let rt = runtimeCookieURL(account.email)
        if FileManager.default.fileExists(atPath: rt.path) { return rt }
        guard let src = resolveSourceCookieURL(for: account) else { return nil }
        try? FileManager.default.copyItem(at: src, to: rt)
        return FileManager.default.fileExists(atPath: rt.path) ? rt : nil
    }

    static func removeAccountData(_ email: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: runtimeCookieURL(email))
        try? fm.removeItem(at: importedCookieURL(email))
        try? fm.removeItem(at: pendingClearMarker(email))
        try? fm.removeItem(at: webDataDir(email))
    }

    static func log(_ message: String) {
        let ts = logFormatter.string(from: Date())
        let line = "[\(ts)] \(message)\n"
        logQueue.async {
            let url = logFile
            if let attr = try? FileManager.default.attributesOfItem(atPath: url.path),
               let size = attr[.size] as? Int, size > 512 * 1024,
               let content = try? String(contentsOf: url, encoding: .utf8) {
                let tail = content.components(separatedBy: "\n").suffix(400).joined(separator: "\n") + "\n"
                try? tail.write(to: url, atomically: true, encoding: .utf8)
            }
            if FileManager.default.fileExists(atPath: url.path),
               let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                if let data = line.data(using: .utf8) { handle.write(data) }
                try? handle.close()
            } else {
                try? line.write(to: url, atomically: true, encoding: .utf8)
            }
        }
    }

    static func readRecentLogs(maxLines: Int = 200) -> String {
        guard let content = try? String(contentsOf: logFile, encoding: .utf8) else { return "暂无日志" }
        let tail = content.components(separatedBy: "\n").suffix(maxLines).joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? "暂无日志" : tail
    }

    static func clearLogs() {
        try? "".write(to: logFile, atomically: true, encoding: .utf8)
    }

    private static let logFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm:ss"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
