import Foundation
import SwiftUI
import WebKit
import CryptoKit

// MARK: - 隔离弹窗控制器（共享 dataStore 与 window.opener，不刷新主网页）
final class PopupSessionController: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let webView: WKWebView
    let accountLabel: String
    private weak var ownerSession: IsolatedSession?
    private var urlObs: NSKeyValueObservation?
    private var backObs: NSKeyValueObservation?
    private var forwardObs: NSKeyValueObservation?
    private var progressObs: NSKeyValueObservation?
    private var loadingObs: NSKeyValueObservation?
    private var onClose: ((UUID) -> Void)?

    @Published var currentURL: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var progress: Double = 0
    @Published var isLoading: Bool = false

    init(configuration: WKWebViewConfiguration, initialURL: URL?, accountLabel: String,
         ownerSession: IsolatedSession, onClose: @escaping (UUID) -> Void) {
        self.accountLabel = accountLabel
        self.ownerSession = ownerSession
        self.onClose = onClose
        self.currentURL = initialURL?.absoluteString ?? ""
        self.webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()

        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true

        urlObs = webView.observe(\.url, options: [.initial, .new]) { [weak self] w, _ in
            let s = w.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self = self, !s.isEmpty, self.currentURL != s else { return }
                self.currentURL = s
            }
        }
        backObs = webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoBack
            DispatchQueue.main.async { self?.canGoBack = v }
        }
        forwardObs = webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoForward
            DispatchQueue.main.async { self?.canGoForward = v }
        }
        progressObs = webView.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.estimatedProgress
            DispatchQueue.main.async { self?.progress = v }
        }
        loadingObs = webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.isLoading
            DispatchQueue.main.async { self?.isLoading = v }
        }
    }

    func navigate(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap({ URL(string: $0) }),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        currentURL = url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func reload() {
        if webView.url != nil {
            webView.reload()
        } else if !currentURL.isEmpty {
            navigate(currentURL)
        }
    }

    func close() {
        urlObs?.invalidate()
        backObs?.invalidate()
        forwardObs?.invalidate()
        progressObs?.invalidate()
        loadingObs?.invalidate()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        ownerSession?.autoPersistCookiesOnly()
        let cb = onClose
        onClose = nil
        cb?(id)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ownerSession?.autoPersistCookiesOnly()
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        return ownerSession?.openPopup(configuration: configuration, initialURL: navigationAction.request.url)
    }

    func webViewDidClose(_ webView: WKWebView) {
        AppPaths.log("\(accountLabel): popup window.close()")
        DispatchQueue.main.async { self.close() }
    }
}

// MARK: - 单账号隔离会话（iOS 17+ WKWebsiteDataStore(forIdentifier:)）
final class IsolatedSession: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    let email: String
    let accountLabel: String
    let cookieURL: URL?
    let isBlank: Bool
    private let storeID: UUID
    private let dataStore: WKWebsiteDataStore
    private var loginCheckWork: DispatchWorkItem?
    private var urlObs: NSKeyValueObservation?
    private var backObs: NSKeyValueObservation?
    private var forwardObs: NSKeyValueObservation?
    private var progressObs: NSKeyValueObservation?
    private var loadingObs: NSKeyValueObservation?
    private var started = false

    @Published var currentURL: String = ""
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var progress: Double = 0
    @Published var isLoading: Bool = false

    var onLoginChecked: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onOpenPopup: ((PopupSessionController) -> Void)?
    var onClosePopup: ((UUID) -> Void)?

    private(set) lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.allowsInlineMediaPlayback = true

        if !isBlank, let raw = StoreService.readLocalStorageJSON(email) {
            let escaped = raw
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "'", with: "\\'")
                .replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\r", with: "\\r")
            let restore = WKUserScript(
                source: "try{if(location.hostname.indexOf('muse.ai')>=0){var d=JSON.parse('\(escaped)');Object.keys(d).forEach(function(k){localStorage.setItem(k,d[k]);});}}catch(e){}",
                injectionTime: .atDocumentStart,
                forMainFrameOnly: true
            )
            cfg.userContentController.addUserScript(restore)
        }

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true

        urlObs = wv.observe(\.url, options: [.initial, .new]) { [weak self] w, _ in
            let s = w.url?.absoluteString ?? ""
            DispatchQueue.main.async {
                guard let self = self, !s.isEmpty, self.currentURL != s else { return }
                self.currentURL = s
            }
        }
        backObs = wv.observe(\.canGoBack, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoBack
            DispatchQueue.main.async { self?.canGoBack = v }
        }
        forwardObs = wv.observe(\.canGoForward, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.canGoForward
            DispatchQueue.main.async { self?.canGoForward = v }
        }
        progressObs = wv.observe(\.estimatedProgress, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.estimatedProgress
            DispatchQueue.main.async { self?.progress = v }
        }
        loadingObs = wv.observe(\.isLoading, options: [.initial, .new]) { [weak self] w, _ in
            let v = w.isLoading
            DispatchQueue.main.async { self?.isLoading = v }
        }
        return wv
    }()

    static func identifier(for email: String) -> UUID {
        let digest = SHA256.hash(data: Data(("shanghaoqi.webdata." + email).utf8))
        let b = Array(digest.prefix(16))
        return UUID(uuid: (
            b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
            b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
        ))
    }

    static func markPendingClear(_ email: String) {
        try? "1".write(to: AppPaths.pendingClearMarker(email), atomically: true, encoding: .utf8)
    }

    init(email: String, accountLabel: String, cookieURL: URL? = nil, isBlank: Bool = false) {
        self.email = email
        self.accountLabel = accountLabel
        self.cookieURL = cookieURL
        self.isBlank = isBlank
        self.storeID = isBlank ? UUID() : Self.identifier(for: email)
        self.dataStore = WKWebsiteDataStore(forIdentifier: self.storeID)
        super.init()
    }

    func startIfNeeded() {
        guard !started else { return }
        started = true
        if isBlank {
            currentURL = "about:blank"
            webView.load(URLRequest(url: URL(string: "about:blank")!))
            return
        }

        let marker = AppPaths.pendingClearMarker(email)
        if FileManager.default.fileExists(atPath: marker.path) {
            // 仅清除 Cookie 与缓存，保留 WKWebsiteDataTypeLocalStorage（保护 hatch:debug:device-id）
            let types: Set<String> = [
                WKWebsiteDataTypeCookies,
                WKWebsiteDataTypeDiskCache,
                WKWebsiteDataTypeMemoryCache,
                WKWebsiteDataTypeOfflineWebApplicationCache,
                WKWebsiteDataTypeServiceWorkerRegistrations,
                WKWebsiteDataTypeFetchCache
            ]
            dataStore.removeData(ofTypes: types, modifiedSince: .distantPast) { [weak self] in
                try? FileManager.default.removeItem(at: marker)
                guard let self = self else { return }
                AppPaths.log("\(self.email): cleared cookies/cache (localStorage & device-id preserved)")
                self.prepare { self.loadMuse() }
            }
        } else {
            prepare { self.loadMuse() }
        }
    }

    func prepare(completion: @escaping () -> Void) {
        dataStore.httpCookieStore.getAllCookies { [weak self] existing in
            guard let self = self else { return }
            let hasLogin = existing.contains { c in
                (c.name == "hatch_sess" || c.name == "hatch_gw" || c.name == "datr") &&
                    (c.domain.contains("muse.ai") || c.domain.contains("hatch"))
            }
            let fileCookies = StoreService.loadCookies(from: self.cookieURL)

            if hasLogin {
                // 若已有 muse.ai 登录态但缺失 meta.com 的 fs，成对补注全部 meta.com SSO Cookie
                let existingHasMetaFs = existing.contains { c in
                    c.name == "fs" && c.domain.lowercased().contains("meta.com")
                }
                let fileMeta = fileCookies.filter { $0.domain.lowercased().contains("meta.com") }
                let toInject: [CookieItem]
                if !existingHasMetaFs && !fileMeta.isEmpty {
                    toInject = fileMeta
                } else {
                    let existingKeys = Set(existing.map { StoreService.normalizedDomainKey(domain: $0.domain, name: $0.name) })
                    toInject = fileMeta.filter {
                        !existingKeys.contains(StoreService.normalizedDomainKey(domain: $0.domain, name: $0.name))
                    }
                }
                if toInject.isEmpty {
                    AppPaths.log("\(self.email): reuse persisted store (\(existing.count) cookies)")
                    DispatchQueue.main.async { completion() }
                } else {
                    AppPaths.log("\(self.email): supplement \(toInject.count) meta.com cookies")
                    self.inject(toInject, completion: completion)
                }
                return
            }

            if fileCookies.isEmpty {
                AppPaths.log("\(self.email): no initial cookies")
                DispatchQueue.main.async { completion() }
            } else {
                self.inject(fileCookies, completion: completion)
            }
        }
    }

    func inject(_ cookies: [CookieItem], completion: @escaping () -> Void) {
        let store = dataStore.httpCookieStore
        let group = DispatchGroup()
        var injected = 0

        for c in cookies {
            let isHost = c.name.hasPrefix("__Host-")
            let domain = isHost ? c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")) : c.domain
            var props: [HTTPCookiePropertyKey: Any] = [
                .name: c.name,
                .value: c.value,
                .domain: domain,
                .path: isHost ? "/" : c.path,
                .secure: isHost ? true : c.secure
            ]
            if c.httpOnly {
                props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
            }
            if c.expires > 0 {
                props[.expires] = Date(timeIntervalSince1970: c.expires)
            }
            if let ss = c.sameSite?.lowercased() {
                if ss == "lax" {
                    props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteLax
                } else if ss == "strict" {
                    props[.sameSitePolicy] = HTTPCookieStringPolicy.sameSiteStrict
                }
            }
            guard let cookie = HTTPCookie(properties: props) else {
                AppPaths.log("\(email): cookie construct failed \(c.name)")
                continue
            }
            group.enter()
            store.setCookie(cookie) {
                injected += 1
                group.leave()
            }
        }

        group.notify(queue: .main) {
            AppPaths.log("\(self.email): injected \(injected) cookies")
            completion()
        }
    }

    func loadMuse() {
        navigate("https://muse.ai/")
    }

    @discardableResult
    func navigate(_ input: String) -> Bool {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        if !text.contains("://") { text = "https://" + text }
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap({ URL(string: $0) }),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            onError?("无效地址: \(input)")
            return false
        }
        currentURL = url.absoluteString
        AppPaths.log("\(email): navigate \(url.absoluteString)")
        webView.load(URLRequest(url: url))
        return true
    }

    func reload() {
        if webView.url != nil {
            webView.reload()
        } else if !currentURL.isEmpty {
            navigate(currentURL)
        } else if !isBlank {
            loadMuse()
        }
    }

    func goBack() {
        if webView.canGoBack { webView.goBack() }
    }

    func goForward() {
        if webView.canGoForward { webView.goForward() }
    }

    func exportCookies(completion: @escaping ([CookieItem]) -> Void) {
        dataStore.httpCookieStore.getAllCookies { all in
            let now = Date().timeIntervalSince1970
            let list = all.compactMap { c -> CookieItem? in
                let exp = c.expiresDate?.timeIntervalSince1970 ?? -1
                if exp > 0 && exp < now { return nil }
                return CookieItem(
                    name: c.name,
                    value: c.value,
                    domain: c.domain,
                    path: c.path,
                    expires: exp,
                    httpOnly: c.isHTTPOnly,
                    secure: c.isSecure,
                    sameSite: c.sameSitePolicy?.rawValue
                )
            }
            DispatchQueue.main.async { completion(list) }
        }
    }

    func autoPersistCookiesOnly(completion: (() -> Void)? = nil) {
        guard !isBlank, let dest = cookieURL else { completion?(); return }
        exportCookies { [weak self] cookies in
            guard let self = self, !cookies.isEmpty else { completion?(); return }
            let serialized = StoreService.serializeCookies(cookies)
            let old = try? String(contentsOf: dest, encoding: .utf8)
            if old != serialized {
                try? serialized.write(to: dest, atomically: true, encoding: .utf8)
                AppPaths.log("\(self.email): auto-persist cookies=\(cookies.count)")
            }
            completion?()
        }
    }

    func autoPersist(completion: (() -> Void)? = nil) {
        guard !isBlank else { completion?(); return }
        autoPersistCookiesOnly { [weak self] in
            guard let self = self else { completion?(); return }
            let host = self.webView.url?.host?.lowercased() ?? ""
            guard host.contains("muse.ai") else {
                completion?()
                return
            }
            self.webView.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
                if let json = res as? String, !json.isEmpty, json != "{}" {
                    StoreService.saveLocalStorageJSON(self.email, json: json)
                    AppPaths.log("\(self.email): auto-persist localStorage \(json.count) chars")
                }
                completion?()
            }
        }
    }

    @discardableResult
    func openPopup(configuration: WKWebViewConfiguration, initialURL: URL?) -> WKWebView {
        let popup = PopupSessionController(
            configuration: configuration,
            initialURL: initialURL,
            accountLabel: accountLabel,
            ownerSession: self
        ) { [weak self] id in
            self?.onClosePopup?(id)
        }
        AppPaths.log("\(email): open isolated popup \(initialURL?.absoluteString ?? "(blank)")")
        onOpenPopup?(popup)
        return popup.webView
    }

    func stop(persist: Bool = true) {
        loginCheckWork?.cancel()
        loginCheckWork = nil
        if persist && !isBlank {
            autoPersist()
        }
        urlObs?.invalidate()
        backObs?.invalidate()
        forwardObs?.invalidate()
        progressObs?.invalidate()
        loadingObs?.invalidate()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil

        if isBlank {
            let sid = storeID
            WKWebsiteDataStore.remove(forIdentifier: sid) { _ in }
        }
    }

    private func scheduleLoginCheck() {
        loginCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: 1) }
        loginCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func checkLogin(attempt: Int) {
        webView.evaluateJavaScript("!!document.querySelector('textarea')") { [weak self] res, _ in
            guard let self = self else { return }
            let ok = (res as? Bool) ?? false
            if ok || attempt >= 3 {
                AppPaths.log("\(self.email): loginOk=\(ok) attempt=\(attempt)")
                if ok { self.autoPersist() }
                DispatchQueue.main.async { self.onLoginChecked?(ok) }
            } else {
                let work = DispatchWorkItem { [weak self] in self?.checkLogin(attempt: attempt + 1) }
                self.loginCheckWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
            }
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil else { return nil }
        return openPopup(configuration: configuration, initialURL: navigationAction.request.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let u = webView.url?.absoluteString, !u.isEmpty {
            DispatchQueue.main.async { self.currentURL = u }
        }
        if !isBlank {
            autoPersist()
            scheduleLoginCheck()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        AppPaths.log("\(email): didFail \(error.localizedDescription)")
        DispatchQueue.main.async { self.onError?(error.localizedDescription) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let nsErr = error as NSError
        if nsErr.code == NSURLErrorCancelled { return }
        AppPaths.log("\(email): didFailProvisional \(error.localizedDescription)")
        DispatchQueue.main.async { self.onError?(error.localizedDescription) }
    }
}
