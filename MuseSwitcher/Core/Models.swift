import Foundation

struct Account: Identifiable, Codable, Equatable {
    var id: String { email }
    var email: String
    var type: String = "cookie" // "cookie" | "link" | "oauth"
    var secret: String = ""
    var profileId: String = ""
    var lastUsed: TimeInterval = 0
    var name: String? = nil
    var password: String? = nil
    var clientId: String? = nil
    var refreshToken: String? = nil

    enum CodingKeys: String, CodingKey {
        case email, type, secret, profileId, lastUsed, name, password
        case clientId = "client_id"
        case refreshToken = "refresh_token"
    }

    var displayName: String {
        if let n = name, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return n
        }
        return email
    }
}

struct AppConfig: Codable {
    var keepAlive: Int = 2

    enum CodingKeys: String, CodingKey {
        case keepAlive = "KeepAlive"
    }
}

struct QuotaInfo: Codable, Equatable {
    var ok: Bool = false
    var plan: String = ""
    var text: String = ""
    var percent: Int? = nil
    var detail: String = ""
    var extra: String = ""
    var status: String = ""
    var ts: TimeInterval = 0
    var error: String? = nil

    var remainingTokensLabel: String? {
        let raw = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if let regex = try? NSRegularExpression(pattern: "\\(([\\d.,]+\\s*[KMBT]?)\\s*tokens?\\s*left\\)", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(match.range(at: 1), in: raw) {
            let num = raw[r].replacingOccurrences(of: " ", with: "")
            return "剩\(num) tokens"
        }
        if let regex = try? NSRegularExpression(pattern: "\\(([^)]*left[^)]*)\\)", options: [.caseInsensitive]),
           let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           let r = Range(match.range(at: 1), in: raw) {
            let inner = String(raw[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { return inner }
        }
        return nil
    }

    var listDisplayText: String {
        let base = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let rem = remainingTokensLabel {
            return base.isEmpty ? rem : "\(base) · \(rem)"
        }
        return base
    }
}

struct CookieItem: Codable, Equatable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Double
    var httpOnly: Bool
    var secure: Bool
    var sameSite: String?

    init(name: String, value: String, domain: String = "muse.ai", path: String = "/",
         expires: Double = -1, httpOnly: Bool = false, secure: Bool = false, sameSite: String? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expires = expires
        self.httpOnly = httpOnly
        self.secure = secure
        self.sameSite = sameSite
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
        let rawDomain = try c.decodeIfPresent(String.self, forKey: .domain) ?? "muse.ai"
        domain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "muse.ai" : rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPath = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
        path = rawPath.isEmpty ? "/" : rawPath
        if let exp = try c.decodeIfPresent(Double.self, forKey: .expires) {
            expires = exp
        } else if let expDate = try c.decodeIfPresent(Double.self, forKey: .expirationDate) {
            expires = expDate
        } else {
            expires = -1
        }
        httpOnly = try c.decodeIfPresent(Bool.self, forKey: .httpOnly) ?? false
        secure = try c.decodeIfPresent(Bool.self, forKey: .secure) ?? false
        sameSite = try c.decodeIfPresent(String.self, forKey: .sameSite)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(name, forKey: .name)
        try c.encode(value, forKey: .value)
        try c.encode(domain, forKey: .domain)
        try c.encode(path, forKey: .path)
        try c.encode(expires, forKey: .expires)
        try c.encode(httpOnly, forKey: .httpOnly)
        try c.encode(secure, forKey: .secure)
        try c.encodeIfPresent(sameSite, forKey: .sameSite)
    }

    enum CodingKeys: String, CodingKey {
        case name, value, domain, path, expires, expirationDate, httpOnly, secure, sameSite
    }
}
