import Foundation
import SwiftUI
import WebKit
import Combine

public struct HistoryEntry: Identifiable, Codable, Equatable {
    public let id: UUID
    public let url: String
    public let title: String
    public let date: Date

    public init(id: UUID = UUID(), url: String, title: String, date: Date = Date()) {
        self.id = id
        self.url = url
        self.title = title
        self.date = date
    }
}

struct NativeBrowserRules: Codable {
    var enabled = true
    var runEverywhere = true
    var lists = [RuleList(name: "Development sites", kind: .allow), RuleList(name: "Excluded sites", kind: .block)]
}

enum BrowserSearchEngine: String, CaseIterable, Identifiable {
    case google = "Google", duckDuckGo = "DuckDuckGo", bing = "Bing", brave = "Brave"
    var id: String { rawValue }
    func searchURL(_ query: String) -> URL? {
        let endpoint: String
        switch self {
        case .google: endpoint = "https://www.google.com/search"
        case .duckDuckGo: endpoint = "https://duckduckgo.com/"
        case .bing: endpoint = "https://www.bing.com/search"
        case .brave: endpoint = "https://search.brave.com/search"
        }
        var parts = URLComponents(string: endpoint)
        parts?.queryItems = [URLQueryItem(name: "q", value: query)]
        return parts?.url
    }
}

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply {
    let id: UUID
    let webView: WKWebView
    weak var owner: BrowserController?
    @Published var title = "New tab"
    @Published var address = ""
    @Published var progress = 0.0
    @Published var canBack = false
    @Published var canForward = false
    @Published var discoveredMedia: [PageMedia] = []
    @Published var mediaDiagnostics: [String: String] = [:]
    var lastVisited = Date()
    var openedAt = Date()
    @Published private(set) var faviconURL: URL?

    static func origin(for url: URL) -> String? {
        guard let scheme = url.scheme, ["http", "https"].contains(scheme),
              let host = url.host else { return nil }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
    @Published private(set) var preview: UIImage?
    private var takingPreview = false
    private var historyPreviews: [String: UIImage] = [:]
    private var historyPreviewOrder: [String] = []
    @Published private(set) var contentProcessTerminated = false
    private var disposed = false
    private var observers: [NSKeyValueObservation] = []

    func historyPreview(for url: URL?) -> UIImage? {
        guard let url else { return nil }
        return historyPreviews[url.absoluteString]
    }

    private static let previewIO = DispatchQueue(label: "DevTools.TabPreviewIO")

    private var previewFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BrowserTabPreviews", isDirectory: true)
            .appendingPathComponent(id.uuidString).appendingPathExtension("jpg")
    }

    func restorePreview() {
        let file = previewFile
        Self.previewIO.async { [weak self] in
            guard let data = try? Data(contentsOf: file) else { return }
            DispatchQueue.main.async {
                guard let self, !self.disposed, self.preview == nil else { return }
                self.preview = UIImage(data: data)
            }
        }
    }

    func removeSavedPreview() {
        let file = previewFile
        Self.previewIO.async { try? FileManager.default.removeItem(at: file) }
    }

    func capturePreview() {
        guard !disposed, !contentProcessTerminated, !takingPreview, webView.window != nil,
              webView.bounds.width > 0, webView.bounds.height > 0,
              let url = webView.url, ["https", "http"].contains(url.scheme ?? "") else { return }
        takingPreview = true
        let configuration = WKSnapshotConfiguration()
        configuration.rect = webView.bounds
        configuration.snapshotWidth = 480
        configuration.afterScreenUpdates = false
        webView.takeSnapshot(with: configuration) { [weak self] image, _ in
            guard let self else { return }
            self.takingPreview = false
            guard !self.disposed, self.webView.url == url, let image else { return }
            let size = CGSize(width: 480, height: min(1200, 480 * image.size.height / max(1, image.size.width)))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let snapshot = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            self.preview = snapshot
            let file = self.previewFile
            Self.previewIO.async {
                guard let data = snapshot.jpegData(compressionQuality: 0.65) else { return }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: file, options: [.atomic, .completeFileProtection])
            }
            do {
                let key = url.absoluteString
                self.historyPreviews[key] = snapshot
                self.historyPreviewOrder.removeAll { $0 == key }
                self.historyPreviewOrder.append(key)
                if self.historyPreviewOrder.count > 4 {
                    let oldest = self.historyPreviewOrder.removeFirst()
                    self.historyPreviews.removeValue(forKey: oldest)
                }
            }
        }
    }

    init(owner: BrowserController, configuration: WKWebViewConfiguration, id: UUID = UUID()) {
        self.id = id
        self.owner = owner
        // Popup configurations inherit the opener's controller and its message handlers.
        // Keep the supplied configuration for window.opener, but own this tab's bridge.
        configuration.userContentController = WKUserContentController()
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        if #available(iOS 16.4, *) { webView.isInspectable = true }
        configuration.userContentController.addScriptMessageHandler(self, contentWorld: .world(name: "DevToolsBridge"), name: "dtMedia")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        // BrowserPage owns edge history gestures so their preview and commit stay in sync.
        webView.allowsBackForwardNavigationGestures = false
        observers = [
            webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canBack = view.canGoBack }
            },
            webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] view, _ in
                Task { @MainActor in self?.canForward = view.canGoForward }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    self?.title = view.title ?? "New tab"
                }
            },
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    self?.address = view.url?.absoluteString ?? ""
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                Task { @MainActor in
                    self?.progress = view.estimatedProgress
                    self?.canBack = view.canGoBack
                    self?.canForward = view.canGoForward
                }
            }
        ]
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
#if DEVTOOLS_INTERNAL_FEATURES
        if let body = message.body as? [String: Any], body["type"] as? String == "media-diagnostics",
           ["http", "https"].contains(message.frameInfo.securityOrigin.protocol), let summary = body["summary"] as? String {
            mediaDiagnostics[message.frameInfo.securityOrigin.host] = String(summary.prefix(2000))
            replyHandler(true, nil)
            return
        }
        if let body = message.body as? [String: Any], body["type"] as? String == "media-discovery" {
            guard ["http", "https"].contains(message.frameInfo.securityOrigin.protocol),
                  let text = body["url"] as? String, text.utf8.count <= 8192,
                  let resource = URL(string: text), ["http", "https"].contains(resource.scheme ?? ""),
                  resource.user == nil, resource.password == nil,
                  let page = message.frameInfo.request.url ?? webView.url else { replyHandler(nil, "Invalid media discovery"); return }
            let source = PageMedia(url: text, page: page.absoluteString, tabID: id,
                title: String((body["title"] as? String ?? title).prefix(160)), hls: body["hls"] as? Bool ?? false, mime: "video/unknown", durationHint: body["duration"] as? Double)
            if let index = discoveredMedia.firstIndex(where: { $0.discoveryKey == source.discoveryKey }) {
                if discoveredMedia[index] != source { discoveredMedia[index] = source }
            } else if discoveredMedia.count < 200 { discoveredMedia.append(source) }
            webView.evaluateJavaScript("globalThis.__DTMedia?.add(\(PluginLibrary.json(text)),true,\(source.hls),'video/unknown')")
            replyHandler(true, nil)
            return
        }
        guard message.frameInfo.isMainFrame, let url = webView.url,
              ["http", "https"].contains(url.scheme ?? ""),
              let body = message.body as? [String: Any], let type = body["type"] as? String else {
            replyHandler(nil, "Untrusted media request.")
            return
        }
        if type == "console-tour-complete" {
            do {
                try SharedStore.shared.update { $0.consoleTourCompleted = true }
                replyHandler(true, nil)
            } catch { replyHandler(nil, error.localizedDescription) }
            return
        }
        if type == "download-button-position-get" {
            replyHandler(UserDefaults.standard.dictionary(forKey: "download-button-position-v1") ?? [:], nil)
            return
        }
        if type == "download-button-position-save" {
            guard let x = body["x"] as? Double, let y = body["y"] as? Double,
                  x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
                replyHandler(nil, "Invalid download button position.")
                return
            }
            UserDefaults.standard.set(["x": x, "y": y], forKey: "download-button-position-v1")
            replyHandler(true, nil)
            return
        }
        do {
            if type == "media-unavailable" {
                owner?.notice = String((body["reason"] as? String ?? "No supported media source is available.").prefix(300))
            } else if type.hasPrefix("blob-") {
                try owner?.media.blobMessage(body, tabID: id)
            } else if type == "leave" {
                owner?.media.leave(tabID: id, reason: "Page route changed")
            } else if let resource = body["url"] as? String, resource.utf8.count <= 4096 {
                if type == "stop" || type == "unload" {
                    if type == "stop", let transfer = owner?.media.transfers.first(where: { $0.source.tabID == id && $0.source.url == resource && !$0.finished }) {
                        owner?.media.stop(transfer)
                    } else {
                        owner?.media.leave(tabID: id, url: resource, reason: "Video source unloaded")
                    }
                } else if type == "save" {
                    guard resource.hasPrefix("blob:") || BrowserController.normalizedURL(resource) != nil else {
                        throw MediaFailure.invalid("Unsupported media resource URL.")
                    }
                    owner?.media.pending = PageMedia(url: resource, page: url.absoluteString, tabID: id,
                                                     title: String((body["title"] as? String ?? title).prefix(160)),
                                                     hls: body["hls"] as? Bool ?? false, mime: String((body["mime"] as? String ?? "").prefix(120)))
                } else if type == "share" {
                    owner?.notice = "Media URL: \(resource)"
                }
            }
            replyHandler(true, nil)
        } catch {
            replyHandler(nil, error.localizedDescription)
        }
#else
        if let body = message.body as? [String: Any], body["type"] as? String == "console-tour-complete",
           message.frameInfo.isMainFrame, let url = webView.url, ["https", "http"].contains(url.scheme ?? "") {
            do {
                try SharedStore.shared.update { $0.consoleTourCompleted = true }
                replyHandler(true, nil)
            } catch { replyHandler(nil, error.localizedDescription) }
        } else { replyHandler(nil, "Unsupported request.") }
#endif
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if url.scheme == "devtools" {
            owner?.handle(url)
            decisionHandler(.cancel)
            return
        }
        // Cross-origin HTTP(S) redirects and login callbacks stay in the browser.
        guard let scheme = url.scheme?.lowercased(), ["http", "https", "ws", "wss", "file", "javascript"].contains(scheme)
            || url.absoluteString == "about:blank" else {
            decisionHandler(.cancel)
            return
        }
        if navigationAction.targetFrame?.isMainFrame == true, let previous = webView.url,
           previous.absoluteString != url.absoluteString {
            Task {
                await owner?.prepareToLeave(self, reason: "Navigated to another page")
                decisionHandler(.allow)
            }
        } else {
            decisionHandler(.allow)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        contentProcessTerminated = false
        faviconURL = nil
        discoveredMedia = []
        mediaDiagnostics = [:]
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let page = webView.url {
            webView.evaluateJavaScript("""
                Array.from(document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]'))
                    .map(link => link.href).find(href => new URL(href).origin === location.origin) || null
                """) { [weak self] result, _ in
                    guard let self, self.webView.url == page,
                          let raw = result as? String, let icon = URL(string: raw),
                          ["http", "https"].contains(icon.scheme ?? "") else { return }
                    self.faviconURL = icon
                    self.owner?.siteIcons[Self.origin(for: page) ?? ""] = icon
                }
        }
        webView.scrollView.refreshControl?.endRefreshing()
        capturePreview()
        owner?.persistTabs()
        guard let owner = owner, let url = webView.url else {
            return
        }
        owner.setPageScrollingUnlocked(owner.pageScrollingUnlocked, tab: self)
        let title = self.title
        // Append history entry if not duplicate consecutive for this tab and url
        if let lastEntry = owner.history.last, lastEntry.url == url.absoluteString, lastEntry.title == title {
            // do nothing, avoid duplicate consecutive entries
        } else {
            let entry = HistoryEntry(
                url: url.absoluteString,
                title: title,
                date: Date()
            )
            owner.history.append(entry)
            owner.persistHistory()
        }
        owner.persistTabs()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        webView.scrollView.refreshControl?.endRefreshing()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        webView.scrollView.refreshControl?.endRefreshing()
    }

    func reloadAfterTermination() {
        guard !disposed else { return }
        contentProcessTerminated = false
        webView.reload()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard !disposed else { return }
        progress = 0
        webView.scrollView.refreshControl?.endRefreshing()
#if DEVTOOLS_INTERNAL_FEATURES
        owner?.media.leave(tabID: id, reason: "Web content process ended")
        owner?.forceCloseBlobs(tabID: id, reason: "Web content process ended")
#endif
        // Blank tabs display a native start page and have nothing to recover.
        contentProcessTerminated = webView.url.map { ["http", "https"].contains($0.scheme ?? "") } ?? false
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard navigationAction.targetFrame == nil, (owner?.tabs.count ?? 12) < 12 else {
            return nil
        }
        return owner?.newTab(configuration: configuration)?.webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        owner?.close(self)
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        owner?.filePicker = BrowserFilePicker(completion: completionHandler, multiple: parameters.allowsMultipleSelection)
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        // WebKit presents site consent, then iOS applies camera/microphone permissions.
        decisionHandler(origin.protocol == "https" && frame.isMainFrame ? .prompt : .deny)
    }

    func dispose() {
        disposed = true
        preview = nil
        observers = []
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "dtMedia", contentWorld: .world(name: "DevToolsBridge"))
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }
}

struct BrowserFilePicker: Identifiable {
    let id = UUID()
    let completion: ([URL]?) -> Void
    let multiple: Bool
}

#if DEVTOOLS_INTERNAL_FEATURES
struct BrowserPlayback: Identifiable {
    let id = UUID()
    let url: URL
    let tabID: UUID
}

#endif
@MainActor
final class BrowserController: ObservableObject {
    @Published var tabs: [BrowserTab] = []
    @Published var selected: UUID? {
        willSet { if newValue != selected { current?.capturePreview() } }
        didSet { if oldValue != selected { current?.lastVisited = Date() } }
    }
    @Published var searchEngine = BrowserSearchEngine(rawValue: UserDefaults.standard.string(forKey: "browser-search-engine") ?? "") ?? .google {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: "browser-search-engine") }
    }
    @Published var notice: String?
    @Published var filePicker: BrowserFilePicker?
    #if DEVTOOLS_INTERNAL_FEATURES
    @Published var playback: BrowserPlayback?
    #endif
    @Published var bufferCaptureEnabled = false { didSet { refreshTools() } }
    @Published var passiveMediaMode = ReleaseFeatures.experimentalTools { didSet { refreshTools() } }
    @Published var rules: NativeBrowserRules {
        didSet {
            if let data = try? JSONEncoder().encode(rules) {
                UserDefaults.standard.set(data, forKey: "native-browser-rules-v2")
            }
            if plugins.rows.contains(where: { $0.enabled }) { reloadPageTools() }
            else { refreshTools() }
        }
    }
    @Published var history: [HistoryEntry] = [] {
        didSet {
            persistHistory()
        }
    }
    @Published private(set) var bookmarks = (try? JSONDecoder().decode(
        [HistoryEntry].self, from: UserDefaults.standard.data(forKey: "browser-bookmarks-v1") ?? Data()
    )) ?? []
    @Published private(set) var readingList = (try? JSONDecoder().decode(
        [HistoryEntry].self, from: UserDefaults.standard.data(forKey: "browser-reading-list-v1") ?? Data()
    )) ?? []

    let media: MediaLibrary
    let plugins: PluginLibrary
    private var config: [String: Any] = [:]
    private var ready = false
    private var sourceCache: [String: String] = [:]
    private var adBlockingRules: WKContentRuleList?
    var current: BrowserTab? {
        tabs.first { $0.id == selected }
    }

    init(media: MediaLibrary, plugins: PluginLibrary) {
        self.media = media
        self.plugins = plugins
        if let data = UserDefaults.standard.data(forKey: "native-browser-rules-v2") {
            do {
                rules = try JSONDecoder().decode(NativeBrowserRules.self, from: data)
            } catch {
                var disabled = NativeBrowserRules()
                disabled.enabled = false
                rules = disabled
                notice = "Native browser rules could not be read. Injection is disabled; repair or reset them before enabling."
            }
        } else {
            rules = NativeBrowserRules()
        }
        // Load history
        if let historyData = UserDefaults.standard.data(forKey: "browser-history-v1") {
            do {
                let decoded = try JSONDecoder().decode([HistoryEntry].self, from: historyData)
                history = decoded
            } catch {
                history = []
                notice = "Failed to load browser history; starting fresh."
            }
        } else {
            history = []
        }

#if DEVTOOLS_INTERNAL_FEATURES
        media.onBlobStart = { [weak self] transfer in
            guard let tab = self?.tabs.first(where: { $0.id == transfer.source.tabID }) else {
                self?.media.finishBlob(transfer, reason: "Source tab unavailable")
                return
            }
            Task {
                do {
                    _ = try await tab.webView.callAsyncJavaScript("if (!globalThis.__DTMSE) throw new Error('Enable buffer recording in Page tools, then reload the source page. HLS recording does not require buffer hooks.'); return await globalThis.__DTMSE.start(url,id);", arguments: ["url": transfer.source.url, "id": transfer.id.uuidString], in: nil, contentWorld: .page)
                } catch {
                    self?.media.finishBlob(transfer, reason: error.localizedDescription)
                }
            }
        }
        media.onBlobStop = { [weak self] transfer in
            Task {
                await self?.flushBlob(transfer)
            }
        }
        media.onStatus = { [weak self] transfer in
            if let id = transfer.source.safariRequestID, let self {
                let root = self.media.root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
                let output = transfer.outputs.first?.standardizedFileURL.resolvingSymlinksInPath()
                let relative = output.flatMap { $0.path.hasPrefix(root) ? String($0.path.dropFirst(root.count)) : nil }
                try? SafariMediaBridge.write(SafariMediaReceipt(id: id, page: transfer.source.page,
                    resource: transfer.source.url, state: transfer.state, progress: transfer.progress,
                    live: transfer.live, finished: transfer.finished, error: transfer.error, relativeFile: relative))
            }
            guard let tab = self?.tabs.first(where: { $0.id == transfer.source.tabID }) else {
                return
            }
            let code = "globalThis.__DTMedia?.status(\(PluginLibrary.json(transfer.source.url)),\(PluginLibrary.json(transfer.state)),\(transfer.progress.map { String($0) } ?? "null"),\(!transfer.finished),\(transfer.live),\(!transfer.captureEnded && transfer.state != "Finishing captured media"))"
            tab.webView.evaluateJavaScript(code)
        }
#endif
        loadAdBlockingRules()
    }

    private func loadAdBlockingRules() {
        guard let folder = Bundle.main.url(forResource: "BrowserResources", withExtension: nil),
              let json = try? String(contentsOf: folder.appendingPathComponent("ad-blocking.json"), encoding: .utf8) else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "DevTools-AdBlocking-v1", encodedContentRuleList: json) { [weak self] rules, _ in
            Task { @MainActor in
                guard let self, let rules else { return }
                self.adBlockingRules = rules
                for tab in self.tabs { tab.webView.configuration.userContentController.add(rules) }
            }
        }
    }

    func configure(_ model: AppModel) {
        do {
            config = try model.config.bridgeObject()
            ready = true
            if tabs.isEmpty {
                let saved = UserDefaults.standard.stringArray(forKey: "native-tabs-v2") ?? []
                if saved.isEmpty {
                    _ = newTab()
                } else {
                    let dates = UserDefaults.standard.array(forKey: "native-tabs-opened-at") as? [Double] ?? []
                    let ids = UserDefaults.standard.stringArray(forKey: "native-tabs-identifiers") ?? []
                    for (index, raw) in saved.prefix(12).enumerated() {
                        let id = ids.indices.contains(index) ? UUID(uuidString: ids[index]) : nil
                        let tab = newTab(url: Self.normalizedURL(raw), id: id ?? UUID())
                        if dates.indices.contains(index) {
                            tab?.openedAt = Date(timeIntervalSince1970: dates[index])
                        }
                        tab?.restorePreview()
                    }
                }
            }
            refreshTools()
#if DEVTOOLS_INTERNAL_FEATURES
            media.recoverInterrupted()
#endif
        } catch {
            notice = error.localizedDescription
        }
    }

    @discardableResult
    func newTab(url: URL? = nil, configuration supplied: WKWebViewConfiguration? = nil, id: UUID = UUID()) -> BrowserTab? {
        guard tabs.count < 12 else {
            notice = "Close a tab first (twelve-tab limit)."
            return nil
        }
        let configuration = supplied ?? WKWebViewConfiguration()
        // Keep login cookies across normal tabs while preserving WebKit popup configurations.
        if supplied == nil { configuration.websiteDataStore = .default() }
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = true
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let tab = BrowserTab(owner: self, configuration: configuration, id: id)
        if let adBlockingRules { tab.webView.configuration.userContentController.add(adBlockingRules) }
        install(tab)
        tabs.append(tab)
        selected = tab.id
        if let url {
            tab.webView.load(URLRequest(url: url))
        }
        return tab
    }

    var pageScrollingUnlocked = true

    func setPageScrollingUnlocked(_ enabled: Bool, tab: BrowserTab? = nil) {
        pageScrollingUnlocked = enabled
        let target = tab ?? current
        target?.webView.scrollView.isScrollEnabled = true
        let script = """
        if (!globalThis.__DTScrollUnlock) {
            const changed = new Set();
            const release = () => document.querySelectorAll('.m-prevent-scrolling').forEach(node => {
                changed.add(node); node.classList.remove('m-prevent-scrolling');
            });
            const observer = new MutationObserver(release);
            globalThis.__DTScrollUnlock = {changed, release, observer};
        }
        const state = globalThis.__DTScrollUnlock;
        state.observer.disconnect();
        if (\(enabled ? "true" : "false")) {
            state.release();
            state.observer.observe(document.documentElement, {subtree:true, childList:true, attributes:true, attributeFilter:['class']});
        } else {
            for (const node of state.changed) if(node.isConnected)node.classList.add('m-prevent-scrolling');
            state.changed.clear();
        }
        """
        target?.webView.callAsyncJavaScript(script, arguments: [:], in: nil, in: .world(name: "DevToolsBridge"), completionHandler: { _ in })
    }

#if DEVTOOLS_INTERNAL_FEATURES
    func openVideoPlayer() {
        guard let tab = current else { return }
        Task {
            do {
                let raw = try await tab.webView.evaluateJavaScript("globalThis.__DTMedia?.playableURL?.() || null") as? String
                guard let raw, let url = URL(string: raw), ["http", "https"].contains(url.scheme ?? "") else {
                    notice = "This page has not exposed an MP4 or HLS URL for the native player. Buffer, WebRTC, and protected streams stay in the webpage player."
                    return
                }
                playback = BrowserPlayback(url: url, tabID: tab.id)
            } catch { notice = error.localizedDescription }
        }
    }

#endif
    func navigate(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("javascript:") {
            guard let script = String(trimmed.dropFirst("javascript:".count)).removingPercentEncoding else {
                notice = "Invalid JavaScript input."
                return
            }
            current?.webView.evaluateJavaScript(script) { [weak self] result, error in
                DispatchQueue.main.async {
                    if let error = error {
                        self?.notice = "JavaScript error: \(error.localizedDescription)"
                    } else if let result = result {
                        self?.notice = "JavaScript result: \(String(describing: result))"
                    } else {
                        self?.notice = "JavaScript executed."
                    }
                }
            }
            return
        }
        guard let url = Self.addressURL(trimmed, engine: searchEngine) else {
            notice = "Enter a website or search terms."
            return
        }
        current?.webView.load(URLRequest(url: url))
    }

    func command(_ value: String) {
        current?.webView.evaluateJavaScript("globalThis.__DTNativeUpdate?.(\(PluginLibrary.json(bridge())),\(PluginLibrary.json(value)))")
    }

    func close(_ tab: BrowserTab) {
        Task {
            await prepareToLeave(tab, reason: "Tab closed")
            tab.dispose()
            tab.removeSavedPreview()
            tabs.removeAll { $0.id == tab.id }
            if selected == tab.id {
                selected = tabs.last?.id
            }
            if tabs.isEmpty {
                _ = newTab()
            }
            persistTabs()
        }
    }

    func prepareToLeave(_ tab: BrowserTab, reason: String) async {
        tab.capturePreview()
    }
#if DEVTOOLS_INTERNAL_FEATURES
    private func legacyPrepareToLeave(_ tab: BrowserTab, reason: String) async {
        media.leave(tabID: tab.id, reason: reason)
        for transfer in media.transfers where transfer.source.tabID == tab.id && transfer.source.isBlob && !transfer.ingressClosed {
            await flushBlob(transfer)
        }
    }

    private func flushBlob(_ transfer: MediaTransfer) async {
        if let tab = tabs.first(where: { $0.id == transfer.source.tabID }) {
            // A document can't hold navigation indefinitely. Native checkpoints remain valid
            // if the WebKit promise cannot flush before the timeout/page process loss.
            await withCheckedContinuation { continuation in
                let gate = BrowserFlushGate(continuation)
                let timeout = Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    gate.finish()
                }
                tab.webView.callAsyncJavaScript("return await globalThis.__DTMSE?.stop(id);", arguments: ["id": transfer.id.uuidString], in: nil, in: .page, completionHandler: { _ in
                    Task { @MainActor in
                        timeout.cancel()
                        gate.finish()
                    }
                })
            }
        }
        media.finishBlob(transfer, reason: "Source stopped")
    }

    func forceCloseBlobs(tabID: UUID, reason: String) {
        for transfer in media.transfers where transfer.source.tabID == tabID && transfer.source.isBlob {
            media.finishBlob(transfer, reason: reason)
        }
    }

#endif
    func reloadPageTools() {
        guard ready else { return }
        for tab in tabs {
            install(tab)
            // Reload destroys timers, DOM changes and closures from previously approved source.
            if let scheme = tab.webView.url?.scheme, ["http", "https"].contains(scheme) { tab.webView.reload() }
        }
    }

    func refreshTools() {
        guard ready else {
            return
        }
        for tab in tabs {
            install(tab)
            tab.webView.evaluateJavaScript("globalThis.__DTNativeUpdate?.(\(PluginLibrary.json(bridge())), '')")
        }
    }

    private func bridge() -> [String: Any] {
        var object = config
        object["consoleTourCompleted"] = (try? SharedStore.shared.read().consoleTourCompleted) ?? false
        object["enabled"] = rules.enabled
        object["runEverywhere"] = rules.runEverywhere
        object["lists"] = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(rules.lists))) ?? []
        object["plugins"] = ReleaseFeatures.experimentalTools
            ? ((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(plugins.rows))) ?? []) : []
        return object
    }

    func extractImages(from tab: BrowserTab) async throws -> [[URL]] {
        let script = asset("image-discovery.js")
        guard !script.isEmpty else { throw MediaFailure.invalid("Image extraction is unavailable.") }
        let result = try await tab.webView.callAsyncJavaScript(
            "return (\n\(script)\n);", arguments: [:], in: nil, contentWorld: .world(name: "DevToolsBridge")
        )
        return (result as? [[String]] ?? []).compactMap { candidates in
            let urls = candidates.compactMap(Self.normalizedURL)
            return urls.isEmpty ? nil : urls
        }
    }

    private func asset(_ name: String) -> String {
        if name.hasPrefix("vendor/"), name.hasSuffix(".js") {
            let id = String(name.dropFirst(7).dropLast(3))
            if let source = try? PackageCache.source(for: id) {
                return source
            }
        }
        if let cached = sourceCache[name] {
            return cached
        }
        guard let folder = Bundle.main.url(forResource: "BrowserResources", withExtension: nil),
              let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) else {
            return ""
        }
        sourceCache[name] = text
        return text
    }

    private func install(_ tab: BrowserTab) {
        let controller = tab.webView.configuration.userContentController
        controller.removeAllUserScripts()
        #if DEVTOOLS_INTERNAL_FEATURES
        controller.addUserScript(WKUserScript(source: asset("media-discovery.js"), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .world(name: "DevToolsBridge")))
        #endif
        if passiveMediaMode { return }
        controller.addUserScript(WKUserScript(source: asset("native-bridge.js"), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .world(name: "DevToolsBridge")))
        #if !DEVTOOLS_INTERNAL_FEATURES
        for row in plugins.rows where row.enabled {
            let encoded = (try? String(data: JSONEncoder().encode([row]), encoding: .utf8)) ?? "[]"
            let pageTools = asset("rule-engine.js") + "\n" + asset("page-tools.js")
                + "(\(encoded), \(PluginLibrary.json(bridge())));"
            // Each tool has its own world so it cannot change another tool's permission checks.
            controller.addUserScript(WKUserScript(source: pageTools, injectionTime: .atDocumentEnd,
                                                 forMainFrameOnly: true, in: .world(name: "DevToolsPageTool-\(row.id)")))
        }
        #endif
        let options = config["console"] as? [String: Any] ?? [:]
        var ids = ["eruda"]
        if config["pro"] as? Bool == true {
            if options["backend"] as? String == "vconsole" {
                ids += ["vconsole", "vueVConsole"]
            } else {
                ids += [options["vueAdapter"] as? String == "legacy" ? "vueLegacy" : "vue", "code", "dom", "timing", "fps", "features"]
            }
        }
        let libraries = ids.map { asset("vendor/\($0).js") }.joined(separator: "\n") + asset("resource-timing.js") + asset("console-ui.js")
        var script = asset(ReleaseFeatures.experimentalTools ? "native-bootstrap.js" : "review-bootstrap.js")
        for (token, replacement) in [
            ("__MSE__", ReleaseFeatures.experimentalTools && bufferCaptureEnabled ? asset("mse-capture.js") : ""), ("__RULES__", asset("rule-engine.js")),
            ("__USER_SCRIPTS__", ReleaseFeatures.experimentalTools ? asset("userscripts.js") : ""), ("__RUNTIME__", asset("console-tour.js") + "\n" + asset(ReleaseFeatures.experimentalTools ? "page-runtime.js" : "review-page-runtime.js")),
            ("__RULE_SOURCE__", PluginLibrary.json(asset("rule-engine.js"))), ("__ASSETS__", libraries),
            ("__SOURCE_FORMAT__", asset("source-formatting.js")), ("__MEDIA__", asset("media-resources.js")),
            ("__CONFIG__", PluginLibrary.json(bridge()))
        ] {
            script = script.replacingOccurrences(of: token, with: replacement)
        }
        controller.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
    }

    @Published fileprivate(set) var siteIcons: [String: URL] = [:]

    func persistTabs() {
        UserDefaults.standard.set(tabs.map { $0.webView.url?.absoluteString ?? "" }, forKey: "native-tabs-v2")
        UserDefaults.standard.set(tabs.map { $0.openedAt.timeIntervalSince1970 }, forKey: "native-tabs-opened-at")
        UserDefaults.standard.set(tabs.map { $0.id.uuidString }, forKey: "native-tabs-identifiers")
    }

    func moveTab(_ id: UUID, to target: UUID) -> Bool {
        guard id != target, let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == target }) else { return false }
        tabs.move(fromOffsets: IndexSet(integer: from), toOffset: to + (from < to ? 1 : 0))
        persistTabs()
        return true
    }

    func persistHistory() {
        do {
            let data = try JSONEncoder().encode(history)
            UserDefaults.standard.set(data, forKey: "browser-history-v1")
        } catch {
            notice = "Failed to save browser history."
        }
    }

    func removeHistoryEntry(id: UUID) {
        if let index = history.firstIndex(where: { $0.id == id }) {
            history.remove(at: index)
        }
    }

    func clearHistory() {
        history.removeAll()
    }

    func toggleBookmark(url: URL, title: String) {
        if let index = bookmarks.firstIndex(where: { $0.url == url.absoluteString }) {
            bookmarks.remove(at: index)
        } else {
            bookmarks.append(HistoryEntry(url: url.absoluteString, title: title))
        }
        if let data = try? JSONEncoder().encode(bookmarks) {
            UserDefaults.standard.set(data, forKey: "browser-bookmarks-v1")
        }
    }

    func toggleReadingList(url: URL, title: String) {
        if let index = readingList.firstIndex(where: { $0.url == url.absoluteString }) {
            readingList.remove(at: index)
        } else {
            readingList.insert(HistoryEntry(url: url.absoluteString, title: title), at: 0)
        }
        if let data = try? JSONEncoder().encode(readingList) {
            UserDefaults.standard.set(data, forKey: "browser-reading-list-v1")
        }
    }

    func handle(_ url: URL) {
        guard url.scheme == "devtools", let host = url.host,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            notice = "Unsupported DevTools link."
            return
        }
        switch host {
        case "browse":
            if let raw = parts.queryItems?.first(where: { $0.name == "url" })?.value,
               let target = Self.normalizedURL(raw), ["http", "https"].contains(target.scheme ?? "") {
                _ = newTab(url: target)
            }
#if DEVTOOLS_INTERNAL_FEATURES
        case "open-download":
            guard let raw = parts.queryItems?.first(where: { $0.name == "request" })?.value,
                  let id = UUID(uuidString: raw), let receipt = try? SafariMediaBridge.read(id),
                  receipt.finished, let relative = receipt.relativeFile else {
                notice = "This download is no longer available."; return
            }
            let root = media.root.standardizedFileURL.resolvingSymlinksInPath()
            let file = root.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
            guard file.path.hasPrefix(root.path + "/"), FileManager.default.fileExists(atPath: file.path) else {
                notice = "The downloaded file was moved or removed."; return
            }
            media.requestedPreview = file
        case "stop-download":
            if let raw = parts.queryItems?.first(where: { $0.name == "request" })?.value,
               let id = UUID(uuidString: raw), let transfer = media.transfers.first(where: { $0.source.safariRequestID == id && !$0.finished }) {
                media.stop(transfer)
            }
        case "record":
            guard ReleaseFeatures.experimentalTools else { return }
            guard let resource = parts.queryItems?.first(where: { $0.name == "url" })?.value,
                  let target = Self.normalizedURL(resource) else {
                notice = "Unsupported DevTools recording link."
                return
            }
            let tab = newTab(url: target)
            if let tab {
                media.pending = PageMedia(url: target.absoluteString, page: target.absoluteString, tabID: tab.id, title: "Safari media", hls: target.pathExtension.lowercased() == "m3u8", mime: "video/mp4")
            }
        case "download":
            guard ReleaseFeatures.experimentalTools else { return }
            handleDownloadLink(parts)
#endif
        default:
            notice = "Unsupported DevTools link."
        }
    }

#if DEVTOOLS_INTERNAL_FEATURES
    private func handleDownloadLink(_ parts: URLComponents) {
        guard let rawResource = parts.queryItems?.first(where: { $0.name == "url" })?.value,
              let resource = Self.downloadLinkURL(rawResource) else {
            notice = "Unsupported DevTools download link."
            return
        }
        let page = parts.queryItems?.first(where: { $0.name == "page" })?.value
            .flatMap(Self.downloadLinkURL) ?? resource
        let title = String(parts.queryItems?.first(where: { $0.name == "title" })?.value ?? "Downloaded media").prefix(160)
        let extensionName = resource.pathExtension.lowercased()
        let mime: String
        switch extensionName {
        case "m3u8": mime = "application/vnd.apple.mpegurl"
        case "webm": mime = "video/webm"
        case "mov": mime = "video/quicktime"
        case "mp4", "m4v": mime = "video/mp4"
        default: mime = "video/unknown"
        }
        let requestID = parts.queryItems?.first(where: { $0.name == "request" })?.value.flatMap(UUID.init(uuidString:))
        let declaredHLS = parts.queryItems?.first(where: { $0.name == "hls" })?.value == "1"
        var source = PageMedia(url: resource.absoluteString, page: page.absoluteString,
                                  tabID: current?.id ?? UUID(), title: String(title),
                                  hls: declaredHLS || extensionName == "m3u8", mime: mime)
        guard let requestID else { media.pending = source; return }
        guard (try? SafariMediaBridge.read(requestID)) == nil else { return }
        source.safariRequestID = requestID
        try? SafariMediaBridge.write(SafariMediaReceipt(id: requestID, page: source.page,
            resource: source.url, state: "Preparing download"))
        Task {
            do {
                let choices = try await media.choices(source, cookies: [])
                guard let choice = choices.first else { throw MediaFailure.invalid("No supported media was found.") }
                media.start(source, choice: choice, cookies: [])
                if !media.transfers.contains(where: { $0.source.safariRequestID == requestID }) {
                    throw MediaFailure.invalid(media.notice ?? "The download could not start.")
                }
            } catch {
                try? SafariMediaBridge.write(SafariMediaReceipt(id: requestID, page: source.page,
                    resource: source.url, state: "Download could not start", finished: true,
                    error: error.localizedDescription + " If the site requires a Safari login, open the page in DevTools instead."))
                notice = error.localizedDescription
            }
        }
    }

    // Signed media URLs can exceed the browser address field's input limit.
    private static func downloadLinkURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }

#endif
    static func addressURL(_ raw: String, engine: BrowserSearchEngine) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096 else { return nil }
        if text.contains("://") { return normalizedURL(text) }
        let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
        let hostname = host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
        let isAddress = !text.contains(where: { $0.isWhitespace }) &&
            (hostname.contains(".") || hostname == "localhost" || host.hasPrefix("["))
        return isAddress ? normalizedURL(text) : engine.searchURL(text)
    }

    func adjacentTab(direction: Int) -> BrowserTab? {
        guard let index = tabs.firstIndex(where: { $0.id == selected }),
              tabs.indices.contains(index + direction) else { return nil }
        return tabs[index + direction]
    }

    static func normalizedURL(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 4096, !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              let url = URL(string: text.contains("://") ? text : "https://" + text),
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "ws", "wss", "file", "javascript"].contains(scheme),
              scheme != "javascript" || url.host == nil, // allow javascript: with no host
              (scheme != "file" || url.path.count > 0), // file URLs should have a path
              // For http/https/ws/wss/file: host must be non-empty (except file scheme does not have host)
              (scheme == "file" || (url.host != nil && !url.host!.isEmpty)),
              url.user == nil, url.password == nil else {
            return nil
        }
        return url
    }
}

/// Navigation resumes once, even when a destroyed page never resolves its promise.
@MainActor
private final class BrowserFlushGate {
    private var continuation: CheckedContinuation<Void, Never>?
    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }
    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

