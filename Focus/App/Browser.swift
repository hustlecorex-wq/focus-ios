import SwiftUI
import UIKit
import WebKit

/// The one web view. Every address goes past `decidePolicyFor` (full loads) or the `url`
/// observer (YouTube and Google change the address without loading a page), and Web/page.js
/// runs inside Google and YouTube in its own content world, asking the app through `fx`.
@MainActor
final class Browser: NSObject, ObservableObject {
    static let shared = Browser()

    enum GateState: String {
        case pending
        case ok
        case blocked
    }

    let webView: WKWebView
    @Published private(set) var label = ""
    @Published private(set) var progress: Double = 0
    @Published private(set) var loading = false

    private var observers: [NSKeyValueObservation] = []
    private var gates: [String: GateState] = [:]
    private var blockedVideos: [String: Block] = [:]

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        // Nothing plays until he taps it: no autoplay, no previews.
        config.mediaTypesRequiringUserActionForPlayback = .all
        // Google and YouTube serve their normal mobile sites to Safari.
        config.applicationNameForUserAgent = "Version/18.0 Mobile/15E148 Safari/604.1"
        let world = WKContentWorld.world(name: "focus")
        if let source = Bundle.main.url(forResource: "page", withExtension: "js").flatMap({ try? String(contentsOf: $0, encoding: .utf8) }) {
            config.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
        }
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.configuration.userContentController.addScriptMessageHandler(PageBridge(self), contentWorld: world, name: "fx")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = Theme.uiBg
        webView.scrollView.backgroundColor = Theme.uiBg
        observers = [
            webView.observe(\.url, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.urlChanged(web.url) }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.progress = web.estimatedProgress }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.loading = web.isLoading }
            },
        ]
    }

    var currentQuery: String? {
        guard let url = webView.url else { return nil }
        return Links.googleQuery(url) ?? Links.youtubeQuery(url)
    }

    var onYouTube: Bool { webView.url.map(Links.isYouTube) ?? false }

    func load(_ url: URL) {
        webView.load(URLRequest(url: url))
    }

    func back() {
        if webView.canGoBack { webView.goBack() } else { AppModel.shared.goHome() }
    }

    /// Home again: nothing keeps playing behind the search field.
    func park() {
        webView.evaluateJavaScript("document.querySelectorAll('video,audio').forEach(function (m) { try { m.pause() } catch (e) {} })")
    }

    /// He left home or came back: every video answer belongs to the old place, and an open
    /// Google or YouTube page is checked again under the new rules.
    func placeChanged() {
        gates = [:]
        blockedVideos = [:]
        guard AppModel.shared.browsing, let url = webView.url, Links.isGoogle(url) || Links.isYouTube(url) else { return }
        webView.reload()
    }

    func forgetGate(_ id: String) {
        gates[id] = .ok
        blockedVideos[id] = nil
    }

    private func show(_ block: Block) {
        AppModel.shared.block = block
    }

    /// Off the page that was just stopped: one step back, or home when there is nothing behind it.
    private func leave() {
        if webView.canGoBack { webView.goBack() } else { AppModel.shared.goHome() }
    }

    // MARK: the video gate

    /// Where a video stands. The first ask starts the check; the page holds the player until ok.
    func gate(id: String, url: URL) -> GateState {
        if let state = gates[id] { return state }
        gates[id] = .pending
        Task {
            let verdict = await Judge.shared.video(id: id)
            guard gates[id] == .pending else { return }
            if verdict.noise {
                gates[id] = .blocked
                let block = Block(kind: .video, title: verdict.title, channel: verdict.channel, url: url, videoId: id, reason: verdict.why)
                blockedVideos[id] = block
                if let now = webView.url, Links.videoId(now) == id { leave() }
                show(block)
            } else {
                gates[id] = .ok
            }
        }
        return .pending
    }

    private func refuseVideo(_ id: String) -> Bool {
        guard gates[id] == .blocked, let block = blockedVideos[id] else { return false }
        show(block)
        return true
    }

    // MARK: addresses that change without a page load

    private func urlChanged(_ url: URL?) {
        label = Links.label(url)
        guard let url, AppModel.shared.browsing else { return }
        if Links.isShorts(url) {
            leave()
            show(Block(kind: .shorts, url: url, reason: "Shorts stay blocked. They are a feed with no end."))
            return
        }
        if let why = Links.trap(url) {
            leave()
            show(Block(kind: .trap, url: url, reason: why))
            return
        }
        if Links.isYouTubeFeed(url) {
            AppModel.shared.goHome(youtube: true)
            return
        }
        if let id = Links.videoId(url) {
            if refuseVideo(id) { leave() } else { _ = gate(id: id, url: url) }
            return
        }
        if let q = Links.googleQuery(url), !Judge.shared.searchIsClear(q) {
            // A search the page ran without a new load: off it until it is checked.
            leave()
            Task { await AppModel.shared.checkInPage(q, url: url) }
        }
    }

    // MARK: messages from Web/page.js

    fileprivate func handle(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        switch body["type"] as? String {
        case "sift":
            let items = (body["items"] as? [[String: Any]]) ?? []
            let site = (body["site"] as? String) == "youtube" ? "youtube" : "google"
            let query = (body["query"] as? String) ?? ""
            let place = (body["where"] as? String) ?? ""
            Task {
                let noise = await Judge.shared.sift(raw: items, query: query, site: site, where: place)
                reply(["noise": noise], nil)
            }
        case "gate":
            guard let s = body["url"] as? String, let url = URL(string: s), let id = Links.videoId(url) else {
                reply(["state": GateState.ok.rawValue], nil)
                return
            }
            reply(["state": gate(id: id, url: url).rawValue], nil)
        default:
            reply(nil, nil)
        }
    }
}

extension Browser: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { return decisionHandler(.cancel) }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" || scheme == "blob" || scheme == "data" { return decisionHandler(.allow) }
        // vnd.youtube://, intent:// and app links would leave for an app with no filter.
        guard scheme == "https" || scheme == "http" else { return decisionHandler(.cancel) }
        guard action.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }

        if Links.isShorts(url) {
            decisionHandler(.cancel)
            show(Block(kind: .shorts, url: url, reason: "Shorts stay blocked. They are a feed with no end."))
            return
        }
        if let why = Links.trap(url) {
            decisionHandler(.cancel)
            show(Block(kind: .trap, url: url, reason: why))
            return
        }
        if Links.isYouTubeFeed(url) {
            decisionHandler(.cancel)
            AppModel.shared.goHome(youtube: true)
            return
        }
        if let q = Links.googleQuery(url) {
            if Judge.shared.searchIsClear(q) {
                if let filtered = Links.withWebFilter(url) {
                    decisionHandler(.cancel)
                    load(filtered)
                    return
                }
                return decisionHandler(.allow)
            }
            decisionHandler(.cancel)
            Task { await AppModel.shared.checkInPage(q, url: url) }
            return
        }
        if let id = Links.videoId(url) {
            if refuseVideo(id) { return decisionHandler(.cancel) }
            _ = gate(id: id, url: url)
        }
        decisionHandler(.allow)
    }

    // target=_blank opens here, never in Safari.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { webView.load(URLRequest(url: url)) }
        return nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        webView.reload()
    }
}

/// The page's questions, answered. Held weakly: the content controller keeps its handlers alive.
@MainActor
private final class PageBridge: NSObject, WKScriptMessageHandlerWithReply {
    weak var browser: Browser?

    init(_ browser: Browser) {
        self.browser = browser
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                               replyHandler: @escaping (Any?, String?) -> Void) {
        // Only Google and YouTube pages run the script; anything else asking gets nothing.
        guard let browser, let host = message.frameInfo.request.url.map(Links.host),
              host.hasSuffix("youtube.com") || host.range(of: #"^google\.[a-z.]+$"#, options: .regularExpression) != nil,
              let body = message.body as? [String: Any] else {
            replyHandler(nil, nil)
            return
        }
        browser.handle(body, reply: replyHandler)
    }
}

struct WebViewHost: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        Browser.shared.webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
