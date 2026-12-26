import AppKit
import WebKit

/// TERN_SCRIPT=steps.json runs scripted steps (for screenshots and smoke tests), then quits.
/// Steps: {"size":[w,h]} {"open":url} {"newtab":url} {"select":n} {"wait":ms} {"load":true} {"do":action} {"eval":js}
///        {"theme":"light|dark"} {"type":text} {"tool":name,"args":{…},"save":jpg} {"shot":path,"window":"browser|wallet|settings|auth"} {"log":js}
final class ScriptRunner {
    unowned let app: AppDelegate
    let steps: [[String: Any]]
    var i = 0
    private lazy var bench = Bench(app: app)

    init(app: AppDelegate, path: String) {
        self.app = app
        setvbuf(stdout, nil, _IOLBF, 0)   // keep what was printed if a step crashes
        let d = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        steps = (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["TERN_SCRIPT_TIMEOUT"] ?? "") ?? 120)) { print("script timeout"); exit(3) }
    }

    var w: BrowserWindowController? { app.frontBrowser(includePrivate: true) }

    func run() { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.next() } }

    func next() {
        guard i < steps.count else { print("script done"); app.saveSessionNow(); History.shared.flush(); exit(0) }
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
        if let p = s["winshot"] as? String {
            // What the window server really shows (vibrancy, overlapping views), unlike `shot`, which redraws the views itself.
            if let win = w?.window, let img = s["all"] as? Bool == true ? WindowServer.app(around: win) : WindowServer.image(of: win), let d = Snap.png(img) { try? d.write(to: URL(fileURLWithPath: p)); print("winshot", p, img.width, img.height) } else { print("winshot failed") }
            return go()
        }
        if let k = s["bench"] as? String { return bench.run(k, s, done: go) }
        if let a = s["do"] as? String { act(a, s); return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.next() } }
        if let p = s["shot"] as? String {
            let which = s["window"] as? String ?? "browser"
            let win: NSWindow? = which == "browser" ? w?.window : which == "peek" ? TabPeek.shared.panel : which == "codes" ? w?.codes.view.window : which == "downloads" ? w?.downloadsPanel.view.window : which == "favpop" ? w?.favPopover.view.window : which == "favorites" ? NSApp.windows.first { $0.title == "Favorites" && $0.isVisible } : NSApp.windows.first { $0.title.contains(which == "settings" ? "Settings" : "Passwords") && $0.isVisible }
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
        case "under":
            // Put the window so that the point x,y (from its top left) is under the real pointer: real tracking events, nobody's mouse moves.
            if let win = w?.window, let x = s["x"] as? Double, let y = s["y"] as? Double {
                let m = NSEvent.mouseLocation
                win.setFrameTopLeftPoint(NSPoint(x: m.x - x, y: m.y + y))
                win.makeKeyAndOrderFront(nil)
                print("under", x, y, "active", NSApp.isActive, "key", win.isKeyWindow, "loc", win.mouseLocationOutsideOfEventStream)
            }
        case "lights":
            if let b = w?.window?.standardWindowButton(.closeButton), let c = b.superview?.superview { print("lights", s["note"] as? String ?? "", "container", c.frame, "button y", b.frame.origin.y, "in window", b.convert(b.bounds, to: nil).midY, "of", w?.window?.frame.height ?? 0) }
        case "state":
            print("state peeking", w?.sidebar.peeking ?? false, "sidebar", w?.sidebar.frame ?? .zero, "favHover", w?.favbar.hovered ?? [], "active", NSApp.isActive)
        case "burst":
            // One capture per display frame for `ms`, to look at an animation; "to" opens or closes the strip first.
            let n = s["n"] as? Int ?? 14, dir = s["dir"] as? String ?? "."
            if let on = s["peek"] as? Bool { w?.setPeeking(on) }
            func one(_ i: Int) {
                guard i < n, let win = w?.window else { return }
                if let img = WindowServer.image(of: win), let d = Snap.png(img) { try? d.write(to: URL(fileURLWithPath: "\(dir)/burst-\(String(format: "%02d", i)).png")) }
                print("burst", i, "sidebar w", Int(w?.sidebar.frame.width ?? 0), "layer w", Int(w?.sidebar.layer?.presentation()?.frame.width ?? 0), "peeking", w?.sidebar.peeking ?? false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { one(i + 1) }
            }
            one(0)
        case "fav-reload": w?.favbar.reload()
        case "favicon-post": NotificationCenter.default.post(name: .ternFavicon, object: "example.com")
        case "layers":
            func dump(_ l: CALayer, _ d: Int) {
                let v = l.delegate as? NSView
                print(String(repeating: "  ", count: d) + "\(v.map { String(describing: type(of: $0)) } ?? String(describing: type(of: l))) z=\(l.zPosition) \(l.frame.integral) hidden=\(l.isHidden)")
                if d < (s["depth"] as? Int ?? 2) { l.sublayers?.forEach { dump($0, d + 1) } }
            }
            if let l = w?.root.layer { dump(l, 0) }
        case "vibrant": w?.root.solidBackground = false; w?.sidebar.solid = false   // the real chrome, for winshot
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
        case "split": w?.toggleSplit()
        case "split-with": if let b = w, let n = s["n"] as? Int { b.splitWith(b.tabs[n]) }
        case "split-ratio": w?.currentSplit?.ratio = s["value"] as? Double ?? 0.5; w?.layoutAll()
        case "split-swap": w?.swapSplit()
        case "pane":   // clicks into the page on that side, like the user would
            let sp = w?.currentSplit
            w?.window?.makeFirstResponder((s["side"] as? String == "left" ? sp?.left : sp?.right)?.webView)
        case "switcher": if let b = w { Switcher.shared.toggle(b) }; if let q = s["text"] as? String { Switcher.shared.type(q) }
        case "switcher-pick": Switcher.shared.pick(s["n"] as? Int ?? 0)
        case "switcher-list": print("switcher", Switcher.shared.items.prefix(8).map { "\($0.kind):\($0.title)" }.joined(separator: " | "))
        case "tasks": app.showTasks()
        case "fullscreen": w?.window?.toggleFullScreen(nil)
        case "move-tab": w?.moveTab(from: s["from"] as? Int ?? 0, to: s["to"] as? Int ?? 0)
        case "to-window": if let b = w, let n = s["n"] as? Int, let d = b.detach(b.tabs[n]) { app.newWindow(with: d, isPrivate: b.isPrivate) }
        case "tasks-free": app.tasks?.freeNow()
        case "reader": w?.toggleReader()
        case "pip": w?.togglePiP()
        case "mute": w?.toggleMuteCurrent()
        case "site-panel": if let b = w { b.showSitePanel(b.toolbar.address.site) }
        case "site-block": if let h = w?.current?.host { ContentBlocker.set(on: s["on"] as? Bool ?? true, host: h); w?.current?.webView?.reload() }
        case "downloads": w?.showDownloads(nil)
        case "downloads-list":
            let p = w?.downloadsPanel
            print("downloads open=\(p?.popover.isShown ?? false) key=\(w?.window?.isKeyWindow ?? false) button=\(w.map { "\($0.toolbar.downloads.look)" } ?? "")")
            for i in Downloads.shared.items(isPrivate: w?.isPrivate ?? false) { print("  ", i.d.state.rawValue, i.d.name, "\(i.got)/\(i.total)", i.d.size, i.d.note ?? "", "|", p?.rows.first { $0.item === i }?.line ?? "-") }
        case "quit":
            guard let press = s["press"] as? String else { NSApp.terminate(nil); break }
            app.asksInScript = true
            // Timers, not the main queue: that one stands still while the question is open.
            RunLoop.main.add(Timer(timeInterval: 1, repeats: false) { _ in
                func buttons(_ v: NSView) -> [NSButton] { ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
                let all = NSApp.modalWindow?.contentView.map(buttons) ?? []
                print("quit question", all.map { $0.title }, "→", press)
                all.first { $0.title == press }?.performClick(nil)
            }, forMode: .common)
            RunLoop.main.add(Timer(timeInterval: 0.1, repeats: false) { _ in NSApp.terminate(nil) }, forMode: .common)
        case "download-tap": if let r = w?.downloadsPanel.rows, let n = s["n"] as? Int, r.indices.contains(n) { r[n].tapFirst() }
        case "download-click":   // the row itself, with real mouse events
            if let r = w?.downloadsPanel.rows, let n = s["n"] as? Int, r.indices.contains(n), let win = r[n].window {
                let p = r[n].convert(NSPoint(x: 90, y: 27), to: nil)
                for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(win.sendEvent) }
            }
        case "page-menu":   // right-clicks the page at x,y (from its top left) and picks the item with that title
            guard let wv = w?.current?.webView, let win = wv.window else { break }
            let want = s["pick"] as? String ?? ""
            var token: NSObjectProtocol?
            token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
                if let t = token { NotificationCenter.default.removeObserver(t); token = nil }
                guard let m = n.object as? NSMenu else { return }
                print("page-menu", m.items.map { $0.title })
                if let i = m.items.firstIndex(where: { $0.title == want }) { m.performActionForItem(at: i) }
                m.cancelTrackingWithoutAnimation()
            }
            let p = wv.convert(NSPoint(x: s["x"] as? Double ?? 0, y: wv.isFlipped ? s["y"] as? Double ?? 0 : Double(wv.bounds.height) - (s["y"] as? Double ?? 0)), to: nil)
            for t in [NSEvent.EventType.rightMouseDown, .rightMouseUp] { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(win.sendEvent) }
        case "page-click":
            guard let wv = w?.current?.webView, let win = wv.window else { break }
            let p = wv.convert(NSPoint(x: s["x"] as? Double ?? 0, y: wv.isFlipped ? s["y"] as? Double ?? 0 : Double(wv.bounds.height) - (s["y"] as? Double ?? 0)), to: nil)
            for t in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] { NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1).map(win.sendEvent) }
        case "close-tab": w?.closeCurrentTab()
        case "tabs":
            print("tabs", (w?.tabs ?? []).map { t in "\(t === w?.current ? "*" : "")\(t.host)\(w?.split(of: t) != nil ? "[split]" : "")\(w?.isShown(t) == true ? "[shown]" : "")\(t.isAsleep ? "[asleep]" : "")\(t.muted ? "[muted]" : "")\(t.playing ? "[playing]" : "")\(t.article ? "[article]" : "")\(t.reading ? "[reader]" : "")\(t.inPiP ? "[pip]" : "") blocked=\(t.blocked)" }.joined(separator: " | "))
        default: print("unknown action", a)
        }
    }
}

/// The app's own windows as the window server composes them. macOS lets an app capture its own windows without permission.
/// The function is looked up at run time because new SDKs no longer declare it.
enum WindowServer {
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    static func image(of w: NSWindow) -> CGImage? {
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        // optionIncludingWindow = 8; boundsIgnoreFraming = 1 (no shadow) | bestResolution = 8
        return unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 9)?.takeRetainedValue()
    }
    /// The window with everything of the app that floats over it (tooltips, menus, hover cards).
    static func app(around w: NSWindow) -> CGImage? {
        guard let base = image(of: w) else { return nil }
        let k = CGFloat(base.width) / w.frame.width
        guard let c = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        for o in NSApp.windows where o !== w && o.isVisible && o.level.rawValue >= w.level.rawValue {
            print("  over:", type(of: o), o.frame, "level", o.level.rawValue, o.title)
            if let i = image(of: o) { c.draw(i, in: CGRect(x: (o.frame.minX - w.frame.minX) * k, y: (o.frame.minY - w.frame.minY) * k, width: o.frame.width * k, height: o.frame.height * k)) }
        }
        return c.makeImage()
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
