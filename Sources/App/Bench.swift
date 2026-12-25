import AppKit
import WebKit

/// `make bench`: times what a person feels — launch, a new tab, switching tabs, typing an address, page events — in a throwaway profile.
/// Script steps: {"bench":"launch|newtab|switch|typing|events|sites", "n":…}. Prints one line per measurement.
final class Bench {
    unowned let app: AppDelegate
    init(app: AppDelegate) { self.app = app }

    /// Set while a bench waits for a page: called when any tab finishes loading.
    static var onFinish: ((Tab) -> Void)?
    /// When the first window was drawn, in ms since the process started.
    static var firstWindow = 0.0

    static func sinceStart() -> Double {
        var k = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&mib, 4, &k, &size, nil, 0)
        let t = k.kp_proc.p_un.__p_starttime
        return (Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000
    }

    private var w: BrowserWindowController { app.frontBrowser(includePrivate: true)! }
    private func ms(_ f: () -> Void) -> Double { let a = CACurrentMediaTime(); f(); return (CACurrentMediaTime() - a) * 1000 }
    static func line(_ name: String, _ v: [Double]) {
        let s = v.sorted()
        guard !s.isEmpty else { return print("bench \(name): no samples") }
        print(String(format: "bench %@: median %.2f ms · p95 %.2f · max %.2f · n %d", name, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last!, s.count))
    }

    func run(_ kind: String, _ s: [String: Any], done: @escaping () -> Void) {
        let n = s["n"] as? Int ?? 10
        switch kind {
        case "launch":
            print(String(format: "bench launch → window drawn: %.0f ms", Bench.firstWindow)); done()

        case "newtab":
            // ⌘T until the new tab page has finished loading.
            var out: [Double] = [], sync: [Double] = []
            func one(_ i: Int) {
                if i == n { Bench.line("new tab ready", out); Bench.line("new tab, main thread blocked", sync); return done() }
                let t0 = CACurrentMediaTime()
                Bench.onFinish = { [self] t in
                    guard t === w.current else { return }
                    out.append((CACurrentMediaTime() - t0) * 1000)
                    Bench.onFinish = nil
                    w.close(t)
                    DispatchQueue.main.asyncAfter(deadline: .now() + (s["gap"] as? Double ?? 2.2)) { one(i + 1) }
                }
                sync.append(ms { w.newTab() })
            }
            one(0)

        case "parts":
            // Where the time of a new tab / an icon goes (development).
            func each(_ name: String, _ f: @escaping () -> Void) { Bench.line("  " + name, (0..<n).map { _ in ms(f) }) }
            let flush = { [self] in w.root.layoutSubtreeIfNeeded(); w.window?.displayIfNeeded() }
            each("WKWebView()") { _ = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: Web.shared.configuration(isPrivate: false)) }
            each("sidebar.reload + draw") { [self] in w.sidebar.reload(); flush() }
            each("favbar.reload + draw") { [self] in w.favbar.reload(); flush() }
            each("updateToolbar + draw") { [self] in w.updateToolbar(); flush() }
            each("placeholder icon") { _ = Favicons.placeholder("Hello", size: 14) }
            each("placeholder icon, drawn") { _ = Favicons.placeholder("Hello", size: 14).tiffRepresentation }
            each("icon(for:) missing on disk") { _ = Favicons.shared.icon(for: URL(string: "https://site1.example/")) }
            each("sym()") { _ = sym("star", 13) }
            each("session encode + write") { [self] in app.saveSessionNow() }
            each("history visit") { History.shared.visit(URL(string: "https://bench.example/\(Int.random(in: 0..<1_000_000))")!, title: "x") }
            each("history search 'gi'") { _ = History.shared.search("gi", limit: 8) }
            each("history search 'wikipedia arctic'") { _ = History.shared.search("wikipedia arctic", limit: 8) }
            each("history top (new tab page)") { _ = History.shared.top(limit: 8) }
            each("settings write") { Store.shared.settings.sidebarWidth += 1 }
            done()

        case "switch":
            // Between tabs that are loaded, one at a time as a person would, until the window has drawn the new state.
            let awake = w.tabs.indices.filter { !w.tabs[$0].isAsleep }
            var v: [Double] = []
            func one(_ i: Int) {
                if i == n { Bench.line("switch tab (\(w.tabs.count) tabs, \(awake.count) loaded)", v); return done() }
                v.append(ms { w.select(awake[i % awake.count]); w.root.layoutSubtreeIfNeeded(); w.window?.displayIfNeeded() })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { one(i + 1) }
            }
            one(0)

        case "typing":
            let words = ["g", "gi", "git", "gith", "github", "githu", "w", "wi", "wiki", "wikipedia arctic", "s", "sw", "swift", "swift con"]
            var v: [Double] = []
            w.toolbar.address.focus()
            for k in 0..<n { let q = words[k % words.count]; w.toolbar.address.field.stringValue = q
                v.append(ms { w.toolbar.address.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification)) }) }
            Bench.line("one key in the address bar", v); done()

        case "events":
            // What WebKit's title / url / progress / icon notifications cost while a page loads.
            guard let t = w.current else { return done() }
            var a: [Double] = [], b: [Double] = []
            for _ in 0..<n { a.append(ms { w.tabChanged(t); w.root.layoutSubtreeIfNeeded(); w.window?.displayIfNeeded() }) }
            for _ in 0..<n { b.append(ms { NotificationCenter.default.post(name: .ternFavicon, object: "site4.example"); w.root.layoutSubtreeIfNeeded(); w.window?.displayIfNeeded() }) }
            Bench.line("page event (\(w.tabs.count) tabs, \(Store.shared.favorites.count) favorites)", a)
            Bench.line("icon arrived", b); done()

        case "sites":
            // Real pages, one after another in the same tab.
            let urls = (s["urls"] as? [String] ?? []).compactMap { URL(string: $0) }
            func one(_ i: Int) {
                guard i < urls.count else { return done() }
                let t0 = CACurrentMediaTime()
                var fired = false
                let end: (String) -> Void = { [self] how in
                    guard !fired else { return }; fired = true; Bench.onFinish = nil
                    let dt = CACurrentMediaTime() - t0
                    w.current?.webView?.evaluateJavaScript("(() => { const r = performance.getEntriesByType('resource'), n = performance.getEntriesByType('navigation')[0] || {}; return [r.length, Math.round(n.domContentLoadedEventEnd || 0), Math.round(r.reduce((a, x) => a + (x.transferSize || 0), 0) / 1024)] })()") { v, _ in
                        let r = v as? [Int] ?? []
                        print(String(format: "bench site %@: %.0f ms %@ · %d requests · DOM ready %d ms · %d KB", urls[i].host ?? "", dt * 1000, how, r.first ?? -1, r.count > 1 ? r[1] : -1, r.count > 2 ? r[2] : -1))
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { one(i + 1) }
                    }
                }
                Bench.onFinish = { [self] t in if t === w.current { end("loaded") } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { end("timeout") }
                w.navigate(to: urls[i])
            }
            one(0)

        default: print("unknown bench", kind); done()
        }
    }
}
