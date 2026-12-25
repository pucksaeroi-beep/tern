import AppKit
import WebKit

/// Ads and trackers: gives BlockRules to WebKit, which compiles them once and then drops matching requests by itself.
final class ContentBlocker {
    static let shared = ContentBlocker()
    private var list: WKContentRuleList?
    private var installed = false
    private var controller: WKUserContentController?

    func start(_ c: WKUserContentController) {
        controller = c
        NotificationCenter.default.addObserver(self, selector: #selector(apply), name: .ternSettings, object: nil)
        // Kept with Tern's own data, so test profiles don't share it.
        let dir = Store.shared.dir.appendingPathComponent("rules")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let store = WKContentRuleListStore(url: dir) else { return }
        let id = BlockRules.identifier
        store.lookUpContentRuleList(forIdentifier: id) { l, _ in
            if let l = l { self.list = l; self.apply(); return }
            store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: BlockRules.json) { l, e in
                if let e = e { NSLog("Tern: ad rules did not compile: \(e.localizedDescription)") }
                self.list = l; self.apply()
                store.getAvailableContentRuleListIdentifiers { ids in
                    for old in ids ?? [] where old != id { store.removeContentRuleList(forIdentifier: old) { _ in } }
                }
            }
        }
    }

    @objc private func apply() {
        guard let l = list, let c = controller, Store.shared.settings.blockAds != installed else { return }
        installed.toggle()
        if installed { c.add(l) } else { c.remove(l) }
    }

    /// WebKit can switch the rules off for one page load (private API, there since macOS 10.15).
    static let perSite = WKWebpagePreferences().responds(to: NSSelectorFromString("_setContentBlockersEnabled:"))
    static func allowed(on host: String) -> Bool { Store.shared.settings.blockOff.contains(BlockRules.site(host)) }

    static func prepare(_ p: WKWebpagePreferences, for host: String?) {
        guard perSite, let h = host else { return }
        Private.set(p, "_setContentBlockersEnabled:", !allowed(on: h))
    }

    static func set(on: Bool, host: String) {
        let s = BlockRules.site(host)
        Store.shared.settings.blockOff.removeAll { $0 == s }
        if !on { Store.shared.settings.blockOff.append(s) }
    }
}

/// Calls to WebKit methods that have no public name, always after asking whether they exist.
enum Private {
    static func can(_ o: NSObject, _ name: String) -> Bool { o.responds(to: NSSelectorFromString(name)) }
    static func set(_ o: NSObject, _ name: String, _ v: Bool) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s), let m = o.method(for: s) else { return }
        unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, Bool) -> Void).self)(o, s, v)
    }
    static func set(_ o: NSObject, _ name: String, _ v: UInt) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s), let m = o.method(for: s) else { return }
        unsafeBitCast(m, to: (@convention(c) (NSObject, Selector, UInt) -> Void).self)(o, s, v)
    }
    static func pid(_ o: NSObject, _ name: String) -> pid_t {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s), let m = o.method(for: s) else { return 0 }
        return unsafeBitCast(m, to: (@convention(c) (NSObject, Selector) -> pid_t).self)(o, s)
    }
    static func bool(_ o: NSObject, _ name: String) -> Bool {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s), let m = o.method(for: s) else { return false }
        return unsafeBitCast(m, to: (@convention(c) (NSObject, Selector) -> Bool).self)(o, s)
    }
}

/// Opens from the lock in the address bar: how safe the connection is and what was blocked, with a switch for this site.
final class SitePanel: NSViewController {
    static let popover: NSPopover = { let p = NSPopover(); p.behavior = .transient; return p }()
    private weak var tab: Tab?
    private let count = label("", size: 12, color: .secondaryLabelColor)
    private let toggle = NSSwitch()

    static func toggle(_ t: Tab, from v: NSView) {
        if popover.isShown { popover.performClose(nil); return }
        let c = SitePanel(); c.tab = t
        popover.contentViewController = c
        popover.show(relativeTo: v.bounds, of: v, preferredEdge: .maxY)
    }

    static func refresh(_ t: Tab) { if popover.isShown, let c = popover.contentViewController as? SitePanel, c.tab === t { c.update() } }

    override func loadView() {
        let W: CGFloat = 300, H: CGFloat = 128
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        guard let t = tab else { view = v; return }
        let host = label(HostMatch.normalize(t.host), size: 14, weight: .semibold)
        host.frame = NSRect(x: 16, y: H - 34, width: W - 32, height: 20)
        let lock = NSImageView(image: sym(t.isSecure ? "lock.fill" : "exclamationmark.triangle", 12) ?? NSImage())
        lock.contentTintColor = t.isSecure ? .systemGreen : .systemOrange
        lock.frame = NSRect(x: 16, y: H - 56, width: 16, height: 16)
        let safe = label(t.isSecure ? "Secure connection" : t.url?.scheme == "https" ? "Certificate not trusted by macOS" : "Not secure — don't type passwords here", size: 12, color: .secondaryLabelColor)
        safe.frame = NSRect(x: 38, y: H - 56, width: W - 54, height: 16)
        let line = NSBox(frame: NSRect(x: 16, y: H - 69, width: W - 32, height: 1)); line.boxType = .separator
        let name = label("Block ads and trackers", size: 13)
        name.frame = NSRect(x: 16, y: 32, width: W - 80, height: 18)
        count.frame = NSRect(x: 16, y: 13, width: W - 32, height: 16)
        toggle.target = self; toggle.action = #selector(flip)
        toggle.setAccessibilityLabel("Block ads and trackers on this site")
        toggle.frame = NSRect(x: W - 56, y: 30, width: 40, height: 22)
        [host, lock, safe, line, name, count, toggle].forEach(v.addSubview)
        view = v
        update()
    }

    private func update() {
        guard let t = tab else { return }
        let all = Store.shared.settings.blockAds, off = ContentBlocker.allowed(on: t.host)
        let spared = BlockRules.untouched.contains { t.host == $0 || t.host.hasSuffix("." + $0) }
        toggle.state = all && !off && !spared ? .on : .off
        toggle.isEnabled = all && !spared && ContentBlocker.perSite
        count.stringValue = !all ? "Turned off in Settings → General" : spared ? "Never blocked here: this site needs them" : off ? "Off for this site"
            : t.blocked == 0 ? "Nothing blocked on this page" : "\(t.blocked) blocked on this page"
    }

    @objc private func flip() {
        guard let t = tab else { return }
        ContentBlocker.set(on: toggle.state == .on, host: t.host)
        t.blocked = 0
        update()
        t.webView?.reload()
    }
}
