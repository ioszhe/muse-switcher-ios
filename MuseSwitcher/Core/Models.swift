import Foundation

struct Account: Identifiable, Codable, Equatable {
    var id: String { email }
    var email: String
    var type: String = "cookie" // "cookie" | "link" | "oauth"
    var secret: String = ""
    var profileId: String = ""
    var lastUsed: TimeInterval = 0
    var updatedAt: TimeInterval = 0
    var name: String? = nil
    var createdBy: String? = nil
    var site: String? = nil
    var homeUrl: String? = nil
    var googleApps: [String]? = nil
    var password: String? = nil
    var clientId: String? = nil
    var refreshToken: String? = nil

    enum CodingKeys: String, CodingKey {
        case email, type, secret, profileId, lastUsed, updatedAt, name, createdBy, site, homeUrl, password
        case googleApps = "apps"
        case clientId = "client_id"
        case refreshToken = "refresh_token"
    }

    init(email: String, type: String = "cookie", secret: String = "", profileId: String = "",
         lastUsed: TimeInterval = 0, updatedAt: TimeInterval = 0, name: String? = nil,
         createdBy: String? = nil, site: String? = nil, homeUrl: String? = nil,
         googleApps: [String]? = nil, password: String? = nil,
         clientId: String? = nil, refreshToken: String? = nil) {
        self.email = email
        self.type = type
        self.secret = secret
        self.profileId = profileId
        self.lastUsed = lastUsed
        self.updatedAt = updatedAt
        self.name = name
        self.createdBy = createdBy
        self.site = site
        self.homeUrl = homeUrl
        self.googleApps = googleApps
        self.password = password
        self.clientId = clientId
        self.refreshToken = refreshToken
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        email = try c.decode(String.self, forKey: .email)
        type = try c.decodeIfPresent(String.self, forKey: .type) ?? "cookie"
        secret = try c.decodeIfPresent(String.self, forKey: .secret) ?? ""
        profileId = try c.decodeIfPresent(String.self, forKey: .profileId) ?? ""
        lastUsed = try c.decodeIfPresent(TimeInterval.self, forKey: .lastUsed) ?? 0
        updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0
        name = try c.decodeIfPresent(String.self, forKey: .name)
        createdBy = try c.decodeIfPresent(String.self, forKey: .createdBy)
        site = try c.decodeIfPresent(String.self, forKey: .site)
        homeUrl = try c.decodeIfPresent(String.self, forKey: .homeUrl)
        googleApps = try c.decodeIfPresent([String].self, forKey: .googleApps)
        password = try c.decodeIfPresent(String.self, forKey: .password)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId)
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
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
    var cookieDomains: [String] = ["muse.ai", "meta.com"]

    enum CodingKeys: String, CodingKey {
        case keepAlive = "KeepAlive"
        case cookieDomains = "CookieDomains"
    }

    init(keepAlive: Int = 2, cookieDomains: [String] = ["muse.ai", "meta.com"]) {
        self.keepAlive = keepAlive
        self.cookieDomains = cookieDomains
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepAlive = try c.decodeIfPresent(Int.self, forKey: .keepAlive) ?? 2
        let ds = try c.decodeIfPresent([String].self, forKey: .cookieDomains) ?? []
        cookieDomains = ds.isEmpty ? ["muse.ai", "meta.com"] : ds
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
    var source: String? = nil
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

    private static let monthMap: [String: Int] = [
        "jan": 1, "january": 1, "feb": 2, "february": 2, "mar": 3, "march": 3,
        "apr": 4, "april": 4, "may": 5, "jun": 6, "june": 6,
        "jul": 7, "july": 7, "aug": 8, "august": 8, "sep": 9, "sept": 9, "september": 9,
        "oct": 10, "october": 10, "nov": 11, "november": 11, "dec": 12, "december": 12,
    ]

    var weeklyResetLabel: String? {
        let raw = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lines = raw.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
        let weeklyLines = lines.filter {
            let l = $0.lowercased()
            return l.contains("weekly") || $0.contains("每周")
        }
        let target: String
        if !weeklyLines.isEmpty {
            target = weeklyLines.joined(separator: " ")
        } else if raw.contains("当前用量") || raw.contains("当前已用") {
            return nil
        } else {
            target = raw
        }
        let enPattern = #"resets?(?:\s+on)?\s+(Jan(?:uary)?|Feb(?:ruary)?|Mar(?:ch)?|Apr(?:il)?|May|Jun(?:e)?|Jul(?:y)?|Aug(?:ust)?|Sep(?:t(?:ember)?)?|Oct(?:ober)?|Nov(?:ember)?|Dec(?:ember)?)\s+(\d{1,2})\b"#
        if let regex = try? NSRegularExpression(pattern: enPattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)),
           let mr = Range(match.range(at: 1), in: target),
           let dr = Range(match.range(at: 2), in: target),
           let m = Self.monthMap[target[mr].lowercased()],
           let d = Int(target[dr]), (1...31).contains(d) {
            return "\(m)月\(d)日"
        }
        let zhPattern = #"(\d{1,2})月(\d{1,2})日"#
        if let regex = try? NSRegularExpression(pattern: zhPattern),
           let match = regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)),
           let mr = Range(match.range(at: 1), in: target),
           let dr = Range(match.range(at: 2), in: target),
           let m = Int(target[mr]), (1...12).contains(m),
           let d = Int(target[dr]), (1...31).contains(d) {
            return "\(m)月\(d)日"
        }
        return nil
    }

    var listDisplayText: String {
        var base = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !base.isEmpty, let reset = weeklyResetLabel, !base.contains(reset) {
            base = "\(base)(\(reset))"
        }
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
