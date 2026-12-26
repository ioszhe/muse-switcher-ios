import Foundation

/// Muse 订阅额度查询：通过 Next.js Server Action 读取额度（仅发送 muse.ai 域名 Cookie），缓存到 quotas.json。
enum QuotaService {
    private static let baseURL = "https://muse.ai"
    private static let defaultActionId = "40c985ea28ddf1a46e03882544f090568fddef8571"

    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieStorage = nil
        cfg.httpShouldSetCookies = false
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 20
        return URLSession(configuration: cfg)
    }()

    static func loadCached() -> [String: QuotaInfo] {
        guard let data = try? Data(contentsOf: AppPaths.quotasFile),
              let map = try? JSONDecoder().decode([String: QuotaInfo].self, from: data) else {
            return [:]
        }
        return map
    }

    static func saveCached(_ quotas: [String: QuotaInfo]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(quotas) {
            try? data.write(to: AppPaths.quotasFile, options: .atomic)
        }
    }

    private static func loadActionId() -> String {
        guard let raw = try? String(contentsOf: AppPaths.actionCacheFile, encoding: .utf8) else {
            return defaultActionId
        }
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.range(of: "^[0-9a-f]{32,64}$", options: .regularExpression) != nil {
            return v
        }
        return defaultActionId
    }

    private static func saveActionId(_ aid: String) {
        try? aid.write(to: AppPaths.actionCacheFile, atomically: true, encoding: .utf8)
    }

    private static func buildRequest(method: String, url: URL, cookie: String, accept: String,
                                     body: String? = nil, nextAction: String? = nil) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(baseURL, forHTTPHeaderField: "Origin")
        req.setValue("\(baseURL)/", forHTTPHeaderField: "Referer")
        req.setValue(accept, forHTTPHeaderField: "Accept")
        req.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")
        req.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if !cookie.isEmpty {
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        if let na = nextAction, !na.isEmpty {
            req.setValue(na, forHTTPHeaderField: "Next-Action")
        }
        if let body = body {
            req.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = body.data(using: .utf8)
        }
        return req
    }

    private static func send(_ req: URLRequest) async -> (Int, String) {
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let text = String(data: data, encoding: .utf8) ?? ""
            return (code, text)
        } catch {
            return (-1, error.localizedDescription)
        }
    }

    private static func discoverActionId(cookie: String) async -> String? {
        guard let url = URL(string: "\(baseURL)/") else { return nil }
        let (st, html) = await send(buildRequest(method: "GET", url: url, cookie: cookie, accept: "text/html"))
        guard st == 200 else { return nil }

        guard let scriptRegex = try? NSRegularExpression(pattern: "<script[^>]+src=\"([^\"]+\\.js)\"", options: [.caseInsensitive]),
              let actionRegex = try? NSRegularExpression(pattern: "createServerReference\\(\"([0-9a-f]{32,64})\"[^)]*?\"fetchSubscriptionAction\"") else {
            return nil
        }

        let nsHtml = html as NSString
        var seen = Set<String>()
        var scriptPaths: [String] = []
        for m in scriptRegex.matches(in: html, range: NSRange(location: 0, length: nsHtml.length)) {
            let sp = nsHtml.substring(with: m.range(at: 1))
            if seen.insert(sp).inserted {
                scriptPaths.append(sp)
            }
            if scriptPaths.count >= 120 { break }
        }

        for sp in scriptPaths {
            let full = sp.hasPrefix("/") ? "\(baseURL)\(sp)" : sp
            guard let jsURL = URL(string: full) else { continue }
            let (jsSt, js) = await send(buildRequest(method: "GET", url: jsURL, cookie: cookie, accept: "*/*"))
            guard jsSt == 200 else { continue }
            let nsJs = js as NSString
            if let hit = actionRegex.firstMatch(in: js, range: NSRange(location: 0, length: nsJs.length)) {
                let aid = nsJs.substring(with: hit.range(at: 1))
                saveActionId(aid)
                return aid
            }
        }
        return nil
    }

    private static func extractSubscription(_ body: String) -> QuotaInfo? {
        for rawLine in body.components(separatedBy: "\n") {
            var s = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = s.range(of: "^\\d+:", options: .regularExpression) {
                s.removeSubrange(r)
            }
            guard s.hasPrefix("{"),
                  let data = s.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let sub = obj["subscription"] as? [String: Any],
                  let usage = sub["usage"] as? [String: Any] else { continue }
            return formatResult(sub: sub, usage: usage)
        }
        return nil
    }

    private static func formatResult(sub: [String: Any], usage: [String: Any]) -> QuotaInfo {
        let state = (usage["state"] as? String) ?? ""
        let status = (usage["quotaStatus"] as? String) ?? ""
        let tierName = ((sub["tier"] as? [String: Any])?["name"] as? String) ?? ""
        let rowLabel = (sub["usageRowLabel"] as? String) ?? ""
        let plan = rowLabel.isEmpty ? (tierName.isEmpty ? "订阅额度" : tierName) : rowLabel
        let valueLabel = (sub["usageRowValueLabel"] as? String) ?? ""

        var text: String
        var percent: Int? = nil

        if state == "UNLIMITED" {
            text = "无限额度"
        } else if let pctRaw = (usage["percentUsed"] as? NSNumber)?.doubleValue {
            let pct = min(max(Int(pctRaw.rounded()), 0), 100)
            text = valueLabel.isEmpty ? "\(pct)% used" : valueLabel
            percent = max(0, 100 - pct)
        } else if status == "DEPLETED" {
            text = valueLabel.isEmpty ? "已用尽" : valueLabel
            percent = 0
        } else {
            text = valueLabel.isEmpty ? "额度充足" : valueLabel
        }

        return QuotaInfo(
            ok: true,
            plan: plan,
            text: text,
            percent: percent,
            detail: (sub["statusSubtitle"] as? String) ?? "",
            extra: (sub["topupRowValueLabel"] as? String) ?? "",
            status: status.isEmpty ? state : status,
            ts: Date().timeIntervalSince1970,
            error: nil
        )
    }

    static func fetchQuota(cookieURL: URL?) async -> QuotaInfo {
        guard let url = cookieURL, FileManager.default.fileExists(atPath: url.path) else {
            return QuotaInfo(ok: false, error: "无 cookie 文件")
        }
        let cookies = StoreService.loadCookies(from: url)
        guard !cookies.isEmpty else {
            return QuotaInfo(ok: false, error: "无有效 cookie")
        }
        let museCookies = cookies.filter {
            $0.domain.isEmpty || $0.domain.lowercased().contains("muse.ai")
        }
        guard !museCookies.isEmpty else {
            return QuotaInfo(ok: false, error: "无有效 muse.ai cookie")
        }

        let cookieHeader = museCookies.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        var aid = loadActionId()
        var lastStatus = -1
        guard let postURL = URL(string: "\(baseURL)/") else {
            return QuotaInfo(ok: false, error: "URL 错误")
        }

        for attempt in 0..<3 {
            let req = buildRequest(
                method: "POST",
                url: postURL,
                cookie: cookieHeader,
                accept: "text/x-component",
                body: "[{\"includeAgreement\":true}]",
                nextAction: aid
            )
            let (st, body) = await send(req)
            lastStatus = st
            if st == 200 {
                return extractSubscription(body) ?? QuotaInfo(ok: false, error: "额度响应解析失败")
            }
            if st == 401 || st == 403 {
                return QuotaInfo(ok: false, error: "登录态已失效")
            }
            if st == 409 && attempt == 0 {
                if let fresh = await discoverActionId(cookie: cookieHeader), fresh != aid {
                    aid = fresh
                } else {
                    aid = defaultActionId
                }
                continue
            }
            try? await Task.sleep(nanoseconds: 400_000_000)
        }

        return QuotaInfo(ok: false, error: "额度请求失败 (HTTP \(lastStatus))")
    }

    static func refreshAll(accounts: [Account]) async -> (quotas: [String: QuotaInfo], updated: Int, failed: Int) {
        var cached = loadCached()
        let targets = accounts.filter { $0.type == "cookie" }.map { acc in
            (acc.email, AppPaths.ensureRuntimeCookie(for: acc))
        }

        var updated = 0
        var failed = 0

        await withTaskGroup(of: (String, QuotaInfo).self) { group in
            for (email, fileURL) in targets {
                group.addTask {
                    let info = await fetchQuota(cookieURL: fileURL)
                    return (email, info)
                }
            }
            for await (email, info) in group {
                if info.ok {
                    cached[email] = info
                    updated += 1
                } else {
                    failed += 1
                }
            }
        }

        saveCached(cached)
        return (cached, updated, failed)
    }
}
