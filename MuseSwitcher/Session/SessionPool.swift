import Foundation
import WebKit

final class SessionPool: ObservableObject {
    @Published private(set) var sessions: [String: IsolatedSession] = [:]
    @Published var loginStatus: [String: Bool] = [:]
    @Published var popupStack: [PopupSessionController] = []
    @Published var statusMessage: String = "就绪"

    private var lruOrder: [String] = []
    private var blankSeq = 0

    var keepAlive: Int = 2 {
        didSet {
            keepAlive = min(max(keepAlive, 1), 10)
            evictIfNeeded()
        }
    }

    var activeCount: Int { sessions.count }

    func hasSession(_ key: String) -> Bool {
        sessions[key] != nil
    }

    func session(for key: String) -> IsolatedSession? {
        sessions[key]
    }

    @discardableResult
    func openAccount(_ account: Account, initialURL: String? = nil) -> IsolatedSession {
        if let existing = sessions[account.email] {
            touch(account.email)
            return existing
        }
        evictIfNeeded(reserveSlot: true)
        let rtURL = AppPaths.ensureRuntimeCookie(for: account)
        let s = IsolatedSession(email: account.email, accountLabel: account.displayName, cookieURL: rtURL, isBlank: false, initialURL: initialURL)
        wireCallbacks(s, key: account.email)
        sessions[account.email] = s
        touch(account.email)
        s.startIfNeeded()
        return s
    }

    @discardableResult
    func openBlank() -> IsolatedSession {
        blankSeq += 1
        let key = "__blank_\(blankSeq)"
        let label = "空白隔离页 #\(blankSeq)"
        evictIfNeeded(reserveSlot: true)
        let s = IsolatedSession(email: key, accountLabel: label, cookieURL: nil, isBlank: true)
        wireCallbacks(s, key: key)
        sessions[key] = s
        touch(key)
        s.startIfNeeded()
        return s
    }

    func closeSession(_ key: String, persist: Bool = true) {
        guard let s = sessions.removeValue(forKey: key) else { return }
        lruOrder.removeAll { $0 == key }
        s.stop(persist: persist)
    }

    func resetAccount(_ account: Account) {
        // 先关闭不回写，防止把旧 Cookie 写回 runtime_cookies
        closeSession(account.email, persist: false)
        loginStatus.removeValue(forKey: account.email)
        StoreService.resetRuntimeCookiePreservingDeviceIds(for: account)
        IsolatedSession.markPendingClear(account.email)
        statusMessage = "\(account.displayName) 已标记清空重登（设备 ID 已保留）"
    }

    func deleteAccountData(_ email: String) {
        closeSession(email, persist: false)
        loginStatus.removeValue(forKey: email)
        let sid = IsolatedSession.identifier(for: email)
        WKWebsiteDataStore.remove(forIdentifier: sid) { _ in }
        AppPaths.removeAccountData(email)
    }

    func persistAll() {
        for s in sessions.values where !s.isBlank {
            s.autoPersistCookiesOnly()
        }
    }

    func closeTopPopup() {
        guard let top = popupStack.popLast() else { return }
        top.close()
    }

    private func wireCallbacks(_ s: IsolatedSession, key: String) {
        s.onLoginChecked = { [weak self] ok in
            self?.loginStatus[key] = ok
        }
        s.onError = { [weak self] msg in
            self?.statusMessage = msg
        }
        s.onStatus = { [weak self] msg in
            self?.statusMessage = msg
        }
        s.onOpenPopup = { [weak self] popup in
            DispatchQueue.main.async {
                self?.popupStack.append(popup)
            }
        }
        s.onClosePopup = { [weak self] pid in
            DispatchQueue.main.async {
                self?.popupStack.removeAll { $0.id == pid }
            }
        }
    }

    private func touch(_ key: String) {
        lruOrder.removeAll { $0 == key }
        lruOrder.append(key)
    }

    private func evictIfNeeded(reserveSlot: Bool = false) {
        let target = reserveSlot ? max(0, keepAlive - 1) : keepAlive
        while sessions.count > target, !lruOrder.isEmpty {
            let oldest = lruOrder.removeFirst()
            sessions.removeValue(forKey: oldest)?.stop(persist: true)
        }
    }
}
