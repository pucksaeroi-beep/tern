import AppKit
import WebKit

/// Shared WebKit setup: one process pool, Tern's isolated script world, the page helper script, and the tern:// pages.
final class Web: NSObject, WKScriptMessageHandler {
    static let shared = Web()
    let pool = WKProcessPool()
    let world = WKContentWorld.world(name: "tern")
    let controller = WKUserContentController()
    let scheme = TernScheme()
    private var vendorLoaded = false
    private var privateStore: WKWebsiteDataStore?
    /// webView → tab, so one message handler can serve every tab (and popups that share a configuration).
    private var tabs = NSMapTable<WKWebView, Tab>(keyOptions: .weakMemory, valueOptions: .weakMemory)

    static func resource(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "web")
            ?? URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("../Resources/web/\(name)").standardized
    }
    static func text(_ name: String) -> String { (resource(name)).flatMap { try? String(contentsOf: $0) } ?? "" }
    lazy var vendor: String = ["vendor/readability.js", "vendor/turndown.js", "vendor/turndown-gfm.js"].map(Web.text).joined(separator: "\n;\n")

    private override init() {
        super.init()
        let js = Web.text("content.js")
        controller.addUserScript(WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
        controller.add(self, contentWorld: world, name: "tern")
        ContentBlocker.shared.start(controller)
    }

    func register(_ wv: WKWebView, _ tab: Tab) { tabs.setObject(tab, forKey: wv) }

    func configuration(isPrivate: Bool) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.processPool = pool
        c.userContentController = controller
        if isPrivate {
            if privateStore == nil { privateStore = .nonPersistent() }
            c.websiteDataStore = privateStore!
        } else { c.websiteDataStore = .default() }
        c.setURLSchemeHandler(scheme, forURLScheme: "tern")
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.allowsAirPlayForMediaPlayback = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        c.preferences.javaScriptCanOpenWindowsAutomatically = false
        Web.setPref(c.preferences, "developerExtrasEnabled", true)
        Web.setPref(c.preferences, "fullScreenEnabled", true)
        Private.set(c.preferences, "_setAllowsPictureInPictureMediaPlayback:", true)
        // Keep pages running at full speed when no one is looking (locked Mac, see Tab.ensureWebView).
        Web.setPref(c.preferences, "hiddenPageDOMTimerThrottlingEnabled", false)
        Web.setPref(c.preferences, "hiddenPageCSSAnimationSuspensionEnabled", false)
        Web.setPref(c.preferences, "pageVisibilityBasedProcessSuppressionEnabled", false)
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        return c
    }

    /// Sets a WebKit preference that has no public API on this SDK, only when WebKit knows it.
    static func setPref(_ p: NSObject, _ key: String, _ v: Bool) {
        let cap = key.prefix(1).uppercased() + key.dropFirst()
        if p.responds(to: NSSelectorFromString("set\(cap):")) || p.responds(to: NSSelectorFromString("_set\(cap):")) { p.setValue(v, forKey: key) }
    }

    // MARK: a new tab page, ready before it is asked for

    private var spare: WKWebView?
    private var warmWork: DispatchWorkItem?

    /// Loads one new tab page out of sight, so ⌘T shows it at once. Only one, and never for private windows.
    func warmNewTab() {
        guard spare == nil else { return }
        let w = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800), configuration: configuration(isPrivate: false))
        w.load(URLRequest(url: URL(string: "tern://newtab")!))
        spare = w
    }
    func takeNewTab() -> WKWebView? {
        // The next one, once this tab has settled.
        warmWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.warmNewTab() }
        warmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        guard let w = spare, !w.isLoading, w.url != nil else { return nil }
        spare = nil
        return w
    }
    func dropWarmTab() { warmWork?.cancel(); spare?.stopLoading(); spare = nil }

    /// Ends the private session (cookies, storage) once the last private window closes.
    func dropPrivateStore() { privateStore = nil }

    func userContentController(_ ucc: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let wv = m.webView, let tab = tabs.object(forKey: wv), let body = m.body as? [String: Any] else { return }
        tab.handleMessage(body, frame: m.frameInfo)
    }

    /// Runs `return __tern.<fn>(args)` in Tern's world on the main frame; loads Readability/Turndown on demand.
    func call(_ wv: WKWebView, _ fn: String, _ args: [String: Any] = [:], needsVendor: Bool = false, done: @escaping (Result<Any?, Error>) -> Void) {
        let run = {
            wv.callAsyncJavaScript("if (!window.__tern) throw new Error('Page is still loading'); return await window.__tern.\(fn)(args);", arguments: ["args": args], in: nil, in: self.world) { r in
                switch r { case .success(let v): done(.success(v)); case .failure(let e): done(.failure(Web.jsError(e))) }
            }
        }
        if needsVendor {
            wv.evaluateJavaScript("typeof Readability !== 'undefined' && typeof TurndownService !== 'undefined'", in: nil, in: world) { [weak self] r in
                guard let self = self else { return }
                if case .success(let v) = r, (v as? Bool) == true { return run() }
                wv.evaluateJavaScript(self.vendor + "\n;true", in: nil, in: self.world) { _ in run() }
            }
        } else { run() }
    }

    static func jsError(_ e: Error) -> Error {
        let ns = e as NSError
        let msg = (ns.userInfo["WKJavaScriptExceptionMessage"] as? String) ?? ns.localizedDescription
        return NSError(domain: "tern.js", code: 1, userInfo: [NSLocalizedDescriptionKey: msg.replacingOccurrences(of: "Error: ", with: "")])
    }
}

/// Serves tern://newtab, tern://history, tern://guide, tern://agent and their small JSON API.
final class TernScheme: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        guard let url = task.request.url else { return }
        let host = url.host ?? ""
        var path = url.path
        if path.isEmpty || path == "/" { path = "/index.html" }
        if path.hasPrefix("/api/") {
            // Only Tern's own pages may call the API (a web page embedding tern:// URLs is refused).
            if let main = task.request.mainDocumentURL, main.scheme != "tern" { return reply(task, url, 403, Data(), "text/plain") }
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let body = API.handle(String(path.dropFirst(4)), q, webView)
            return reply(task, url, 200, MCPDispatcher.encode(body), "application/json")
        }
        if host == "icon" {
            // tern://icon/<host>: the site icon Tern already has, so the new tab page doesn't download them all again.
            if let main = task.request.mainDocumentURL, main.scheme != "tern" { return reply(task, url, 403, Data(), "text/plain") }
            guard let d = Favicons.shared.png(host: String(path.dropFirst())) else { return reply(task, url, 404, Data(), "text/plain") }
            return reply(task, url, 200, d, "image/png")
        }
        let file: String
        switch host {
        case "newtab", "history", "guide", "agent": file = path == "/index.html" ? "\(host).html" : String(path.dropFirst())
        case "vendor": file = "vendor" + path
        default: return reply(task, url, 404, Data("Not found".utf8), "text/plain")
        }
        guard !file.contains(".."), let f = Web.resource(file), let d = try? Data(contentsOf: f) else { return reply(task, url, 404, Data("Not found".utf8), "text/plain") }
        let ext = (file as NSString).pathExtension
        let mime = ["html": "text/html", "js": "text/javascript", "css": "text/css", "svg": "image/svg+xml", "png": "image/png", "json": "application/json"][ext] ?? "application/octet-stream"
        reply(task, url, 200, d, mime)
    }
    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {}

    private func reply(_ task: WKURLSchemeTask, _ url: URL, _ status: Int, _ d: Data, _ mime: String) {
        let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime + "; charset=utf-8", "Content-Length": "\(d.count)", "Cache-Control": "no-store"])!
        task.didReceive(r); task.didReceive(d); task.didFinish()
    }
}

/// JSON API for Tern's own pages.
enum API {
    static func handle(_ path: String, _ q: [URLQueryItem], _ wv: WKWebView) -> Any {
        func p(_ n: String) -> String { q.first { $0.name == n }?.value ?? "" }
        let st = Store.shared
        switch path {
        case "/newtab":
            let favs = Favorites.flatten(st.favorites).prefix(24).map { ["title": $0.title, "url": $0.url ?? ""] }
            let top = History.shared.top(limit: 8).map { ["title": $0.title, "url": $0.url] }
            return ["favorites": Array(favs), "top": top, "engine": st.engine.name, "template": st.engine.template]
        case "/history":
            let items = p("q").isEmpty ? History.shared.recent(limit: 200, before: Double(p("before")) ?? 1e12) : History.shared.search(p("q"), limit: 200)
            return items.map { ["url": $0.url, "title": $0.title, "visits": $0.visits, "last": $0.last.timeIntervalSince1970] }
        case "/history/delete": History.shared.delete(p("url")); return ["ok": true]
        case "/history/clear": History.shared.clear(); return ["ok": true]
        case "/info": return ["version": appVersion, "mcpPort": st.settings.mcp.port, "mcpEnabled": st.settings.mcp.enabled]
        default: return ["error": "unknown"]
        }
    }
}
