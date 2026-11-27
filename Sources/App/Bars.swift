import AppKit

/// Edge-style favorites bar under the address bar. Folders open as menus.
final class FavoritesBar: NSView, NSMenuDelegate {
    weak var browser: BrowserWindowController?
    private var buttons: [NSButton] = []
    private let more: NSButton
    private let hint = NSTextField(labelWithString: "Press ⌘D to add this page to favorites, or right-click here to import from Microsoft Edge.")

    init(browser: BrowserWindowController) {
        self.browser = browser
        more = iconButton("chevron.right.2", "More favorites", nil, #selector(showMore(_:)), size: 11)
        super.init(frame: .zero)
        more.target = self
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        addSubview(hint); addSubview(more)
        menu = NSMenu(); menu?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternFavorites, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternFavicon, object: nil)
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func reload() {
        buttons.forEach { $0.removeFromSuperview() }
        buttons = Store.shared.favorites.map { f in
            let b = HoverButton(title: f.title.isEmpty ? (f.url ?? "") : f.title, target: self, action: #selector(clicked(_:)))
            b.isBordered = false
            b.font = .systemFont(ofSize: 12)
            b.image = f.isFolder ? sym("folder", 12) : (Favicons.shared.icon(for: f.url.flatMap(URL.init)).map(FavoritesBar.small) ?? Favicons.placeholder(f.title, size: 14))
            b.imagePosition = .imageLeading
            b.imageHugsTitle = true
            b.contentTintColor = .secondaryLabelColor
            b.lineBreakMode = .byTruncatingTail
            b.toolTip = f.isFolder ? f.title : "\(f.title)\n\(f.url ?? "")"
            b.identifier = NSUserInterfaceItemIdentifier(f.id)
            let m = NSMenu(); m.delegate = self; b.menu = m
            addSubview(b)
            return b
        }
        hint.isHidden = !buttons.isEmpty
        needsLayout = true
    }

    static func small(_ i: NSImage) -> NSImage { let c = i.copy() as! NSImage; c.size = NSSize(width: 14, height: 14); return c }

    override func layout() {
        super.layout()
        var x: CGFloat = 8
        let h = bounds.height, maxX = bounds.width - 30
        var hidden = false
        for b in buttons {
            b.sizeToFit()
            let w = min(b.frame.width + 14, 180)
            if x + w > maxX { b.isHidden = true; hidden = true; continue }
            b.isHidden = false
            b.frame = NSRect(x: x, y: (h - 24) / 2, width: w, height: 24)
            x += w + 2
        }
        more.isHidden = !hidden
        more.frame = NSRect(x: bounds.width - 30, y: (h - 24) / 2, width: 26, height: 24)
        hint.frame = NSRect(x: 12, y: (h - 15) / 2, width: bounds.width - 24, height: 15)
    }

    func node(_ id: String?) -> Favorite? {
        guard let id = id else { return nil }
        func f(_ l: [Favorite]) -> Favorite? { for x in l { if x.id == id { return x }; if let c = x.children, let r = f(c) { return r } }; return nil }
        return f(Store.shared.favorites)
    }

    @objc func clicked(_ b: NSButton) {
        guard let f = node(b.identifier?.rawValue) else { return }
        if f.isFolder {
            let m = FavoritesBar.menu(for: f.children ?? [], target: self)
            m.popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: b)
        } else { open(f) }
    }

    @objc func showMore(_ b: NSButton) {
        let rest = zip(buttons, Store.shared.favorites).filter { $0.0.isHidden }.map { $0.1 }
        FavoritesBar.menu(for: rest, target: self).popUp(positioning: nil, at: NSPoint(x: 0, y: -2), in: b)
    }

    static func menu(for list: [Favorite], target: AnyObject) -> NSMenu {
        let m = NSMenu()
        for f in list {
            let i = NSMenuItem(title: f.title.isEmpty ? (f.url ?? "") : f.title, action: f.isFolder ? nil : #selector(FavoritesBar.menuOpen(_:)), keyEquivalent: "")
            i.target = target
            i.representedObject = f.url
            i.image = f.isFolder ? sym("folder", 12) : (Favicons.shared.icon(for: f.url.flatMap(URL.init)).map(small) ?? Favicons.placeholder(f.title, size: 14))
            if f.isFolder {
                i.submenu = menu(for: f.children ?? [], target: target)
                if f.children?.isEmpty ?? true { i.submenu?.addItem(withTitle: "(empty)", action: nil, keyEquivalent: "") }
            }
            m.addItem(i)
        }
        if list.count > 1, list.contains(where: { !$0.isFolder }) {
            m.addItem(.separator())
            let all = NSMenuItem(title: "Open All in Tabs", action: #selector(FavoritesBar.menuOpenAll(_:)), keyEquivalent: "")
            all.target = target; all.representedObject = list.compactMap { $0.url }
            m.addItem(all)
        }
        return m
    }

    @objc func menuOpen(_ i: NSMenuItem) { if let s = i.representedObject as? String, let u = URL(string: s) { openURL(u) } }
    @objc func menuOpenAll(_ i: NSMenuItem) { for s in (i.representedObject as? [String]) ?? [] { if let u = URL(string: s) { browser?.openTab(u, background: true, after: nil) } } }

    func open(_ f: Favorite) { if let s = f.url, let u = URL(string: s) { openURL(u) } }
    private func openURL(_ u: URL) {
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        if mods.contains(.command) { browser?.openTab(u, background: !mods.contains(.shift), after: nil) } else { browser?.navigate(to: u) }
    }

    // right-click menus
    private var menuTarget: Favorite?
    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        let target = buttons.first { $0.menu === m }.flatMap { node($0.identifier?.rawValue) }
        menuTarget = target
        func add(_ t: String, _ s: Selector) { m.addItem(withTitle: t, action: s, keyEquivalent: "").target = self }
        if let f = target {
            if !f.isFolder { add("Open in New Tab", #selector(ctxOpenTab)) }
            add(f.isFolder ? "Rename…" : "Edit…", #selector(ctxEdit))
            add("Delete", #selector(ctxDelete))
            m.addItem(.separator())
        }
        add("Add This Page", #selector(ctxAddPage))
        add("New Folder…", #selector(ctxNewFolder))
        add("Import from Microsoft Edge", #selector(importEdge))
        add("Import Bookmarks File…", #selector(importFile))
        m.addItem(.separator())
        add(Store.shared.settings.showFavoritesBar ? "Hide Favorites Bar" : "Show Favorites Bar", #selector(BrowserWindowController.toggleFavoritesBar))
        m.items.last?.target = browser
    }

    @objc func ctxOpenTab() { if let s = menuTarget?.url, let u = URL(string: s) { browser?.openTab(u, background: false, after: nil) } }
    @objc func ctxDelete() { if let id = menuTarget?.id { Favorites.remove(id, from: &Store.shared.favorites) } }
    @objc func ctxAddPage() { browser?.toggleFavorite() }
    @objc func ctxNewFolder() {
        ask("New folder", fields: [("Name", "")]) { v in Store.shared.favorites.append(Favorite(title: v[0].isEmpty ? "New folder" : v[0], children: [])) }
    }
    @objc func ctxEdit() {
        guard let f = menuTarget else { return }
        let fields: [(String, String)] = f.isFolder ? [("Name", f.title)] : [("Name", f.title), ("URL", f.url ?? "")]
        ask(f.isFolder ? "Rename folder" : "Edit favorite", fields: fields) { v in
            Favorites.update(f.id, in: &Store.shared.favorites) { x in x.title = v[0]; if !f.isFolder, v.count > 1 { x.url = v[1] } }
        }
    }

    func ask(_ title: String, fields: [(String, String)], done: @escaping ([String]) -> Void) {
        let a = NSAlert(); a.messageText = title
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 320, height: CGFloat(fields.count) * 30)); stack.orientation = .vertical; stack.spacing = 6
        let tfs = fields.map { (ph, v) -> NSTextField in let t = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24)); t.placeholderString = ph; t.stringValue = v; stack.addArrangedSubview(t); return t }
        a.accessoryView = stack
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tfs.first
        guard let w = window else { return }
        a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { done(tfs.map { $0.stringValue }) } }
    }

    @objc func importEdge() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cands = ["Microsoft Edge", "Microsoft Edge Beta", "Microsoft Edge Dev", "Google/Chrome"].map { home.appendingPathComponent("Library/Application Support/\($0)/Default/Bookmarks") }
        if let f = cands.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { importFrom(f, name: f.path.contains("Edge") ? "Microsoft Edge" : "Chrome") }
        else { importFile() }
    }

    @objc func importFile() {
        let p = NSOpenPanel()
        p.message = "Choose a Bookmarks file (Edge / Chrome profile folder)"
        p.showsHiddenFiles = true
        guard let w = window else { return }
        p.beginSheetModal(for: w) { r in if r == .OK, let u = p.url { self.importFrom(u, name: u.lastPathComponent) } }
    }

    func importFrom(_ u: URL, name: String) {
        guard let d = try? Data(contentsOf: u) else { return }
        let list = Favorites.importChromium(d)
        let have = Set(Favorites.flatten(Store.shared.favorites).compactMap { $0.url })
        func strip(_ l: [Favorite]) -> [Favorite] { l.compactMap { f in f.isFolder ? Favorite(id: f.id, title: f.title, children: strip(f.children ?? [])) : (have.contains(f.url ?? "") ? nil : f) } }
        let fresh = strip(list)
        let n = Favorites.flatten(fresh).count
        Store.shared.favorites += fresh.filter { !$0.isFolder || !($0.children?.isEmpty ?? true) }
        browser?.info("Imported \(n) favorites from \(name).", icon: "star.fill")
    }
}

/// A one-line message bar under the toolbar (save password?, recording saved, tabs closed…).
final class Infobar: NSView {
    let icon = NSImageView()
    let text = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    private var actions: [() -> Void] = []
    let closeBtn: NSButton
    var onClose: (() -> Void)?
    private var timer: Timer?

    init(_ message: String, icon sym0: String, buttons: [(String, () -> Void)], autoHide: Double? = nil) {
        closeBtn = iconButton("xmark", "Dismiss", nil, #selector(dismiss), size: 10)
        super.init(frame: .zero)
        wantsLayer = true
        icon.image = sym(sym0, 13)
        icon.contentTintColor = .controlAccentColor
        text.stringValue = message
        text.font = .systemFont(ofSize: 12.5)
        text.lineBreakMode = .byTruncatingTail
        closeBtn.target = self
        [icon, text, closeBtn].forEach(addSubview)
        for (i, (t, a)) in buttons.enumerated() {
            let b = NSButton(title: t, target: self, action: #selector(tap(_:)))
            b.bezelStyle = .rounded; b.controlSize = .small; b.tag = i
            if i == 0 { b.keyEquivalent = "" ; b.bezelColor = .controlAccentColor }
            addSubview(b); self.buttons.append(b); actions.append(a)
        }
        if let s = autoHide { timer = Timer.scheduledTimer(withTimeInterval: s, repeats: false) { [weak self] _ in self?.dismiss() } }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func draw(_ r: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.08).setFill(); bounds.fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        icon.frame = NSRect(x: 14, y: (h - 16) / 2, width: 16, height: 16)
        var x = bounds.width - 32
        closeBtn.frame = NSRect(x: x, y: (h - 22) / 2, width: 22, height: 22)
        for b in buttons.reversed() { b.sizeToFit(); x -= b.frame.width + 6; b.frame = NSRect(x: x, y: (h - b.frame.height) / 2, width: b.frame.width, height: b.frame.height) }
        text.frame = NSRect(x: 38, y: (h - 17) / 2, width: max(0, x - 46), height: 17)
    }

    @objc func tap(_ b: NSButton) { let a = actions[b.tag]; dismiss(); a() }
    @objc func dismiss() { timer?.invalidate(); onClose?() }
}

/// ⌘F find bar.
final class FindBar: NSView, NSSearchFieldDelegate {
    weak var browser: BrowserWindowController?
    let field = NSSearchField()
    let count = NSTextField(labelWithString: "")
    let prev: NSButton, next: NSButton, done: NSButton

    init(browser: BrowserWindowController) {
        self.browser = browser
        prev = iconButton("chevron.up", "Previous (⇧⌘G)", nil, #selector(findPrev), size: 11)
        next = iconButton("chevron.down", "Next (⌘G)", nil, #selector(findNext), size: 11)
        done = iconButton("xmark", "Done (Esc)", nil, #selector(close), size: 10)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        shadow = NSShadow()
        layer?.shadowOpacity = 0.18; layer?.shadowRadius = 8; layer?.shadowOffset = CGSize(width: 0, height: -2)
        field.placeholderString = "Find on page"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.target = self
        field.action = #selector(search)
        count.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        count.alignment = .right
        [prev, next, done].forEach { $0.target = self }
        [field, count, prev, next, done].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func draw(_ r: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()
    }
    override func layout() {
        super.layout()
        let h = bounds.height
        field.frame = NSRect(x: 8, y: (h - 24) / 2, width: bounds.width - 150, height: 24)
        count.frame = NSRect(x: bounds.width - 140, y: (h - 15) / 2, width: 54, height: 15)
        prev.frame = NSRect(x: bounds.width - 82, y: (h - 24) / 2, width: 24, height: 24)
        next.frame = NSRect(x: bounds.width - 56, y: (h - 24) / 2, width: 24, height: 24)
        done.frame = NSRect(x: bounds.width - 30, y: (h - 24) / 2, width: 24, height: 24)
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if sel == #selector(NSResponder.insertNewline(_:)) { (NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false) ? findPrev() : findNext(); return true }
        if sel == #selector(NSResponder.cancelOperation(_:)) { close(); return true }
        return false
    }

    @objc func search() { run(backwards: false, restart: true) }
    @objc func findNext() { run(backwards: false, restart: false) }
    @objc func findPrev() { run(backwards: true, restart: false) }
    @objc func close() { browser?.hideFind() }

    func run(backwards: Bool, restart: Bool) {
        guard let wv = browser?.current?.webView else { return }
        let q = field.stringValue
        if q.isEmpty { count.stringValue = ""; wv.evaluateJavaScript("getSelection().removeAllRanges()", completionHandler: nil); return }
        let js = """
        (function(q, back, restart){
          if (restart) { const s = getSelection(); s.removeAllRanges(); }
          const found = window.find(q, false, back, true, false, false, false);
          const text = (document.body && document.body.innerText || '').toLowerCase();
          let n = 0, i = -1; const l = q.toLowerCase();
          while ((i = text.indexOf(l, i + 1)) >= 0 && n < 9999) n++;
          return [found, n];
        })(\(MCPDispatcher.jsonString(q)), \(backwards), \(restart))
        """
        wv.evaluateJavaScript(js) { [weak self] r, _ in
            guard let a = r as? [Any], let n = a.last as? Int else { return }
            self?.count.stringValue = n == 0 ? "No results" : n == 1 ? "1 match" : "\(n) matches"
            self?.count.textColor = n == 0 ? .systemRed : .secondaryLabelColor
        }
    }
}

extension MCPDispatcher {
    static func jsonString(_ s: String) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: [s], options: [])) ?? Data("[\"\"]".utf8), encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }
}
