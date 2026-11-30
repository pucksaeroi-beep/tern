import AppKit
import WebKit

/// TERN_SCRIPT=steps.json runs scripted steps (for screenshots and smoke tests), then quits.
/// Steps: {"size":[w,h]} {"open":url} {"newtab":url} {"select":n} {"wait":ms} {"load":true} {"do":action} {"eval":js}
///        {"theme":"light|dark"} {"type":text} {"tool":name,"args":{…},"save":jpg} {"shot":path,"window":"browser|wallet|settings|auth"} {"log":js}
final class ScriptRunner {
    unowned let app: AppDelegate
    let steps: [[String: Any]]
    var i = 0

    init(app: AppDelegate, path: String) {
        self.app = app
        let d = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        steps = (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["TERN_SCRIPT_TIMEOUT"] ?? "") ?? 120)) { print("script timeout"); exit(3) }
    }

    var w: BrowserWindowController? { app.frontBrowser(includePrivate: true) }

    func run() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.next() } }

    func next() {
        guard i < steps.count else { print("script done"); app.saveSessionNow(); exit(0) }
        let s = steps[i]; i += 1
        let go = { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { self.next() } }
        if let sz = s["size"] as? [Double], let win = w?.window {
            win.setFrame(NSRect(x: 40, y: 80, width: sz[0], height: sz[1]), display: true); w?.layoutAll(); return go()
        }
        if let u = s["open"] as? String { w?.navigate(to: URL(string: u)!); return go() }
        if let u = s["newtab"] as? String { w?.openTab(URL(string: u)!, background: s["background"] as? Bool ?? false, after: nil); return go() }
        if let n = s["select"] as? Int { w?.select(n); return go() }
        if let ms = s["wait"] as? Double { DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) { self.next() }; return }
        if s["load"] != nil { w?.current?.whenLoaded(timeout: 25) { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.next() } }; return }
        if let t = s["theme"] as? String {
            NSApp.appearance = NSAppearance(named: t == "dark" ? .darkAqua : .aqua)
            for b in app.browsers { b.window?.appearance = NSApp.appearance; b.root.needsDisplay = true }
            return go()
        }
        if let t = s["type"] as? String { w?.toolbar.address.focus(); w?.toolbar.address.field.currentEditor()?.insertText(t); return go() }
        if let js = s["eval"] as? String {
            w?.current?.webView?.evaluateJavaScript(js) { r, e in print("eval →", r ?? e?.localizedDescription ?? "nil"); go() }; return
        }
        if let js = s["log"] as? String {
            w?.current?.webView?.callAsyncJavaScript(js, arguments: [:], in: nil, in: Web.shared.world) { r in print("log →", (try? r.get()).flatMap { $0 } ?? "\(r)"); go() }; return
        }
        if let name = s["tool"] as? String {
            app.automation.callTool(name, args: s["args"] as? [String: Any] ?? [:]) { r in
                print("tool \(name) →", r.isError ? "ERROR " : "", r.text.replacingOccurrences(of: "\n", with: " ⏎ ").prefix(600))
                if let p = s["save"] as? String, let d = r.content.first(where: { $0["type"] as? String == "image" })?["data"] as? String, let data = Data(base64Encoded: d) { try? data.write(to: URL(fileURLWithPath: p)) }
                go()
            }
            return
        }
        if let a = s["do"] as? String { act(a, s); return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() } }
        if let p = s["shot"] as? String {
            let which = s["window"] as? String ?? "browser"
            let win: NSWindow? = which == "browser" ? w?.window : which == "peek" ? TabPeek.shared.panel : which == "codes" ? w?.codes.view.window : which == "favpop" ? w?.favPopover.view.window : which == "favorites" ? NSApp.windows.first { $0.title == "Favorites" && $0.isVisible } : NSApp.windows.first { $0.title.contains(which == "settings" ? "Settings" : "Passwords") && $0.isVisible }
            guard let target = win else { print("no window for shot"); return go() }
            Shooter.shot(target) { img in
                if let img = img, let d = Snap.png(img) { try? d.write(to: URL(fileURLWithPath: p)); print("shot", p, img.width, img.height) }
                go()
            }
            return
        }
        go()
    }

    func act(_ a: String, _ s: [String: Any]) {
        switch a {
        case "agent": w?.toggleAgent()
        case "wallet": app.showWallet()
        case "auth": app.showAuthenticator()
        case "settings": app.showSettings()
        case "settings-ai": app.showAISettings()
        case "settings-agent": app.showSettings(); app.settingsTab("Agent")
        case "find": w?.showFind(); if let q = s["text"] as? String { w?.findBar?.field.stringValue = q; w?.findBar?.search() }
        case "codes": w?.showCodes(nil)
        case "collapse": w?.toggleCollapse()
        case "expandpeek": w?.setPeeking(true)
        case "hovernew": w?.sidebar.footer.hover = true
        case "peek":
            if let sb = w?.sidebar, let c = sb.table.view(atColumn: 0, row: s["row"] as? Int ?? 0, makeIfNecessary: false) as? TabCell { c.mouseEntered(with: NSEvent()) }
        case "private": app.newWindow(isPrivate: true)
        case "info": w?.info(s["text"] as? String ?? "", icon: s["icon"] as? String ?? "info.circle", buttons: [("Save", {}), ("Never for this site", {})], autoHide: nil)
        case "suggest": if let q = s["text"] as? String { w?.toolbar.address.focus(); w?.toolbar.address.field.stringValue = q; w?.toolbar.address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }
        case "policy": app.applyTabPolicy()
        case "agent-demo":
            if let p = w?.agent { p.demo(s["q"] as? String ?? "", answer: s["a"] as? String ?? "", tools: s["tools"] as? [String] ?? []) }
        case "vault-login": Vault.shared.update { $0.save(host: s["host"] as? String ?? "", username: s["user"] as? String ?? "", password: s["pass"] as? String ?? "") }
        case "script-on": Scripts.shared.setEnabled(s["id"] as? String ?? "", s["on"] as? Bool ?? true)
        case "agent-eval": w?.agent?.evalJS(s["js"] as? String ?? "")
        case "agent-width": Store.shared.settings.agentWidth = s["value"] as? Double ?? 400; w?.layoutAll()
        case "script-demo":
            var sc = UserScript(name: s["name"] as? String ?? "Stay signed in", about: s["about"] as? String ?? "", match: s["match"] as? String ?? "example.com",
                                trigger: s["trigger"] as? String ?? "load", everyMinutes: s["every"] as? Double ?? 15, code: s["code"] as? String ?? "return 'ok'")
            sc = Scripts.shared.upsert(sc)
            if s["on"] as? Bool == true { Scripts.shared.setEnabled(sc.id, true) }
        case "agent-ask": w?.agent?.ask(s["q"] as? String ?? "", act: s["act"] as? Bool ?? false)
        case "fullpage": w?.screenshotFullPage()
        case "markdown":
            if let t = w?.current, let out = s["path"] as? String {
                Markdown.of(t, full: false) { r in if case .success(let md) = r { try? md.write(toFile: out, atomically: true, encoding: .utf8); print("markdown", md.count) } else { print("markdown failed", r) } }
            }
        case "record":
            w?.recordTab()
            DispatchQueue.main.asyncAfter(deadline: .now() + (s["seconds"] as? Double ?? 2)) { self.w?.stopRecording() }
        case "scroll-record": w?.recordScroll()
        case "find-next": w?.findBar?.findNext()
        case "find-count": print("find-count", w?.findBar?.count.stringValue ?? "-")
        case "fav-star": w?.toggleFavorite()
        case "fav-folder":
            // pick a folder in the open star popover by its title
            w?.favPopover.pick(folder: s["title"] as? String ?? "", newName: s["new"] as? String)
        case "fav-close": w?.favPopover.popover.performClose(nil)
        case "fav-drag":
            // drag bar item `from` to the left/middle/right of bar item `to` ("at": "before|into|after")
            if let bar = w?.favbar, let from = s["from"] as? Int, let to = s["to"] as? Int {
                let f = bar.buttonFrame(to), at = s["at"] as? String ?? "before"
                let x = at == "into" ? f.midX : at == "after" ? f.maxX - 2 : f.minX + 2
                print("fav-drag", bar.scriptDrop(from: from, x: x, show: s["show"] as? Bool ?? false))
            }
        case "fav-dump": print("favs", Store.shared.favorites.map { $0.isFolder ? "[\($0.title): \(($0.children ?? []).map { $0.title }.joined(separator: ", "))]" : $0.title }.joined(separator: " | "))
        case "favorites": app.showFavorites()
        default: print("unknown action", a)
        }
    }
}

/// Window screenshots without Screen Recording permission: draw the window's views, then paint each web view's own snapshot on top.
enum Shooter {
    static func shot(_ win: NSWindow, done: @escaping (CGImage?) -> Void) {
        guard let frameView = win.contentView?.superview else { return done(nil) }
        let b = frameView.bounds
        guard let rep = frameView.bitmapImageRepForCachingDisplay(in: b) else { return done(nil) }
        frameView.cacheDisplay(in: b, to: rep)
        let scale = CGFloat(rep.pixelsWide) / b.width
        guard let base = rep.cgImage, let ctx = CGContext(data: nil, width: rep.pixelsWide, height: rep.pixelsHigh, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return done(nil) }
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
        var webs: [WKWebView] = []
        func walk(_ v: NSView) { for s in v.subviews where !s.isHidden { if let w = s as? WKWebView { webs.append(w) } else { walk(s) } } }
        walk(frameView)
        func step(_ k: Int) {
            if k >= webs.count {
                // A hover-expanded tab strip floats above the page: draw it again on top of the page snapshots.
                if let root = win.contentView as? RootView, let sb = root.browser?.sidebar, sb.peeking, let r2 = sb.bitmapImageRepForCachingDisplay(in: sb.bounds) {
                    sb.cacheDisplay(in: sb.bounds, to: r2)
                    let f = sb.convert(sb.bounds, to: nil)
                    if let im = r2.cgImage { ctx.draw(im, in: CGRect(x: f.minX * scale, y: f.minY * scale, width: f.width * scale, height: f.height * scale)) }
                }
                return done(ctx.makeImage())
            }
            let wv = webs[k]
            Snap.visible(wv) { img in
                if let img = img {
                    let r = wv.convert(wv.bounds, to: nil)
                    ctx.saveGState()
                    // Keep the rounded corners of the card the page sits in.
                    var a: NSView? = wv.superview
                    while let v = a, (v.layer?.cornerRadius ?? 0) == 0 { a = v.superview }
                    if let card = a, let rad = card.layer?.cornerRadius {
                        let cr = card.convert(card.bounds, to: nil)
                        ctx.addPath(CGPath(roundedRect: CGRect(x: cr.minX * scale, y: cr.minY * scale, width: cr.width * scale, height: cr.height * scale), cornerWidth: rad * scale, cornerHeight: rad * scale, transform: nil))
                        ctx.clip()
                    }
                    ctx.draw(img, in: CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale))
                    ctx.restoreGState()
                }
                step(k + 1)
            }
        }
        step(0)
    }
}
