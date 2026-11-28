import AppKit
import WebKit

/// Implements the MCP tools on top of the open windows. Private windows are never visible to AI clients.
final class Automation: MCPHost {
    unowned let app: AppDelegate
    var serverVersion: String { appVersion }
    private(set) var activity: [ActivityEntry] = []
    private var mdCache: [String: (url: String, full: Bool, text: String)] = [:]
    private var trustUntil: [String: Date] = [:]

    init(app: AppDelegate) { self.app = app }

    func logActivity(_ e: ActivityEntry) {
        activity.append(e)
        if activity.count > 300 { activity.removeFirst(activity.count - 300) }
        NotificationCenter.default.post(name: .ternActivity, object: nil)
    }

    func confirmTool(_ name: String, args: [String: Any], client: String, done: @escaping (Bool) -> Void) {
        if let u = trustUntil[client], u > Date() { return done(true) }
        let t = tab(args)
        let what = ([args["url"], args["ref"], args["text"], args["key"], args["action"]].compactMap { $0 as? String }).map { "“\($0.prefix(80))”" }.joined(separator: " ")
        let a = NSAlert()
        a.messageText = "\(client) wants to use \(name)"
        a.informativeText = "\(what)\(t.map { "\non \($0.displayTitle) — \($0.host)" } ?? "")"
        a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Deny")
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Allow everything from \(client) for 10 minutes"
        NSApp.activate(ignoringOtherApps: true)
        let finish: (NSApplication.ModalResponse) -> Void = { r in
            if a.suppressionButton?.state == .on && r == .alertFirstButtonReturn { self.trustUntil[client] = Date().addingTimeInterval(600) }
            done(r == .alertFirstButtonReturn)
        }
        if let w = app.frontBrowser(includePrivate: false)?.window { a.beginSheetModal(for: w, completionHandler: finish) } else { finish(a.runModal()) }
    }

    private func tab(_ args: [String: Any]) -> Tab? {
        if let id = (args["tab"] as? String)?.trimmingCharacters(in: .whitespaces), !id.isEmpty {
            return app.allTabs(includePrivate: false).first { $0.id == id || $0.id == "t" + id }
        }
        return app.frontBrowser(includePrivate: false)?.current
    }

    private func line(_ t: Tab) -> String { "\(t.displayTitle) — \(t.url?.absoluteString ?? "")" }

    func callTool(_ name: String, args: [String: Any], done: @escaping (ToolResult) -> Void) {
        func needTab(_ f: @escaping (Tab) -> Void) {
            guard let t = tab(args) else { return done(.error(args["tab"] != nil ? "No tab \(args["tab"]!) — call tabs_list." : "No open tab. Use tab_open.")) }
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
                for t in w.tabs { out.append("\(t.id)\(t === w.current && w === front ? "*" : "") \(line(t))\(t.isAsleep ? " (sleeping)" : "")\(t.pinned ? " (pinned)" : "")") }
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
                    let md = (v as? [String: Any])?["markdown"] as? String ?? ""
                    self.mdCache[t.id] = (t.url?.absoluteString ?? "", full, md)
                    deliver(md)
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
                let finish: (CGImage?) -> Void = { img in
                    guard let img = img else { return done(.error("Could not capture the tab.")) }
                    let s = Snap.scaled(img, maxWidth: maxW)
                    guard let d = Snap.jpeg(s, quality: 0.6) else { return done(.error("Could not encode the image.")) }
                    var r = ToolResult.image(d.base64EncodedString(), mime: "image/jpeg", note: "\(t.id) \(s.width)×\(s.height) — \(self.line(t))"); r.target = t.host; done(r)
                }
                t.whenLoaded(timeout: 15) { _ in
                    if b("full_page") { Snap.fullPage(t, maxPoints: 12000, done: finish) }
                    else if let wv = t.webView { Snap.visible(wv, done: finish) } else { finish(nil) }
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
                js(t, "click", ["ref": args["ref"] as? String ?? "", "text": args["text"] as? String ?? ""]) { v in settle(t, (v as? String) ?? "clicked", before: before) }
            }

        case "type":
            needTab { t in
                let before = t.url
                js(t, "type", ["ref": args["ref"] as? String ?? "", "text": args["text"] as? String ?? "", "submit": b("submit"), "append": b("append")]) { v in
                    if b("submit") { settle(t, (v as? String) ?? "typed", before: before) } else { done(.text((v as? String) ?? "typed")) }
                }
            }

        case "select_option":
            needTab { t in js(t, "select", ["ref": args["ref"] as? String ?? "", "value": "\(args["value"] ?? "")"]) { v in done(.text((v as? String) ?? "selected")) } }

        case "press_key":
            needTab { t in
                let before = t.url
                js(t, "press", ["key": args["key"] as? String ?? "Enter", "ref": args["ref"] as? String ?? ""]) { v in settle(t, (v as? String) ?? "pressed", before: before) }
            }

        case "scroll":
            needTab { t in js(t, "scroll", ["to": args["to"] as? String ?? "", "dy": n("dy") ?? 0]) { v in done(.text((v as? String) ?? "scrolled")) } }

        case "wait_for":
            needTab { t in js(t, "waitFor", ["text": args["text"] as? String ?? "", "ms": n("ms") ?? 0]) { v in done(.text((v as? String) ?? "ok")) } }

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
