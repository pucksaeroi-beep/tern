import AppKit
import WebKit

/// One tab. Its WKWebView is created only when the tab is first shown and dropped again when the tab sleeps.
final class Tab: NSObject, WKNavigationDelegate, WKUIDelegate {
    private static var counter = 0
    let id: String
    weak var owner: BrowserWindowController?
    let isPrivate: Bool
    var url: URL?
    var title: String
    var pinned: Bool
    var lastViewed: Date
    private(set) var webView: WKWebView?
    private var popupConfig: WKWebViewConfiguration?
    var playing = false
    /// Silent until the user says otherwise, also after the tab slept or went to another page.
    var muted = false { didSet { applyMute() } }
    /// Ads and trackers dropped on the page shown now.
    var blocked = 0
    /// The page reads like an article, so the address bar offers the reader view.
    var article = false
    var reading = false
    var recording = false
    var openerID: String?
    var hasLoginForm = false
    /// Files from the upload_file tool: the next file dialog this tab opens gets them instead of showing NSOpenPanel.
    var pendingUpload: (urls: [URL], at: Date)?
    /// An alert / confirm / prompt the page has open. The page's JavaScript is stopped until it is answered,
    /// so tools report it and handle_dialog answers it (nobody can click the sheet while the Mac is locked).
    var dialog: PageDialog?
    var hasOTPField = false
    var loginFrame: WKFrameInfo?
    /// Frames inside the current page that said hello (newest last), so page_read can read their text.
    var frames: [WKFrameInfo] = []
    var otpFrame: WKFrameInfo?
    private var pendingUsername: (String, Date)?
    private var observers: [NSKeyValueObservation] = []
    private var loadWaiters: [(Bool) -> Void] = []
    private var autofilledURL: URL?
    /// Certificates macOS refused on this tab, by host (leaf SHA-256), so the error page can offer "Visit anyway".
    private var badCerts: [String: String] = [:]
    /// The page behind the certificate error shown now, if any.
    private var certErrorPage: (url: URL, host: String, fingerprint: String)?

    /// The last time an AI tool worked in this tab; counts like looking at it, so a tab in use behind the scenes isn't put to sleep.
    var lastDriven: Date?
    var lastUsed: Date { max(lastViewed, lastDriven ?? .distantPast) }
    /// Must not be put to sleep or closed on its own.
    var busy: Bool { playing || recording || inPiP || dialog != nil || Scripts.shared.keepsAwake(self) }
    var isAsleep: Bool { webView == nil }
    /// A video of this page floats in its own window.
    var inPiP = false
    private func applyMute() { if let w = webView { Private.set(w, "_setPageMuted:", muted ? UInt(1) : 0) } }
    var isLoading: Bool { webView?.isLoading ?? false }
    var progress: Double { webView?.estimatedProgress ?? 0 }
    var favicon: NSImage? { Favicons.shared.icon(for: url) }
    var host: String { url?.host ?? "" }
    /// HTTPS whose certificate macOS trusts (not one the user let through with "Visit anyway").
    var isSecure: Bool { url?.scheme == "https" && !CertExceptions.shared.hosts.contains(host.lowercased()) }
    var displayTitle: String {
        if !title.isEmpty { return title }
        if url?.scheme == "tern" && url?.host == "newtab" { return "New Tab" }
        return url?.host ?? "New Tab"
    }

    init(owner: BrowserWindowController?, url: URL?, title: String = "", pinned: Bool = false, lastViewed: Date = Date(), isPrivate: Bool, popup: WKWebViewConfiguration? = nil) {
        Tab.counter += 1
        id = "t\(Tab.counter)"
        self.owner = owner; self.url = url; self.title = title; self.pinned = pinned; self.lastViewed = lastViewed
        self.isPrivate = isPrivate; self.popupConfig = popup
        super.init()
        if popup != nil { ensureWebView() }
    }

    @discardableResult
    func ensureWebView() -> WKWebView {
        if let w = webView { return w }
        // A new tab page that is already loaded and waiting, if there is one.
        let ready = popupConfig == nil && !isPrivate && url?.absoluteString == "tern://newtab" ? Web.shared.takeNewTab() : nil
        let w = ready ?? WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: popupConfig ?? Web.shared.configuration(isPrivate: isPrivate))
        w.navigationDelegate = self
        w.uiDelegate = self
        w.allowsBackForwardNavigationGestures = true
        w.allowsMagnification = true
        w.autoresizingMask = [.width, .height]
        if w.responds(to: NSSelectorFromString("setInspectable:")) { w.setValue(true, forKey: "inspectable") }
        // A locked Mac (or a window under others) would make WebKit treat the page as hidden: timers slowed, no animation
        // frames, no painting. Pages then hang on "Please wait…", overlays never finish fading, and screenshots show an old
        // frame. Tern is driven remotely while the Mac is locked, so the page keeps running as if on screen.
        if w.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) { w.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        Web.shared.register(w, self)
        webView = w
        if muted { applyMute() }
        observers = [
            w.observe(\.title) { [weak self] wv, _ in
                guard let self = self, let t = wv.title, !t.isEmpty else { return }
                self.title = t
                if let u = wv.url, !self.isPrivate { History.shared.setTitle(u, t) }
                self.owner?.tabChanged(self)
            },
            w.observe(\.url) { [weak self] wv, _ in
                guard let self = self, let u = wv.url else { return }
                self.url = u; self.owner?.tabChanged(self)
            },
            w.observe(\.isLoading) { [weak self] wv, _ in
                guard let self = self else { return }
                self.owner?.tabChanged(self)
                if !wv.isLoading { self.flushWaiters(true) }
            },
            w.observe(\.estimatedProgress) { [weak self] _, _ in guard let self = self else { return }; self.owner?.tabProgress(self) },
            w.observe(\.canGoBack) { [weak self] _, _ in guard let self = self else { return }; self.owner?.tabChanged(self) },
            w.observe(\.canGoForward) { [weak self] _, _ in guard let self = self else { return }; self.owner?.tabChanged(self) },
        ]
        if ready != nil {
            // Loaded before this tab existed: bring its lists up to date.
            w.evaluateJavaScript("window.refresh && refresh()", completionHandler: nil)
            if Bench.onFinish != nil { DispatchQueue.main.async { Bench.onFinish?(self) } }
        }
        else if popupConfig == nil, let u = url { w.load(URLRequest(url: u)) }
        popupConfig = nil
        return w
    }

    /// Unload the page to free memory; it reloads from its URL when shown again.
    func sleep() {
        guard let w = webView, !recording else { return }
        observers.forEach { $0.invalidate() }
        observers = []
        w.stopLoading()
        w.navigationDelegate = nil; w.uiDelegate = nil
        w.removeFromSuperview()
        webView = nil
        hasLoginForm = false; hasOTPField = false; playing = false; article = false; reading = false; inPiP = false; blocked = 0
        flushWaiters(false)
    }

    func load(_ u: URL) {
        url = u
        if title.isEmpty || webView == nil { title = "" }
        ensureWebView().load(URLRequest(url: u))
    }

    /// Calls back when the page has finished loading (or after `timeout`).
    func whenLoaded(timeout: Double = 20, _ done: @escaping (Bool) -> Void) {
        let w = ensureWebView()
        if !w.isLoading { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { done(true) }; return }
        var fired = false
        let once: (Bool) -> Void = { ok in if !fired { fired = true; done(ok) } }
        loadWaiters.append(once)
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { once(false) }
    }

    private func flushWaiters(_ ok: Bool) {
        let w = loadWaiters; loadWaiters = []
        w.forEach { $0(ok) }
    }

    func js(_ fn: String, _ args: [String: Any] = [:], vendor: Bool = false, done: @escaping (Result<Any?, Error>) -> Void) {
        Web.shared.call(ensureWebView(), fn, args, needsVendor: vendor, done: done)
    }

    /// The text of the frames inside the page (cross-origin ones too), for page_read. Gives up on a frame after 3 s.
    func framesText(done: @escaping ([(url: String, title: String, text: String)]) -> Void) {
        guard let wv = webView, !frames.isEmpty else { return done([]) }
        let list = frames
        var out = [[String: Any]?](repeating: nil, count: list.count), left = list.count, finished = false
        let finish = { guard !finished else { return }; finished = true
            done(out.compactMap { $0 }.compactMap { d in (d["text"] as? String).map { (d["url"] as? String ?? "", d["title"] as? String ?? "", $0) } }) }
        for (i, f) in list.enumerated() {
            wv.callAsyncJavaScript("return window.__tern ? window.__tern.frameText() : null", arguments: [:], in: f, in: Web.shared.world) { r in
                if case .success(let v) = r { out[i] = v as? [String: Any] }
                left -= 1; if left == 0 { finish() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: finish)
    }

    // MARK: reader, picture in picture

    /// Shows the article alone, or the page again.
    func toggleReader(done: @escaping (Error?) -> Void) {
        let d = UserDefaults.standard
        js("reader", ["size": d.object(forKey: "reader.size") as? Double ?? 19, "theme": d.string(forKey: "reader.theme") ?? "auto"], vendor: true) { r in
            if case .failure(let e) = r { done(e) } else { done(nil) }
        }
    }

    /// Puts the page's video in its own floating window, or back. Tries the page first, then the frames in it (embedded players).
    func togglePiP(done: @escaping (Bool) -> Void) {
        guard let w = webView else { return done(false) }
        func next(_ list: [WKFrameInfo?]) {
            guard let f = list.first else { return done(false) }
            w.callAsyncJavaScript("return window.__tern ? window.__tern.pip() : false", arguments: [:], in: f, in: Web.shared.world) { r in
                if case .success(let v) = r, v as? Bool == true { done(true) } else { next(Array(list.dropFirst())) }
            }
        }
        next([nil] + frames.map { Optional($0) })
    }

    // MARK: passwords & authenticator

    func handleMessage(_ m: [String: Any], frame: WKFrameInfo) {
        let originHost = frame.securityOrigin.host
        switch m["type"] as? String ?? "" {
        case "credential":
            guard !isPrivate, Store.shared.settings.savePasswords, let pw = m["password"] as? String, !pw.isEmpty else { return }
            var user = m["username"] as? String ?? ""
            if user.isEmpty, let p = pendingUsername, Date().timeIntervalSince(p.1) < 600 { user = p.0 }
            let d = Vault.shared.data.decide(host: originHost, username: user, password: pw)
            if d == .new || { if case .update = d { return true }; return false }() {
                owner?.offerSavePassword(self, host: HostMatch.normalize(originHost), username: user, password: pw, update: d != .new)
            }
        case "username":
            if let u = m["username"] as? String, !u.isEmpty { pendingUsername = (u, Date()) }
        case "login":
            let pw = m["password"] as? Bool ?? false, otp = m["otp"] as? Bool ?? false
            if pw { hasLoginForm = true; loginFrame = frame }
            if otp { hasOTPField = true; otpFrame = frame }
            owner?.tabChanged(self)
            guard Store.shared.settings.autofill, !isPrivate else { return }
            guard Vault.shared.ready else { if pw || otp { Vault.shared.unlock { [weak self] in self?.handleMessage(m, frame: frame) } }; return }
            if pw {
                let logins = Vault.shared.data.logins(for: originHost)
                if logins.count == 1, autofilledURL != url { autofilledURL = url; fill(logins[0], frame: frame) }
            }
            if otp {
                let codes = Vault.shared.data.otps.filter { HostMatch.issuer($0.issuer, matches: originHost) }
                if codes.count == 1 { fillOTP(codes[0], frame: frame) }
            }
        case "scriptFill":
            // An automation script asks for this site's saved password; Tern fills it, the script never sees the vault.
            guard Vault.shared.ready else { Vault.shared.unlock { [weak self] in self?.handleMessage(m, frame: frame) }; return }
            if let l = Vault.shared.data.logins(for: originHost).first { fill(l, frame: frame) }
        case "frame":
            guard !frame.isMainFrame else { return }
            let u = frame.request.url?.absoluteString
            frames.removeAll { $0 == frame || ($0.request.url?.absoluteString == u && $0.securityOrigin.host == frame.securityOrigin.host) }
            frames.append(frame)
            if frames.count > 12 { frames.removeFirst(frames.count - 12) }
        case "article":
            if frame.isMainFrame { article = true; owner?.tabChanged(self) }
        case "reader":
            guard frame.isMainFrame else { return }
            reading = m["open"] as? Bool ?? false
            if let s = m["size"] as? Double { UserDefaults.standard.set(min(30, max(14, s)), forKey: "reader.size") }
            if let t = m["theme"] as? String, ["auto", "light", "sepia", "dark"].contains(t) { UserDefaults.standard.set(t, forKey: "reader.theme") }
            owner?.tabChanged(self)
        case "pip": inPiP = m["on"] as? Bool ?? false
        case "picked":
            if frame.isMainFrame { owner?.agent?.picked(m) }
        case "media":
            playing = m["playing"] as? Bool ?? false
            owner?.tabChanged(self)
        case "icon":
            if frame.isMainFrame, let h = m["href"] as? String, let u = URL(string: h) {
                if let d = (m["data"] as? String).flatMap(Favicons.decodeDataURL) { Favicons.shared.store(d, for: url, orFetch: u) }
                else { Favicons.shared.fetch(u, for: url) }
            }
        default: break
        }
    }

    func fill(_ l: Login, frame: WKFrameInfo? = nil) {
        guard let w = webView else { return }
        let f = frame ?? loginFrame
        guard HostMatch.matches(page: f?.securityOrigin.host ?? host, saved: l.host) else { return }
        w.callAsyncJavaScript("return window.__tern && window.__tern.fill(u, p)", arguments: ["u": l.username, "p": l.password], in: f, in: Web.shared.world) { _ in }
    }

    func fillOTP(_ e: OTPEntry, frame: WKFrameInfo? = nil) {
        guard let w = webView else { return }
        w.callAsyncJavaScript("return window.__tern && window.__tern.fillOTP(c)", arguments: ["c": TOTP.code(e)], in: frame ?? otpFrame, in: Web.shared.world) { _ in }
    }

    // MARK: WKNavigationDelegate

    static let webSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "tern", "javascript"]

    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        if a.shouldPerformDownload { return decisionHandler(.download, preferences) }
        guard let u = a.request.url else { return decisionHandler(.allow, preferences) }
        if u.scheme == "tern", u.host == "cert-proceed" {
            // Only the certificate error page Tern itself showed in this tab can trigger this.
            if let e = certErrorPage, a.targetFrame?.isMainFrame ?? false, w.url?.absoluteString == "about:blank" {
                CertExceptions.shared.allow(host: e.host, fingerprint: e.fingerprint)
                certErrorPage = nil
                title = ""
                w.load(URLRequest(url: e.url))
            }
            return decisionHandler(.cancel, preferences)
        }
        if a.targetFrame?.isMainFrame ?? false { ContentBlocker.prepare(preferences, for: u.host) }
        if let s = u.scheme?.lowercased(), !Tab.webSchemes.contains(s) {
            NSWorkspace.shared.open(u)
            return decisionHandler(.cancel, preferences)
        }
        if a.navigationType == .linkActivated, a.targetFrame?.isMainFrame ?? true,
           a.modifierFlags.contains(.command) || a.buttonNumber == 2 {
            owner?.openTab(u, background: !a.modifierFlags.contains(.shift), after: self)
            return decisionHandler(.cancel, preferences)
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ w: WKWebView, decidePolicyFor r: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // Frames too: many sites start a download by pointing a hidden frame at the file.
        let disp = (r.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition")
        if !r.canShowMIMEType || DownloadText.isAttachment(disp) { return decisionHandler(.download) }
        decisionHandler(.allow)
    }

    func webView(_ w: WKWebView, navigationAction: WKNavigationAction, didBecome d: WKDownload) { Downloads.shared.track(d, from: self) }
    func webView(_ w: WKWebView, navigationResponse: WKNavigationResponse, didBecome d: WKDownload) { Downloads.shared.track(d, from: self) }

    /// Download Linked File, Download Image… in the page's right-click menu (private delegate method; without it they do nothing).
    @objc(_webView:contextMenuDidCreateDownload:)
    func menuDownload(_ w: WKWebView, _ d: WKDownload) { Downloads.shared.track(d, from: self) }

    /// The save button WebKit draws over a PDF (private delegate method; without it the button does nothing).
    @objc(_webView:saveDataToFile:suggestedFilename:mimeType:originatingURL:)
    func saveData(_ w: WKWebView, data: NSData, name: NSString, mime: NSString, url: NSURL) { Downloads.shared.save(data as Data, name: name as String, url: url as URL, from: self) }

    func webView(_ w: WKWebView, didStartProvisionalNavigation n: WKNavigation!) {
        hasLoginForm = false; hasOTPField = false; loginFrame = nil; otpFrame = nil; frames = []
        owner?.tabChanged(self)
    }

    /// WebKit tells which requests the ad rules dropped (private delegate method; without it the count just stays at 0).
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func ruleActed(_ w: WKWebView, list: String, action: NSObject, url: URL) {
        guard Private.bool(action, "blockedLoad") else { return }
        blocked += 1
        SitePanel.refresh(self)
    }

    func webView(_ w: WKWebView, didCommit n: WKNavigation!) {
        blocked = 0; article = false; reading = false; inPiP = false; playing = false
        let z = w.url?.host.map { UserDefaults.standard.double(forKey: "zoom." + $0) } ?? 0
        w.pageZoom = z > 0 ? CGFloat(z) : 1
        owner?.tabChanged(self)
    }

    func webView(_ w: WKWebView, didFinish n: WKNavigation!) {
        if let u = w.url, !isPrivate { History.shared.visit(u, title: w.title ?? "") }
        flushWaiters(true)
        owner?.tabChanged(self)
        Scripts.shared.pageLoaded(self)
        Bench.onFinish?(self)
    }

    func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { flushWaiters(false) }

    func webView(_ w: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) {
        flushWaiters(false)
        let ns = e as NSError
        if ns.code == NSURLErrorCancelled || (ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204)) { return }
        let failing = (ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String)
            ?? (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL)?.absoluteString ?? url?.absoluteString ?? ""
        var extra = ""
        certErrorPage = nil
        if CertExceptions.isCertError(ns), let u = URL(string: failing), let h = u.host?.lowercased(), let fp = badCerts[h] {
            certErrorPage = (u, h, fp)
            extra = "<div class=\"cert\"><p>macOS doesn't trust this site's certificate. This is normal for a company's internal site (for example a self-hosted Git server) that uses its own certificate. Only continue if you know this site.</p>"
                + "<a href=\"tern://cert-proceed\">Visit \(escapeHTML(h)) anyway</a></div>"
        }
        let html = Web.text("error.html").replacingOccurrences(of: "{{MESSAGE}}", with: escapeHTML(ns.localizedDescription))
            .replacingOccurrences(of: "{{EXTRA}}", with: extra)
            .replacingOccurrences(of: "{{URL}}", with: escapeHTML(failing)).replacingOccurrences(of: "{{URLJS}}", with: escapeHTML(MCPDispatcher.jsonString(failing)).replacingOccurrences(of: "'", with: "&#39;"))
        w.loadHTMLString(html, baseURL: URL(string: "about:blank"))
        if let u = URL(string: failing) { url = u }
        title = "Can't open this page"
        owner?.tabChanged(self)
    }

    func webViewWebContentProcessDidTerminate(_ w: WKWebView) { w.reload() }

    func webView(_ w: WKWebView, didReceive ch: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let m = ch.protectionSpace.authenticationMethod
        if m == NSURLAuthenticationMethodServerTrust, let trust = ch.protectionSpace.serverTrust {
            let host = ch.protectionSpace.host.lowercased()
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = SecTrustEvaluateWithError(trust, nil)
                let fp = ok ? nil : Tab.leafFingerprint(trust)
                DispatchQueue.main.async {
                    guard let fp = fp else { return completionHandler(.performDefaultHandling, nil) }
                    if CertExceptions.shared.allows(host: host, fingerprint: fp) {
                        return completionHandler(.useCredential, URLCredential(trust: trust))
                    }
                    self.badCerts[host] = fp
                    completionHandler(.performDefaultHandling, nil)
                }
            }
            return
        }
        guard m == NSURLAuthenticationMethodHTTPBasic || m == NSURLAuthenticationMethodHTTPDigest, ch.previousFailureCount < 3, let win = w.window else {
            return completionHandler(.performDefaultHandling, nil)
        }
        let a = NSAlert()
        a.messageText = "Sign in to \(ch.protectionSpace.host)"
        a.informativeText = ch.protectionSpace.realm ?? ""
        let box = NSStackView(frame: NSRect(x: 0, y: 0, width: 260, height: 56)); box.orientation = .vertical; box.spacing = 6
        let u = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); u.placeholderString = "Username"
        let p = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); p.placeholderString = "Password"
        box.addArrangedSubview(u); box.addArrangedSubview(p)
        a.accessoryView = box
        a.addButton(withTitle: "Sign In"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = u
        a.beginSheetModal(for: win) { r in
            if r == .alertFirstButtonReturn { completionHandler(.useCredential, URLCredential(user: u.stringValue, password: p.stringValue, persistence: .forSession)) }
            else { completionHandler(.cancelAuthenticationChallenge, nil) }
        }
    }

    static func leafFingerprint(_ trust: SecTrust) -> String? {
        guard SecTrustGetCertificateCount(trust) > 0 else { return nil }
        return SecTrustGetCertificateAtIndex(trust, 0).map { CertExceptions.fingerprint(SecCertificateCopyData($0) as Data) }
    }

    // MARK: WKUIDelegate

    func webView(_ w: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures f: WKWindowFeatures) -> WKWebView? {
        let isPopup = f.width != nil || f.height != nil
        if isPopup, let app = NSApp.delegate as? AppDelegate {
            let size = NSSize(width: CGFloat(f.width?.doubleValue ?? 520), height: CGFloat(f.height?.doubleValue ?? 640))
            return app.openPopup(config: c, size: size, isPrivate: isPrivate)
        }
        guard let tab = owner?.addTab(url: a.request.url, popup: c, background: false, after: self) else { return nil }
        return tab.webView
    }

    func webViewDidClose(_ w: WKWebView) { owner?.close(self) }

    func webView(_ w: WKWebView, runJavaScriptAlertPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = m
        showDialog(a, kind: "alert", message: m, in: w) { _, _ in completionHandler() }
    }

    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = m
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        showDialog(a, kind: "confirm", message: m, in: w) { ok, _ in completionHandler(ok) }
    }

    func webView(_ w: WKWebView, runJavaScriptTextInputPanelWithPrompt p: String, defaultText: String?, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let a = NSAlert(); a.messageText = f.securityOrigin.host; a.informativeText = p
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24)); field.stringValue = defaultText ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        showDialog(a, kind: "prompt", message: p, in: w, field: field) { ok, text in completionHandler(ok ? text : nil) }
    }

    /// Shows a page dialog as a sheet and keeps it in `dialog` until the user or handle_dialog answers it — whichever comes first.
    private func showDialog(_ a: NSAlert, kind: String, message: String, in w: WKWebView, field: NSTextField? = nil, answer: @escaping (Bool, String?) -> Void) {
        guard let win = w.window else { return answer(false, nil) }
        var answered = false
        let d = PageDialog(kind: kind, message: message, defaultText: field?.stringValue)
        let finish: (Bool, String?) -> Void = { [weak self] ok, text in
            guard !answered else { return }
            answered = true
            if self?.dialog === d { self?.dialog = nil }
            answer(ok, text)
        }
        // From handle_dialog: answer, then take the sheet down (its completion handler then finds it answered).
        d.respond = { [weak win, weak a] ok, text in
            guard !answered else { return }
            if let text = text { field?.stringValue = text }
            finish(ok, field?.stringValue)
            if let s = a?.window { win?.endSheet(s) }
        }
        dialog = d
        a.beginSheetModal(for: win) { r in finish(r == .alertFirstButtonReturn || kind == "alert", field?.stringValue) }
    }

    func webView(_ w: WKWebView, runOpenPanelWith p: WKOpenPanelParameters, initiatedByFrame f: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        if let u = pendingUpload, Date().timeIntervalSince(u.at) < 20 {
            pendingUpload = nil
            return completionHandler(p.allowsMultipleSelection ? u.urls : Array(u.urls.prefix(1)))
        }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = p.allowsMultipleSelection
        panel.canChooseDirectories = p.allowsDirectories
        panel.canChooseFiles = true
        guard let win = w.window else { return completionHandler(panel.runModal() == .OK ? panel.urls : nil) }
        panel.beginSheetModal(for: win) { r in completionHandler(r == .OK ? panel.urls : nil) }
    }

    func saved() -> SavedTab { SavedTab(url: url?.absoluteString ?? "tern://newtab", title: title, pinned: pinned, lastViewed: lastViewed) }
}

func escapeHTML(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

/// A JavaScript dialog a page has open (see Tab.dialog).
final class PageDialog {
    let kind: String, message: String, defaultText: String?
    var respond: ((Bool, String?) -> Void)?
    init(kind: String, message: String, defaultText: String?) { self.kind = kind; self.message = message; self.defaultText = defaultText }
    var summary: String { "\(kind) “\(message.prefix(300))”" }
}
