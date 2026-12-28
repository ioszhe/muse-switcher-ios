import Foundation
import SwiftUI
import UIKit
import WebKit
import CryptoKit

// MARK: - 下载管理器（支持 WKDownload、Content-Disposition、blob:/data: 分块下载并通过系统分享面板保存到相册/文件）
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) {
        self.target = target
        super.init()
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

final class WebDownloadManager: NSObject, WKDownloadDelegate, WKScriptMessageHandler {
    static let handlerName = "museDownload"

    private final class DownloadTask {
        let download: WKDownload
        let suggestedFilename: String
        var destinationURL: URL?
        weak var emptyPopup: PopupSessionController?
        init(download: WKDownload, suggestedFilename: String, emptyPopup: PopupSessionController? = nil) {
            self.download = download
            self.suggestedFilename = suggestedFilename
            self.emptyPopup = emptyPopup
        }
    }

    private final class StreamedDownload {
        let id: String
        let filename: String
        let mimeType: String
        let tempURL: URL
        var handle: FileHandle?
        init(id: String, filename: String, mimeType: String, tempURL: URL, handle: FileHandle?) {
            self.id = id
            self.filename = filename
            self.mimeType = mimeType
            self.tempURL = tempURL
            self.handle = handle
        }
    }

    static let injectedScript: String = #"""
(function() {
  if (window.__museDownloadHookInstalled) return;
  window.__museDownloadHookInstalled = true;
  var __museLocHref = '';
  try { __museLocHref = String((window.location && window.location.href) || ''); } catch (e) {}
  if (/^(blob:|data:|about:)/i.test(__museLocHref)) return;

  var activeBlobURLs = new Set();
  var origRevokeObjectURL = URL.revokeObjectURL ? URL.revokeObjectURL.bind(URL) : null;
  var pendingRevokes = new Set();

  if (origRevokeObjectURL) {
    URL.revokeObjectURL = function(url) {
      if (typeof url === 'string' && activeBlobURLs.has(url)) {
        pendingRevokes.add(url);
        return;
      }
      return origRevokeObjectURL(url);
    };
  }

  function post(msg) {
    try {
      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.museDownload) {
        window.webkit.messageHandlers.museDownload.postMessage(msg);
        return true;
      }
    } catch (e) {}
    return false;
  }

  function finishBlobUse(url) {
    activeBlobURLs.delete(url);
    if (pendingRevokes.has(url)) {
      pendingRevokes.delete(url);
      if (origRevokeObjectURL) {
        try { origRevokeObjectURL(url); } catch (e) {}
      }
    }
  }

  function readChunkAsBase64(blobSlice) {
    return new Promise(function(resolve, reject) {
      var reader = new FileReader();
      reader.onload = function() {
        var r = String(reader.result || '');
        var idx = r.indexOf(',');
        resolve(idx >= 0 ? r.slice(idx + 1) : r);
      };
      reader.onerror = function() {
        reject(reader.error || new Error('FileReader error'));
      };
      reader.readAsDataURL(blobSlice);
    });
  }

  function guessFilename(rawName, href, mime) {
    var name = (rawName || '').trim();
    if (!name && href && /^https?:/i.test(href)) {
      try {
        var u = new URL(href);
        var seg = u.pathname.split('/').pop() || '';
        if (seg) name = decodeURIComponent(seg);
      } catch (e) {}
    }
    if (!name) {
      if (mime && mime.indexOf('video/webm') === 0) name = 'muse-video.webm';
      else if (mime && mime.indexOf('video/quicktime') === 0) name = 'muse-video.mov';
      else if (mime && mime.indexOf('video/') === 0) name = 'muse-video.mp4';
      else if (mime && mime.indexOf('image/png') === 0) name = 'muse-image.png';
      else if (mime && mime.indexOf('image/jpeg') === 0) name = 'muse-image.jpg';
      else if (mime && mime.indexOf('image/webp') === 0) name = 'muse-image.webp';
      else name = 'download';
    }
    return name;
  }

  function streamUrlToNative(href, filename) {
    var id = 'dl_' + Date.now() + '_' + Math.random().toString(36).slice(2, 10);
    var isBlob = typeof href === 'string' && href.indexOf('blob:') === 0;
    if (isBlob) activeBlobURLs.add(href);

    fetch(href).then(function(resp) {
      if (!resp.ok) throw new Error('HTTP ' + resp.status);
      return resp.blob();
    }).then(async function(blob) {
      var mime = blob.type || '';
      var finalName = guessFilename(filename, href, mime);
      post({ action: 'start', id: id, filename: finalName, mime: mime, size: blob.size });
      var chunkSize = 1024 * 1024;
      for (var offset = 0; offset < blob.size; offset += chunkSize) {
        var b64 = await readChunkAsBase64(blob.slice(offset, offset + chunkSize));
        post({ action: 'chunk', id: id, data: b64 });
      }
      post({ action: 'finish', id: id });
    }).catch(function(err) {
      post({ action: 'error', id: id, message: String(err && err.message ? err.message : err) });
    }).finally(function() {
      if (isBlob) finishBlobUse(href);
    });
  }

  window.__museStreamDownload = streamUrlToNative;

  function maybeHandleAnchor(a) {
    if (!a || !a.href) return false;
    var rawHref = a.getAttribute('href') || a.href;
    if (!rawHref) return false;
    var hasDownload = a.hasAttribute('download');
    var downloadName = hasDownload ? (a.getAttribute('download') || '') : '';

    if (hasDownload && (rawHref.indexOf('blob:') === 0 || rawHref.indexOf('data:') === 0)) {
      streamUrlToNative(rawHref, downloadName);
      return true;
    }

    if (hasDownload && /^https?:/i.test(a.href)) {
      try {
        var u = new URL(a.href, location.href);
        if (u.origin !== location.origin) {
          post({ action: 'url', url: u.href, filename: guessFilename(downloadName, u.href, '') });
          return true;
        }
      } catch (e) {}
    }
    return false;
  }

  var origClick = HTMLAnchorElement.prototype.click;
  HTMLAnchorElement.prototype.click = function() {
    if (maybeHandleAnchor(this)) return;
    return origClick.apply(this, arguments);
  };

  document.addEventListener('click', function(e) {
    if (!e || !e.target || typeof e.target.closest !== 'function') return;
    var a = e.target.closest('a');
    if (!a) return;
    if (maybeHandleAnchor(a)) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, true);

  function extractVideoSrc(video) {
    if (!video) return '';
    if (video.currentSrc) return video.currentSrc;
    if (video.src) return video.src;
    var source = video.querySelector('source[src]');
    return source ? (source.src || source.getAttribute('src') || '') : '';
  }

  window.__museGetContextVideoSrc = function() {
    var videos = document.querySelectorAll('video');
    for (var i = videos.length - 1; i >= 0; i--) {
      var s = extractVideoSrc(videos[i]);
      if (s) return s;
    }
    return '';
  };
})();
"""#

    weak var ownerSession: IsolatedSession?
    private var activeDownloads: [ObjectIdentifier: DownloadTask] = [:]
    private var streamedDownloads: [String: StreamedDownload] = [:]
    private var suggestedFilenameByURL: [String: String] = [:]

    private var downloadCacheDir: URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MuseDownloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init(ownerSession: IsolatedSession) {
        self.ownerSession = ownerSession
        super.init()
    }

    private func emitStatus(_ message: String) {
        let label = ownerSession?.accountLabel ?? "隔离页"
        AppPaths.log("\(label): \(message)")
        DispatchQueue.main.async { [weak self] in
            self?.ownerSession?.onStatus?(message)
        }
    }

    func handleNavigationAction(_ navigationAction: WKNavigationAction,
                                decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func handleNavigationResponse(_ navigationResponse: WKNavigationResponse,
                                  decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let isAttachment: Bool
        if let http = navigationResponse.response as? HTTPURLResponse {
            let disp = (http.value(forHTTPHeaderField: "Content-Disposition") ?? "").lowercased()
            isAttachment = disp.contains("attachment")
        } else {
            isAttachment = false
        }
        if isAttachment || (navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType) {
            decisionHandler(.download)
            return
        }
        decisionHandler(.allow)
    }

    func attach(download: WKDownload, from popup: PopupSessionController? = nil) {
        download.delegate = self
        let urlStr = download.originalRequest?.url?.absoluteString ?? ""
        let hint = suggestedFilenameByURL.removeValue(forKey: urlStr) ?? ""
        let blankPopup = (popup?.webView.url == nil) ? popup : nil
        activeDownloads[ObjectIdentifier(download)] = DownloadTask(
            download: download,
            suggestedFilename: hint,
            emptyPopup: blankPopup
        )
        emitStatus("正在下载: \(hint.isEmpty ? (download.originalRequest?.url?.lastPathComponent ?? "文件") : hint)")
    }

    func startDownload(urlString: String, suggestedFilename: String = "", in webView: WKWebView) {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            emitStatus("未检测到可保存的视频")
            return
        }
        if trimmed.hasPrefix("blob:") || trimmed.hasPrefix("data:") {
            guard let urlJSON = jsonStringLiteral(trimmed),
                  let nameJSON = jsonStringLiteral(suggestedFilename) else { return }
            webView.evaluateJavaScript("window.__museStreamDownload && window.__museStreamDownload(\(urlJSON), \(nameJSON));") { [weak self] _, err in
                if let err = err {
                    self?.emitStatus("下载启动失败: \(err.localizedDescription)")
                }
            }
            return
        }
        guard let url = URL(string: trimmed) else {
            emitStatus("无效下载地址")
            return
        }
        if !suggestedFilename.isEmpty {
            suggestedFilenameByURL[url.absoluteString] = suggestedFilename
        }
        var request = URLRequest(url: url)
        if let referer = webView.url?.absoluteString, !referer.isEmpty {
            request.setValue(referer, forHTTPHeaderField: "Referer")
        }
        webView.startDownload(using: request) { [weak self] download in
            self?.attach(download: download)
        }
    }

    func downloadCurrentVideo(from webView: WKWebView) {
        webView.evaluateJavaScript("window.__museGetContextVideoSrc ? window.__museGetContextVideoSrc() : ''") { [weak self] res, err in
            guard let self = self else { return }
            if let err = err {
                self.emitStatus("获取视频地址失败: \(err.localizedDescription)")
                return
            }
            let src = (res as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if src.isEmpty {
                self.emitStatus("当前页面未检测到可保存的视频")
                return
            }
            self.startDownload(urlString: src, suggestedFilename: "", in: webView)
        }
    }

    private func jsonStringLiteral(_ value: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: [value]),
              let arr = String(data: data, encoding: .utf8) else { return nil }
        return "(\(arr)[0])"
    }

    // MARK: WKScriptMessageHandler
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }

        switch action {
        case "url":
            guard let urlStr = body["url"] as? String else { return }
            let filename = body["filename"] as? String ?? ""
            guard let wv = message.webView ?? ownerSession?.webView else { return }
            startDownload(urlString: urlStr, suggestedFilename: filename, in: wv)

        case "start":
            guard let id = body["id"] as? String else { return }
            let filename = body["filename"] as? String ?? "download"
            let mime = body["mime"] as? String ?? ""
            let safeName = sanitizeFilename(filename, mimeType: mime, url: nil)
            let dest = downloadCacheDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_\(safeName)")
            FileManager.default.createFile(atPath: dest.path, contents: nil)
            let handle = try? FileHandle(forWritingTo: dest)
            streamedDownloads[id] = StreamedDownload(
                id: id, filename: safeName, mimeType: mime, tempURL: dest, handle: handle
            )
            emitStatus("正在读取: \(safeName)")

        case "chunk":
            guard let id = body["id"] as? String,
                  let b64 = body["data"] as? String,
                  let dl = streamedDownloads[id],
                  let data = Data(base64Encoded: b64) else { return }
            dl.handle?.write(data)

        case "finish":
            guard let id = body["id"] as? String,
                  let dl = streamedDownloads.removeValue(forKey: id) else { return }
            try? dl.handle?.close()
            dl.handle = nil
            presentShareSheet(for: dl.tempURL, displayName: dl.filename)

        case "error":
            let id = body["id"] as? String ?? ""
            if let dl = streamedDownloads.removeValue(forKey: id) {
                try? dl.handle?.close()
                try? FileManager.default.removeItem(at: dl.tempURL)
            }
            let errMsg = body["message"] as? String ?? "未知错误"
            emitStatus("下载失败: \(errMsg)")

        default:
            break
        }
    }

    // MARK: WKDownloadDelegate
    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String,
                  completionHandler: @escaping (URL?) -> Void) {
        let task = activeDownloads[ObjectIdentifier(download)]
        let rawName = (task?.suggestedFilename.isEmpty == false) ? task!.suggestedFilename : suggestedFilename
        let finalName = sanitizeFilename(rawName, mimeType: response.mimeType, url: response.url)
        let dest = downloadCacheDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_\(finalName)")
        try? FileManager.default.removeItem(at: dest)
        task?.destinationURL = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let task = activeDownloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        if let p = task.emptyPopup, p.webView.url == nil {
            DispatchQueue.main.async { if p.webView.url == nil { p.close() } }
        }
        guard let url = task.destinationURL else { return }
        presentShareSheet(for: url, displayName: sanitizeFilename(task.suggestedFilename.isEmpty ? url.lastPathComponent : task.suggestedFilename, mimeType: nil, url: url))
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let task = activeDownloads.removeValue(forKey: ObjectIdentifier(download))
        if let p = task?.emptyPopup, p.webView.url == nil {
            DispatchQueue.main.async { if p.webView.url == nil { p.close() } }
        }
        if let u = task?.destinationURL {
            try? FileManager.default.removeItem(at: u)
        }
        emitStatus("下载失败: \(error.localizedDescription)")
    }

    private func presentShareSheet(for fileURL: URL, displayName: String) {
        emitStatus("已就绪，请选择保存位置: \(displayName)")
        DispatchQueue.main.async { [weak self] in
            guard let topVC = Self.topViewController() else {
                self?.emitStatus("无法打开保存面板")
                return
            }
            let activity = UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
            if let pop = activity.popoverPresentationController {
                pop.sourceView = topVC.view
                pop.sourceRect = CGRect(x: topVC.view.bounds.midX, y: topVC.view.bounds.midY, width: 1, height: 1)
                pop.permittedArrowDirections = []
            }
            activity.completionWithItemsHandler = { [weak self] _, completed, _, _ in
                if completed {
                    self?.emitStatus("已保存/分享: \(displayName)")
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
            topVC.present(activity, animated: true)
        }
    }

    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController
            ?? scene?.windows.first?.rootViewController else { return nil }
        var vc = root
        while let presented = vc.presentedViewController {
            vc = presented
        }
        return vc
    }

    private func sanitizeFilename(_ raw: String, mimeType: String?, url: URL?) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let badChars = CharacterSet(charactersIn: "/:\\\0")
        name = name.components(separatedBy: badChars).joined(separator: "_")
        if name.isEmpty || name == "blob" || name == "download" || name == "Unknown" {
            if let last = url?.lastPathComponent, !last.isEmpty, last != "/", last != "blob" {
                name = last.components(separatedBy: badChars).joined(separator: "_")
            } else {
                name = (mimeType?.lowercased().hasPrefix("video/") == true) ? "muse-video" : "download"
            }
        }
        let ext = (name as NSString).pathExtension.lowercased()
        if ext.isEmpty, let mime = mimeType?.lowercased() {
            let mapped: String?
            if mime.hasPrefix("video/mp4") { mapped = "mp4" }
            else if mime.hasPrefix("video/webm") { mapped = "webm" }
            else if mime.hasPrefix("video/quicktime") { mapped = "mov" }
            else if mime.hasPrefix("video/x-m4v") { mapped = "m4v" }
            else if mime.hasPrefix("image/png") { mapped = "png" }
            else if mime.hasPrefix("image/jpeg") { mapped = "jpg" }
            else if mime.hasPrefix("image/webp") { mapped = "webp" }
            else if mime.hasPrefix("image/gif") { mapped = "gif" }
            else if mime.hasPrefix("audio/mpeg") { mapped = "mp3" }
            else if mime.hasPrefix("audio/mp4") { mapped = "m4a" }
            else if mime.hasPrefix("audio/wav") { mapped = "wav" }
            else { mapped = nil }
            if let m = mapped {
                name += ".\(m)"
            }
        }
        return name
    }

    static func isLikelyDirectMediaURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" || scheme == "blob" else { return false }
        let ext = url.pathExtension.lowercased()
        return ["mp4", "mov", "webm", "m4v", "mkv", "avi"].contains(ext)
    }
}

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
    @Published var isVideoDocument: Bool = false

    var controllerHasDirectMedia: Bool {
        isVideoDocument || WebDownloadManager.isLikelyDirectMediaURL(currentURL)
    }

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

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if let dm = ownerSession?.downloadManager {
            dm.handleNavigationAction(navigationAction, decisionHandler: decisionHandler)
        } else {
            decisionHandler(navigationAction.shouldPerformDownload ? .download : .allow)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let isVideo = navigationResponse.response.mimeType?.lowercased().hasPrefix("video/") == true
        if navigationResponse.isForMainFrame {
            DispatchQueue.main.async { self.isVideoDocument = isVideo }
        }
        if let dm = ownerSession?.downloadManager {
            dm.handleNavigationResponse(navigationResponse, decisionHandler: decisionHandler)
        } else {
            decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
        }
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        ownerSession?.downloadManager.attach(download: download, from: self)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        ownerSession?.downloadManager.attach(download: download, from: self)
    }

    func downloadCurrentMedia() {
        guard let dm = ownerSession?.downloadManager else { return }
        if controllerHasDirectMedia {
            dm.startDownload(urlString: currentURL, in: webView)
        } else {
            dm.downloadCurrentVideo(from: webView)
        }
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
    private let initialURL: String?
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
    @Published var isVideoDocument: Bool = false

    var controllerHasDirectMedia: Bool {
        isVideoDocument || WebDownloadManager.isLikelyDirectMediaURL(currentURL)
    }

    var onLoginChecked: ((Bool) -> Void)?
    var onError: ((String) -> Void)?
    var onStatus: ((String) -> Void)?
    var onOpenPopup: ((PopupSessionController) -> Void)?
    var onClosePopup: ((UUID) -> Void)?

    lazy var downloadManager = WebDownloadManager(ownerSession: self)

    private(set) lazy var webView: WKWebView = {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = dataStore
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        cfg.allowsInlineMediaPlayback = true
        cfg.userContentController.addUserScript(WKUserScript(
            source: WebDownloadManager.injectedScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        ))
        cfg.userContentController.add(WeakScriptMessageHandler(downloadManager), name: WebDownloadManager.handlerName)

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

    init(email: String, accountLabel: String, cookieURL: URL? = nil, isBlank: Bool = false, initialURL: String? = nil) {
        self.email = email
        self.accountLabel = accountLabel
        self.cookieURL = cookieURL
        self.isBlank = isBlank
        self.initialURL = initialURL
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
                self.prepare { self.loadInitial() }
            }
        } else {
            prepare { self.loadInitial() }
        }
    }

    private func loadInitial() {
        if let u = initialURL?.trimmingCharacters(in: .whitespacesAndNewlines),
           u.hasPrefix("http://") || u.hasPrefix("https://") {
            if !navigate(u) { loadMuse() }
        } else {
            loadMuse()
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

    func captureLocalStorageIfMuse(completion: @escaping (String?) -> Void) {
        let host = webView.url?.host?.lowercased() ?? ""
        guard host.contains("muse.ai") else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        webView.evaluateJavaScript("JSON.stringify(Object.fromEntries(Object.entries(localStorage)))") { res, _ in
            let valid: String?
            if let json = res as? String, !json.isEmpty, json != "{}" {
                valid = json
            } else {
                valid = nil
            }
            DispatchQueue.main.async { completion(valid) }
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
        webView.configuration.userContentController.removeScriptMessageHandler(forName: WebDownloadManager.handlerName)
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

    func downloadCurrentVideo() {
        downloadManager.downloadCurrentVideo(from: webView)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        downloadManager.handleNavigationAction(navigationAction, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        downloadManager.handleNavigationResponse(navigationResponse, decisionHandler: decisionHandler)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        downloadManager.attach(download: download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        downloadManager.attach(download: download)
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
