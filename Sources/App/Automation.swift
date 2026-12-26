import AppKit
import WebKit

/// Implements the MCP tools on top of the open windows. Private windows are never visible to AI clients.
final class Automation: MCPHost {
    unowned let app: AppDelegate
    var serverVersion: String { appVersion }
    private(set) var activity: [ActivityEntry] = []
    private var mdCache: [String: (url: String, full: Bool, text: String)] = [:]
    private var trustUntil: [String: Date] = [:]
    /// Web-view points per pixel of the latest visible screenshot of each tab, so mouse_* x,y match what the model saw.
    private var shotScale: [String: CGFloat] = [:]
    /// Where that screenshot starts in the web view (points); not zero after a zoomed screenshot of a region or element.
    private var shotOrigin: [String: CGPoint] = [:]
    private var shotSize: [String: CGSize] = [:]

    /// Captures the same part of the page, at the same size, as the latest screenshot of the tab, so its x,y stay valid.
    private func sameView(_ wv: WKWebView, _ t: Tab, done: @escaping (CGImage?) -> Void) {
        guard let size = shotSize[t.id], let k = shotScale[t.id] else { return Snap.visible(wv) { done($0.map { Snap.scaled($0, maxWidth: 1000) }) } }
        let o = shotOrigin[t.id] ?? .zero
        Snap.visible(wv, rect: CGRect(x: o.x, y: o.y, width: size.width * k, height: size.height * k), width: size.width, done: done)
    }

    private var hands: Bool { Store.shared.settings.realInput }

    init(app: AppDelegate) { self.app = app }

    func logActivity(_ e: ActivityEntry) {
        activity.append(e)
        if activity.count > 300 { activity.removeFirst(activity.count - 300) }
        NotificationCenter.default.post(name: .ternActivity, object: nil)
    }

    func confirmTool(_ name: String, args: [String: Any], client: String, done: @escaping (String?) -> Void) {
        if let u = trustUntil[client], u > Date() { return done(nil) }
        // Nobody can answer the sheet while the Mac is locked — say so at once instead of waiting forever.
        if Vault.screenLocked() { return done("The Mac is locked, so the user can't approve \(name). Tern → Settings → AI → turn off \"Ask me before every action\" to let AI act while the Mac is locked.") }
        let t = tab(args)
        var what = ([args["url"], args["ref"], args["text"], args["key"], args["action"]].compactMap { $0 as? String }).map { "“\($0.prefix(80))”" }.joined(separator: " ")
        if let x = args["x"], let y = args["y"] { what += (what.isEmpty ? "" : " ") + "at \(x),\(y) of the last screenshot" }
        if name == "fill_form" { what = TernTools.fieldsSummary(args) + ((args["submit"] as? String).map { "\nthen click \($0)" } ?? "") }
        let a = NSAlert()
        a.messageText = "\(client) wants to use \(name)"
        a.informativeText = "\(what)\(t.map { "\non \($0.displayTitle) — \($0.host)" } ?? "")"
        a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Deny")
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Allow everything from \(client) for 10 minutes"
        NSApp.activate(ignoringOtherApps: true)
        var answered = false
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            guard !answered else { return }
            answered = true
            if a.suppressionButton?.state == .on && r == .alertFirstButtonReturn { self.trustUntil[client] = Date().addingTimeInterval(600) }
            done(r == .alertFirstButtonReturn ? nil : "The user declined this action.")
        }
        guard let w = app.frontBrowser(includePrivate: false)?.window else { return finish(a.runModal()) }
        a.beginSheetModal(for: w, completionHandler: finish)
        // Unanswered for 2 minutes (the user walked away, or the Mac locked meanwhile): take the sheet down and say why.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            guard !answered else { return }
            answered = true
            if a.window.sheetParent != nil { w.endSheet(a.window) }
            done("No one answered Tern's \"Allow \(name)?\" question within 2 minutes\(Vault.screenLocked() ? " — the Mac is locked" : "").")
        }
    }

    private func tab(_ args: [String: Any]) -> Tab? {
        if let id = (args["tab"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            return app.allTabs(includePrivate: false).first { $0.id == id || $0.id == "t" + id }
        }
        return app.frontBrowser(includePrivate: false)?.current
    }

    private func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int { min(hi, max(lo, v)) }

    private func line(_ t: Tab) -> String { "\(t.displayTitle) — \(t.url?.absoluteString ?? "")" }

    func callTool(_ name: String, args: [String: Any], done reply: @escaping (ToolResult) -> Void) {
        // Every call answers exactly once, and never hangs: a page dialog that stops the page is reported as soon as it opens,
        // and anything else stuck is cut off (no one may be at the Mac to notice — e.g. it is locked).
        var replied = false
        let target = tab(args)
        if name != "tabs_list" { target?.lastDriven = Date() }
        let done: (ToolResult) -> Void = { r in if !replied { replied = true; reply(r) } }
        if name != "handle_dialog", name != "tabs_list" {
            let started = Date()
            func watch() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard !replied else { return }
                    if let t = target, let d = t.dialog {
                        var r = ToolResult.text("\(name) is waiting on a page dialog in \(t.id): \(d.summary). The page is paused until it is answered — call handle_dialog (accept true/false).")
                        r.target = t.host; return done(r)
                    }
                    if Date().timeIntervalSince(started) > 90 { return done(.error("\(name) got no answer from the page in 90 s — try again, or reload the tab.")) }
                    watch()
                }
            }
            watch()
        }
        func needTab(_ f: @escaping (Tab) -> Void) {
            guard let t = tab(args) else { return done(.error(args["tab"] != nil ? "No tab \(args["tab"]!) — call tabs_list." : "No open tab. Use tab_open.")) }
            if let d = t.dialog, name != "handle_dialog" { return done(.error("Tab \(t.id) has a page dialog open: \(d.summary). Answer it first with handle_dialog.")) }
            f(t)
        }
        func js(_ t: Tab, _ fn: String, _ a: [String: Any], vendor: Bool = false, _ ok: @escaping (Any?) -> Void) {
            t.whenLoaded(timeout: 15) { _ in
                t.js(fn, a, vendor: vendor) { r in
                    switch r { case .success(let v): ok(v); case .failure(let e): done(.error(e.localizedDescription)) }
                }
            }
        }
        /// After an action, report where the tab is if it navigated.
        func settle(_ t: Tab, _ msg: String, before: URL?) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                t.whenLoaded(timeout: 12) { _ in
                    var s = msg
                    if t.url != before { s += "\n→ \(t.id) now at: \(self.line(t))" }
                    var r = ToolResult.text(s); r.target = t.host; done(r)
                }
            }
        }
        /// Real input needs the tab on screen, as a person would: bring it to the front and wait until it has loaded.
        func shown(_ t: Tab, _ f: @escaping (WKWebView) -> Void) {
            let wasShown = t.owner?.current === t && t.webView?.window != nil
            if !wasShown { t.owner?.reveal(t) }
            let wv = t.ensureWebView()
            t.whenLoaded(timeout: 15) { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + (wasShown ? 0 : 0.35)) {
                    guard wv.window != nil else { return done(.error("Tab \(t.id) is not on screen — call tab_select first.")) }
                    f(wv)
                }
            }
        }
        /// Screenshot pixels → web-view points.
        func point(_ t: Tab, _ xk: String, _ yk: String) -> CGPoint? {
            guard let x = num(xk), let y = num(yk) else { return nil }
            return toView(t, x, y)
        }
        func toView(_ t: Tab, _ x: Double, _ y: Double) -> CGPoint {
            let k = Double(shotScale[t.id] ?? 1), o = shotOrigin[t.id] ?? .zero
            return CGPoint(x: Double(o.x) + x * k, y: Double(o.y) + y * k)
        }
        /// Web-view points → pixels of the latest screenshot (to report back what the model sees).
        func toShot(_ t: Tab, _ p: CGPoint) -> String {
            let k = shotScale[t.id] ?? 1, o = shotOrigin[t.id] ?? .zero
            return "\(Int((p.x - o.x) / k)),\(Int((p.y - o.y) / k))"
        }
        /// What is under a point (in web-view points), as the page sees it.
        func under(_ t: Tab, _ wv: WKWebView, _ p: CGPoint, _ ok: @escaping (String) -> Void) {
            wv.evaluateJavaScript("[innerWidth, innerHeight]") { v, _ in
                let a = v as? [Double] ?? []
                let k = a.first.map { $0 / Double(max(1, wv.bounds.width)) } ?? 1
                if p.x < 0 || p.y < 0 || p.x > wv.bounds.width || p.y > wv.bounds.height { return ok("outside the visible page") }
                t.js("at", ["x": Double(p.x) * k, "y": Double(p.y) * k]) { r in ok((try? r.get() as? String) ?? "the page") }
            }
        }
        /// An element's centre (from page_snapshot ref or link text) in web-view points; scrolls it into view first.
        func centre(_ t: Tab, _ wv: WKWebView, _ ok: @escaping (CGPoint, [String: Any]) -> Void) {
            t.js("rectOf", ["ref": args["ref"] as? String ?? "", "text": args["text"] as? String ?? ""]) { r in
                switch r {
                case .failure(let e): done(.error(e.localizedDescription))
                case .success(let v):
                    let d = v as? [String: Any] ?? [:]
                    let k = Double(wv.bounds.width) / max(1, d["vw"] as? Double ?? Double(wv.bounds.width))
                    ok(CGPoint(x: (d["x"] as? Double ?? 0) * k, y: (d["y"] as? Double ?? 0) * k), d)
                }
            }
        }
        let num = { (k: String) -> Double? in (args[k] as? Double) ?? (args[k] as? Int).map { Double($0) } ?? (args[k] as? String).flatMap { Double($0) } }
        let n = { (k: String) -> Int? in (args[k] as? Int) ?? (args[k] as? Double).map { Int($0) } ?? (args[k] as? String).flatMap { Int($0) } }
        let b = { (k: String) -> Bool in (args[k] as? Bool) ?? ((args[k] as? String) == "true") }

        switch name {
        case "tabs_list":
            let wins = app.browsers.filter { !$0.isPrivate }
            if wins.allSatisfy({ $0.tabs.isEmpty }) { return done(.text("No tabs open.")) }
            var out: [String] = []
            let front = app.frontBrowser(includePrivate: false)
            for (i, w) in wins.enumerated() {
                if wins.count > 1 { out.append("Window \(i + 1)\(w === front ? " (front)" : ""):") }
                for t in w.tabs { out.append("\(t.id)\(t === w.current && w === front ? "*" : "") \(line(t))\(t.isAsleep ? " (sleeping)" : "")\(t.dialog.map { " (dialog open: \($0.summary) — handle_dialog)" } ?? "")\(t.pinned ? " (pinned)" : "")") }
            }
            done(.text(out.joined(separator: "\n")))

        case "page_read":
            needTab { t in
                let full = b("full"), offset = max(0, n("offset") ?? 0), maxc = min(max(500, n("max_chars") ?? 6000), 40000)
                let deliver: (String) -> Void = { md in
                    let chars = Array(md)
                    let start = min(offset, chars.count), end = min(chars.count, start + maxc)
                    var s = String(chars[start..<end])
                    if end < chars.count { s += "\n\n[… \(chars.count - end) more characters — page_read offset=\(end)]" }
                    if start == 0 { s = "tab \(t.id) · \(t.url?.absoluteString ?? "")\n\n" + s }
                    var r = ToolResult.text(s); r.target = t.host; done(r)
                }
                if offset > 0, let c = self.mdCache[t.id], c.url == t.url?.absoluteString, c.full == full { return deliver(c.text) }
                js(t, "markdown", ["full": full, "lean": true], vendor: true) { v in
                    var md = (v as? [String: Any])?["markdown"] as? String ?? ""
                    // Text inside frames (an Excel / Word document on SharePoint, embedded apps), which the page itself cannot see.
                    t.framesText { frames in
                        for f in frames where !md.contains(f.text) {
                            md += "\n\n--- inside a frame: \(f.title.isEmpty ? f.url : f.title + " · " + f.url) ---\n\n" + f.text
                        }
                        self.mdCache[t.id] = (t.url?.absoluteString ?? "", full, md)
                        deliver(md)
                    }
                }
            }

        case "page_snapshot":
            needTab { t in js(t, "snapshot", ["viewportOnly": b("viewport_only"), "maxItems": min(400, n("max_items") ?? 120)]) { v in
                var r = ToolResult.text("tab \(t.id) · " + ((v as? String) ?? "")); r.target = t.host; done(r) } }

        case "page_find":
            needTab { t in js(t, "find", ["text": args["text"] as? String ?? ""]) { v in done(.text((v as? String) ?? "")) } }

        case "screenshot":
            needTab { t in
                let maxW = min(1600, max(320, n("max_width") ?? 1000))
                // A zoom: part of the view (points), from `region` [x, y, w, h] of the latest screenshot or from an element ref.
                var zoom: CGRect? = nil
                if let r = args["region"] as? [Any] {
                    let v = r.compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
                    guard v.count == 4, v[2] > 0, v[3] > 0 else { return done(.error("region is [x, y, width, height] in pixels of the latest screenshot")) }
                    let a = toView(t, v[0], v[1]), z = toView(t, v[0] + v[2], v[1] + v[3])
                    zoom = CGRect(x: a.x, y: a.y, width: z.x - a.x, height: z.y - a.y)
                }
                let finish: (CGImage?) -> Void = { full in
                    guard let img = full else { return done(.error("Could not capture the tab.")) }
                    let origin = zoom?.origin ?? .zero, viewW = zoom?.width ?? t.webView?.bounds.width ?? 0
                    var s = Snap.scaled(img, maxWidth: maxW)
                    var note = "\(t.id) \(s.width)×\(s.height)\(zoom != nil ? " zoom of the page at \(Int(origin.x)),\(Int(origin.y)) (\(Int(viewW)) pt wide)" : "") — \(self.line(t))"
                    if !b("full_page"), s.width > 0, viewW > 0 {
                        self.shotScale[t.id] = viewW / CGFloat(s.width)
                        self.shotOrigin[t.id] = origin
                        self.shotSize[t.id] = CGSize(width: s.width, height: s.height)
                        if self.hands { note += "\nMouse & keyboard mode: mouse_click x,y = pixels in this image\(zoom != nil ? " (this zoom)" : "")." }
                    }
                    if b("grid") { s = Snap.grid(s) }
                    guard let d = Snap.jpeg(s, quality: 0.6) else { return done(.error("Could not encode the image.")) }
                    var r = ToolResult.image(d.base64EncodedString(), mime: "image/jpeg", note: note); r.target = t.host; done(r)
                }
                let take = {
                    t.whenLoaded(timeout: 15) { _ in
                        if b("full_page") && zoom == nil { Snap.fullPage(t, maxPoints: 12000, done: finish) }
                        else if let wv = t.webView, let z = zoom {
                            let r = z.intersection(wv.bounds)
                            guard !r.isNull, r.width >= 4, r.height >= 4 else { return done(.error("That region is outside the visible page.")) }
                            zoom = r
                            // Up to 4× the page's size, so small pictures come out sharp.
                            Snap.visible(wv, rect: r, width: min(CGFloat(maxW), r.width * 4), done: finish)
                        }
                        else if let wv = t.webView { Snap.visible(wv, done: finish) } else { finish(nil) }
                    }
                }
                guard let ref = args["ref"] as? String, !ref.isEmpty, zoom == nil else { return take() }
                js(t, "rectOf", ["ref": ref, "text": ""]) { v in
                    let d = v as? [String: Any] ?? [:]
                    let vw = d["vw"] as? Double ?? 0, W = Double(t.webView?.bounds.width ?? 0)
                    let k = vw > 0 ? W / vw : 1, pad = 8.0
                    zoom = CGRect(x: ((d["l"] as? Double ?? 0) - pad) * k, y: ((d["t"] as? Double ?? 0) - pad) * k,
                                  width: ((d["w"] as? Double ?? 0) + 2 * pad) * k, height: ((d["h"] as? Double ?? 0) + 2 * pad) * k)
                    take()
                }
            }

        case "history_search":
            let items = History.shared.search(args["query"] as? String ?? "", limit: min(100, n("limit") ?? 20))
            done(.text(items.isEmpty ? "No matches." : items.map { "\($0.title.isEmpty ? "(untitled)" : $0.title) — \($0.url)" }.joined(separator: "\n")))

        case "favorites_list":
            var out: [String] = []
            func walk(_ l: [Favorite], _ d: Int) { for f in l { out.append(String(repeating: "  ", count: d) + (f.isFolder ? "📁 \(f.title)" : "\(f.title) — \(f.url ?? "")")); if let c = f.children { walk(c, d + 1) } } }
            walk(Store.shared.favorites, 0)
            done(.text(out.isEmpty ? "No favorites." : out.joined(separator: "\n")))

        case "tab_open":
            guard let u = AddressInput.resolve(args["url"] as? String ?? "", engine: Store.shared.engine) else { return done(.error("Not a URL")) }
            let w = app.frontBrowser(includePrivate: false) ?? app.newWindow(isPrivate: false, blank: true)
            let t = w.addTab(url: u, background: b("background"), after: w.current)
            t.ensureWebView()
            t.whenLoaded(timeout: 20) { _ in var r = ToolResult.text("opened \(t.id): \(self.line(t))"); r.target = u.host ?? ""; done(r) }

        case "tab_select":
            needTab { t in t.owner?.reveal(t); t.owner?.window?.makeKeyAndOrderFront(nil); done(.text("selected \(t.id): \(self.line(t))")) }

        case "tab_close":
            needTab { t in t.owner?.close(t); done(.text("closed \(t.id)")) }

        case "navigate":
            needTab { t in
                let before = t.url
                let wv = t.ensureWebView()
                if let s = args["url"] as? String, !s.isEmpty {
                    guard let u = AddressInput.resolve(s, engine: Store.shared.engine) else { return done(.error("Not a URL")) }
                    t.load(u)
                } else {
                    switch args["action"] as? String ?? "" {
                    case "back": guard wv.canGoBack else { return done(.error("No page to go back to")) }; wv.goBack()
                    case "forward": guard wv.canGoForward else { return done(.error("No page to go forward to")) }; wv.goForward()
                    case "reload": wv.reload()
                    default: return done(.error("Give url or action"))
                    }
                }
                settle(t, "ok", before: (args["action"] as? String) == "reload" ? nil : before)
            }

        case "click":
            needTab { t in
                guard args["ref"] != nil || args["text"] != nil else { return done(.error("Give ref or text")) }
                let before = t.url
                if self.hands {
                    return shown(t) { wv in centre(t, wv) { p, d in
                        NativeInput.click(wv, at: p) {
                            var c = (d["covered"] as? String).flatMap { $0.isEmpty ? nil : " — it was covered by \($0), which got the click" } ?? ""
                            if c.isEmpty, (d["through"] as? Int ?? 0) > 0 { c = " (through a see-through layer that lay over it)" }
                            t.js("uncover") { _ in settle(t, "clicked \(d["ref"] ?? "") \(d["what"] ?? "") with the mouse\(c)", before: before) }
                        }
                    } }
                }
                js(t, "click", ["ref": args["ref"] as? String ?? "", "text": args["text"] as? String ?? ""]) { v in settle(t, (v as? String) ?? "clicked", before: before) }
            }

        case "type":
            needTab { t in
                let before = t.url
                let plain: () -> Void = {
                    if self.hands {
                        let text = args["text"] as? String ?? "", ref = args["ref"] as? String ?? ""
                        return shown(t) { wv in centre(t, wv) { p, _ in
                            NativeInput.click(wv, at: p) {
                                t.js("uncover") { _ in }
                                js(t, "prepareType", ["ref": ref, "append": b("append")]) { v in
                                    let wasEmpty = (v as? [String: Any])?["empty"] as? Bool ?? true
                                    let after: () -> Void = {
                                        let msg = "typed into \(ref) with the keyboard"
                                        if b("submit") { NativeInput.press(wv, "Enter") { _ in settle(t, msg + " and pressed Enter", before: before) } }
                                        else { done(.text(msg)) }
                                    }
                                    if text.isEmpty && !b("append") && !wasEmpty { NativeInput.press(wv, "Backspace") { _ in after() } }
                                    else { NativeInput.type(wv, text, done: after) }
                                }
                            }
                        } }
                    }
                    js(t, "type", ["ref": args["ref"] as? String ?? "", "text": args["text"] as? String ?? "", "submit": b("submit"), "append": b("append")]) { v in
                        if b("submit") { settle(t, (v as? String) ?? "typed", before: before) } else { done(.text((v as? String) ?? "typed")) }
                    }
                }
                let ref = args["ref"] as? String ?? ""
                guard !ref.isEmpty else { return plain() }
                // Code editors (Monaco, CodeMirror, Ace) get the text pasted, exactly as written (see EditorPaste).
                t.js("focusEditor", ["ref": ref]) { r in
                    if case .success(let v) = r, let d = v as? [String: Any], d["editor"] as? Bool == true {
                        return shown(t) { wv in EditorPaste.run(wv, t, ref: ref, text: args["text"] as? String ?? "", append: b("append"), info: d) { done(.text($0)) } }
                    }
                    // Rich-text boxes (TikTok captions, post composers) get a real paste, so the app's own state takes the text.
                    if case .success(let v) = r, let d = v as? [String: Any], d["rich"] as? Bool == true, let text = args["text"] as? String, !text.isEmpty {
                        return shown(t) { wv in EditorPaste.rich(wv, t, ref: ref, text: text, append: b("append"), fallback: plain) { msg in
                            if b("submit") { NativeInput.press(wv, "Enter") { _ in settle(t, msg + " and pressed Enter", before: before) } } else { done(.text(msg)) }
                        } }
                    }
                    plain()
                }
            }

        case "select_option":
            needTab { t in js(t, "select", ["ref": args["ref"] as? String ?? "", "value": "\(args["value"] ?? "")"]) { v in done(.text((v as? String) ?? "selected")) } }

        case "press_key":
            needTab { t in
                let before = t.url
                if self.hands {
                    let key = args["key"] as? String ?? "Enter"
                    return shown(t) { wv in
                        let go = { NativeInput.press(wv, key) { ok in ok ? settle(t, "pressed \(key)", before: before) : done(.error("Unknown key \(key) — use names like Enter, Tab, Escape, ArrowDown, a, Shift+Tab")) } }
                        if let r = args["ref"] as? String, !r.isEmpty { js(t, "prepareType", ["ref": r, "append": true]) { _ in go() } } else { go() }
                    }
                }
                js(t, "press", ["key": args["key"] as? String ?? "Enter", "ref": args["ref"] as? String ?? ""]) { v in settle(t, (v as? String) ?? "pressed", before: before) }
            }

        case "scroll":
            needTab { t in js(t, "scroll", ["to": args["to"] as? String ?? "", "dy": n("dy") ?? 0]) { v in done(.text((v as? String) ?? "scrolled")) } }

        case "mouse_click" where args["points"] != nil:
            needTab { t in
                let raw = args["points"] as? [Any] ?? []
                let ps: [CGPoint] = raw.compactMap { e in
                    let v = (e as? [Any] ?? []).compactMap { ($0 as? Double) ?? ($0 as? Int).map(Double.init) }
                    return v.count == 2 ? toView(t, v[0], v[1]) : nil
                }
                guard !ps.isEmpty, ps.count == raw.count, ps.count <= 40 else { return done(.error("points is a list of [x, y] pairs (at most 40), pixels of the latest screenshot")) }
                let before = t.url
                shown(t) { wv in
                    NativeInput.clicks(wv, at: ps, mods: NativeInput.mods(args["modifiers"] as? [String] ?? [])) {
                        settle(t, "clicked \(ps.count) points: " + ps.map { toShot(t, $0) }.joined(separator: " "), before: before)
                    }
                }
            }

        case "mouse_click" where (n("hold_ms") ?? 0) > 0:
            needTab { t in
                guard let p = point(t, "x", "y") else { return done(.error("Give x and y")) }
                let ms = self.clamp(n("hold_ms") ?? 800, 100, 10000)
                shown(t) { wv in under(t, wv, p) { what in
                    NativeInput.hold(wv, at: p) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(ms) / 1000) {
                            // Look while the button is still down: press-and-hold buttons often show something only then.
                            self.sameView(wv, t) { img in
                                NativeInput.release(wv, at: p) {
                                    let msg = "held \(what) for \(ms) ms, then released. The screenshot was taken while it was held (same view as your last screenshot, so x,y still match)."
                                    guard let s = img else { return done(.text(msg)) }
                                    guard let d = Snap.jpeg(s, quality: 0.6) else { return done(.text(msg)) }
                                    var r = ToolResult.image(d.base64EncodedString(), mime: "image/jpeg", note: msg); r.target = t.host; done(r)
                                }
                            }
                        }
                    }
                } }
            }

        case "mouse_click", "mouse_move":
            needTab { t in
                guard let p = point(t, "x", "y") else { return done(.error("Give x and y")) }
                let before = t.url
                shown(t) { wv in under(t, wv, p) { what in
                    if name == "mouse_move" { return NativeInput.move(wv, to: p) { done(.text("pointer over \(what)")) } }
                    let count = self.clamp(n("clicks") ?? 1, 1, 3), right = (args["button"] as? String) == "right"
                    let mods = NativeInput.mods(args["modifiers"] as? [String] ?? [])
                    NativeInput.click(wv, at: p, count: count, right: right, mods: mods) {
                        settle(t, "\(right ? "right-" : count == 2 ? "double-" : "")clicked at \(Int(num("x") ?? 0)),\(Int(num("y") ?? 0)) on \(what)", before: before)
                    }
                } }
            }

        case "mouse_drag":
            needTab { t in
                guard let a = point(t, "x", "y"), let z = point(t, "to_x", "to_y") else { return done(.error("Give x, y, to_x and to_y")) }
                let before = t.url
                shown(t) { wv in under(t, wv, a) { what in
                    NativeInput.drag(wv, from: a, to: z, steps: n("steps") ?? 12) { settle(t, "dragged \(what) to \(Int(num("to_x") ?? 0)),\(Int(num("to_y") ?? 0))", before: before) }
                } }
            }

        case "mouse_scroll":
            needTab { t in
                shown(t) { wv in
                    let p = point(t, "x", "y") ?? CGPoint(x: wv.bounds.midX, y: wv.bounds.midY)
                    let dy = n("dy") ?? (args["dx"] == nil ? 400 : 0), dx = n("dx") ?? 0
                    NativeInput.scroll(wv, at: p, dx: dx, dy: dy) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            js(t, "scroll", ["to": "", "dy": 0, "report": true]) { v in done(.text("scrolled at \(toShot(t, p)) — page \((v as? String) ?? "")")) }
                        }
                    }
                }
            }

        case "keyboard_type":
            needTab { t in
                let before = t.url
                let text = args["text"] as? String ?? ""
                shown(t) { wv in NativeInput.type(wv, text) { text.contains("\n") ? settle(t, "typed \(text.count) characters", before: before) : done(.text("typed \(text.count) characters")) } }
            }

        case "wait_for":
            needTab { t in
                let text = args["text"] as? String ?? "", sel = args["selector"] as? String ?? "", part = args["url"] as? String ?? "", gone = b("gone")
                let plain = text.isEmpty && sel.isEmpty && part.isEmpty
                let limit = Double(self.clamp(n("ms") ?? (plain ? 1000 : 15000), 0, 45000)) / 1000
                let started = Date()
                if plain { DispatchQueue.main.asyncAfter(deadline: .now() + limit) { done(.text("waited \(Int(limit * 1000)) ms")) }; return }
                let want = ([text.isEmpty ? nil : "“\(text)”", sel.isEmpty ? nil : sel].compactMap { $0 }.map { $0 + (gone ? " gone" : " visible") } + (part.isEmpty ? [] : ["address with \(part)"])).joined(separator: ", ")
                // Polled from here, not inside the page: a page load would end a script that waits, and hidden pages slow their timers down.
                func look(_ pause: Double) {
                    guard !replied else { return }
                    let next = {
                        if Date().timeIntervalSince(started) >= limit { return done(.error("Not within \(limit) s: \(want). \(t.id) is at: \(self.line(t))")) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + pause) { look(min(0.25, pause * 2)) }
                    }
                    let met = { var r = ToolResult.text("\(want) — after \(String(format: "%.1f", Date().timeIntervalSince(started))) s\n\(t.id): \(self.line(t))"); r.target = t.host; done(r) }
                    guard part.isEmpty || (t.webView?.url ?? t.url)?.absoluteString.contains(part) == true else { return next() }
                    if text.isEmpty && sel.isEmpty { return met() }
                    t.js("check", ["text": text, "selector": sel, "gone": gone]) { r in
                        guard case .success(let v) = r, let d = v as? [String: Any] else { return next() }   // between two pages
                        if let e = d["error"] as? String { return done(.error(e)) }
                        d["ok"] as? Bool == true ? met() : next()
                    }
                }
                look(0.05)
            }

        case "fill_form":
            needTab { t in
                let fields = (args["fields"] as? [[String: Any]] ?? []).map { ["ref": "\($0["ref"] ?? "")", "value": "\($0["value"] ?? "")"] }
                guard !fields.isEmpty, fields.count <= 100 else { return done(.error("fields is a list of {ref, value} (1 to 100)")) }
                js(t, "fillForm", ["fields": fields]) { v in
                    let d = v as? [String: Any] ?? [:], errors = d["errors"] as? [String] ?? [], filled = d["filled"] as? Int ?? 0
                    let submit = args["submit"] as? String ?? ""
                    if !errors.isEmpty { return done(.error("Filled \(filled) of \(fields.count)\(submit.isEmpty ? "" : "; not submitted"):\n" + errors.joined(separator: "\n"))) }
                    let msg = "filled \(filled) field\(filled == 1 ? "" : "s")"
                    guard !submit.isEmpty else { var r = ToolResult.text(msg); r.target = t.host; return done(r) }
                    self.callTool("click", args: ["tab": t.id, "ref": submit]) { r in
                        var out = r.isError ? ToolResult.error("\(msg), but the submit click failed: \(r.text)") : .text("\(msg), \(r.text)")
                        out.target = t.host; done(out)
                    }
                }
            }

        case "page_extract":
            needTab { t in
                guard let f = args["fields"] as? [String: Any], !f.isEmpty else { return done(.error("fields is an object: name → CSS selector")) }
                js(t, "extract", ["rows": args["rows"] as? String ?? "", "fields": f.mapValues { "\($0)" }, "limit": self.clamp(n("limit") ?? 100, 1, 1000)]) { v in
                    var r = ToolResult.text((v as? String) ?? ""); r.target = t.host; done(r)
                }
            }

        case "page_requests":
            needTab { t in js(t, "requests", ["filter": args["filter"] as? String ?? "", "type": args["type"] as? String ?? "", "limit": self.clamp(n("limit") ?? 50, 1, 250)]) { v in
                var r = ToolResult.text((v as? String) ?? ""); r.target = t.host; done(r) } }

        case "export_markdown":
            needTab { t in
                Markdown.of(t, full: b("full")) { r in
                    switch r {
                    case .failure(let e): done(.error(e.localizedDescription))
                    case .success(let md):
                        let u = Store.shared.unique(Markdown.fileName(t.displayTitle), in: Store.shared.downloads)
                        do { try md.write(to: u, atomically: true, encoding: .utf8); done(.text("saved \(u.path) (\(md.count) chars)")) }
                        catch { done(.error(error.localizedDescription)) }
                    }
                }
            }

        case "element_info":
            needTab { t in js(t, "elementInfo", ["ref": args["ref"] as? String ?? ""]) { v in var r = ToolResult.text((v as? String) ?? ""); r.target = t.host; done(r) } }

        case "script_list":
            done(.text(Scripts.shared.listText()))

        case "script_save":
            let code = args["code"] as? String ?? ""
            guard !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return done(.error("Give code")) }
            let id = (args["id"] as? String).flatMap { Scripts.shared.get($0) != nil ? $0 : nil }
            var s = UserScript(name: args["name"] as? String ?? "Script", about: args["about"] as? String ?? "", match: args["match"] as? String ?? "",
                               trigger: args["trigger"] as? String ?? "manual", everyMinutes: Double(n("every_minutes") ?? 15), code: code)
            if let id = id { s.id = id }
            s = Scripts.shared.upsert(s)
            app.frontBrowser(includePrivate: false)?.agent?.scriptsChanged(highlight: s.id)
            done(.text("saved \(s.id) “\(s.name)” for \(s.match), \(s.schedule). It is \(s.enabled ? "ON" : "OFF — tell the user to switch it on in the Scripts list (⚡ in the agent panel), or click Run to try it once")."))

        case "upload_file":
            needTab { t in
                let paths = (args["paths"] as? [String]) ?? (args["paths"] as? String).map { [$0] } ?? []
                guard !paths.isEmpty else { return done(.error("Give paths")) }
                if let bad = paths.lazy.compactMap({ TernTools.uploadProblem($0) }).first { return done(.error(bad)) }
                let urls = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
                let mark = UUID().uuidString.prefix(8).lowercased()
                js(t, "fileTarget", ["ref": args["ref"] as? String ?? "", "mark": String(mark)]) { v in
                    let d = v as? [String: Any] ?? [:]
                    guard d["found"] as? Bool == true else { return done(.error("No file input on this page — open the site's upload page first (some sites put it inside an iframe)")) }
                    t.pendingUpload = (urls, Date())
                    // Some pages (Facebook) open the picker a second or more after the click, so wait for runOpenPanel to take the files.
                    let report: (String, Bool) -> Void = { how, ok in
                        if !ok { t.pendingUpload = nil; return done(.error("The page did not open its file picker (\(how)). Try the ref of the visible upload button.")) }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                            js(t, "fileCount", ["mark": String(mark)]) { v in
                                let names = v as? [String] ?? []
                                var r = ToolResult.text(names.isEmpty ? "files handed to the page's picker (\(how)); the field reports none yet — check the page" : "uploaded into the file field (\(how)): \(names.joined(separator: ", "))"); r.target = t.host; done(r)
                            }
                        }
                    }
                    // evaluateJavaScript runs as a user gesture, so the page's own file input may open its picker; runOpenPanel then hands over the files.
                    t.ensureWebView().evaluateJavaScript("(() => { const i = document.querySelector('[data-tern-upload=\"\(mark)\"]'); if (!i) return false; i.click(); return true })()") { _, _ in
                        waitForPicker(t, seconds: 1.5) { ok in
                            if ok { return report("file input", true) }
                            // Fallback: a real click on the upload button.
                            guard args["ref"] != nil else { return waitForPicker(t, seconds: 6.5) { report("file input", $0) } }
                            shown(t) { wv in centre(t, wv) { p, _ in NativeInput.click(wv, at: p) { t.js("uncover") { _ in }; waitForPicker(t, seconds: 8) { report("real click", $0) } } } }
                        }
                    }
                }
            }

        case "handle_dialog":
            needTab { t in
                guard let d = t.dialog else { return done(.text("No dialog is open in \(t.id).")) }
                let accept = args["accept"] == nil ? true : b("accept")
                let text = args["text"] as? String
                d.respond?(accept, d.kind == "prompt" ? text : nil)
                settle(t, "\(accept ? "accepted" : "dismissed") \(d.summary)\(d.kind == "prompt" && accept ? " with “\(text ?? d.defaultText ?? "")”" : "")", before: t.url)
            }

        case "run_js":
            needTab { t in
                let code = args["code"] as? String ?? ""
                t.whenLoaded(timeout: 15) { _ in
                    t.ensureWebView().callAsyncJavaScript(code, arguments: [:], in: nil, in: Web.shared.world) { r in
                        switch r {
                        case .failure(let e): done(.error(Web.jsError(e).localizedDescription))
                        case .success(let v):
                            let s: String
                            if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) { s = String(decoding: d, as: UTF8.self) }
                            else { s = "\(v)" }
                            done(.text(String(s.prefix(10000))))
                        }
                    }
                }
            }

        default: done(.error("Unknown tool \(name)"))
        }
    }
}

/// Calls back true once the tab's runOpenPanel has taken the pending upload, or false after `seconds`.
func waitForPicker(_ t: Tab, seconds: Double, _ cb: @escaping (Bool) -> Void) {
    let end = Date().addingTimeInterval(seconds)
    func tick() {
        if t.pendingUpload == nil { return cb(true) }
        if Date() >= end { return cb(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { tick() }
    }
    tick()
}
