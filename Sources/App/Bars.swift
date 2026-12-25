import AppKit
import WebKit

/// Edge-style favorites bar under the address bar. Folders open as menus.
/// Drag a button to sort it, or onto a folder to move it in; links and tabs dropped here become favorites.
final class FavoritesBar: NSView, NSMenuDelegate {
    weak var browser: BrowserWindowController?
    private var buttons: [FavButton] = []
    private let dropLine = NSView()
    private weak var dropFolder: FavButton?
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
        dropLine.fill(.controlAccentColor); dropLine.layer?.cornerRadius = 1; dropLine.isHidden = true
        addSubview(dropLine)
        registerForDraggedTypes([.ternFavorite, .URL])
        menu = NSMenu(); menu?.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternFavorites, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconChanged(_:)), name: .ternFavicon, object: nil)
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Brings the buttons in line with the favorites. Buttons that stay are kept: making all of them again took 20 ms,
    /// and used to happen each time any page loaded its icon.
    @objc func reload() {
        var old = Dictionary(buttons.map { ($0.favID, $0) }, uniquingKeysWith: { a, _ in a })
        let had = Set(buttons.map { ObjectIdentifier($0) })
        buttons = Store.shared.favorites.map { f in
            let b = old.removeValue(forKey: f.id) ?? make()
            show(f, on: b)
            return b
        }
        let keep = Set(buttons.map { ObjectIdentifier($0) })
        subviews.compactMap { $0 as? FavButton }.filter { !keep.contains(ObjectIdentifier($0)) }.forEach { $0.removeFromSuperview() }
        hint.isHidden = !buttons.isEmpty
        if keep != had { addSubview(dropLine, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }

    private func make() -> FavButton {
        let b = FavButton(title: "", target: self, action: #selector(clicked(_:)))
        b.isBordered = false
        b.font = .systemFont(ofSize: 12)
        b.imagePosition = .imageLeading
        b.imageHugsTitle = true
        b.contentTintColor = .secondaryLabelColor
        b.lineBreakMode = .byTruncatingTail
        let m = NSMenu(); m.delegate = self; b.menu = m
        addSubview(b)
        return b
    }

    private func show(_ f: Favorite, on b: FavButton) {
        let t = f.title.isEmpty ? (f.url ?? "") : f.title
        guard b.favID != f.id || b.title != t || b.url != f.url || b.isFolder != f.isFolder else { return }
        b.favID = f.id; b.url = f.url; b.isFolder = f.isFolder
        b.title = t
        b.toolTip = f.isFolder ? f.title : "\(f.title)\n\(f.url ?? "")"
        b.identifier = NSUserInterfaceItemIdentifier(f.id)
        b.image = FavoritesBar.icon(f)
        b.fit = nil
    }

    static func icon(_ f: Favorite) -> NSImage? {
        f.isFolder ? sym("folder", 12) : (Favicons.shared.icon(for: f.url.flatMap(URL.init)).map(small) ?? Favicons.placeholder(f.title, size: 14))
    }

    @objc private func iconChanged(_ n: Notification) {
        guard let k = n.object as? String else { return }
        for b in buttons where !b.isFolder && Favicons.key(b.url.flatMap(URL.init)) == k {
            if let i = Favicons.shared.icon(for: b.url.flatMap(URL.init)) { b.image = FavoritesBar.small(i) }
        }
    }

    static func small(_ i: NSImage) -> NSImage { let c = i.copy() as! NSImage; c.size = NSSize(width: 14, height: 14); return c }

    override func layout() {
        super.layout()
        var x: CGFloat = 8
        let h = bounds.height, maxX = bounds.width - 30
        var hidden = false
        for b in buttons {
            let w = min(b.fitting + 14, 180)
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
            i.image = icon(f)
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
        add("Manage Favorites…", #selector(AppDelegate.showFavorites))
        m.items.last?.target = NSApp.delegate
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
        guard let w = window else { return }
        askFields(title, fields, window: w, done: done)
    }

    // MARK: drag to sort

    /// Where a drop at `p` goes: into a folder (when over the middle of its button), or before index `index` on the bar.
    private func dropTarget(_ info: NSDraggingInfo) -> (folder: FavButton?, index: Int) {
        dropTarget(at: convert(info.draggingLocation, from: nil), dragged: info.draggingPasteboard.string(forType: .ternFavorite))
    }
    func dropTarget(at p: NSPoint, dragged: String?) -> (folder: FavButton?, index: Int) {
        let vis = buttons.enumerated().filter { !$0.element.isHidden }
        for (i, b) in vis where p.x >= b.frame.minX - 1 && p.x < b.frame.maxX + 1 {
            let inner = b.frame.insetBy(dx: b.frame.width * 0.22, dy: 0)
            if b.isFolder, b.favID != dragged, p.x >= inner.minX, p.x <= inner.maxX { return (b, i) }
            return (nil, p.x < b.frame.midX ? i : i + 1)
        }
        if let k = vis.first(where: { p.x < $0.element.frame.minX }) { return (nil, k.offset) }
        return (nil, (vis.last?.offset ?? -1) + 1)
    }

    private func showDrop(_ t: (folder: FavButton?, index: Int)?) {
        if dropFolder !== t?.folder { dropFolder?.active = false; dropFolder = t?.folder; dropFolder?.active = true }
        guard let t = t, t.folder == nil else { dropLine.isHidden = true; return }
        let vis = buttons.filter { !$0.isHidden }
        let x: CGFloat = t.index < buttons.count && !buttons[t.index].isHidden ? buttons[t.index].frame.minX - 2 : (vis.last.map { $0.frame.maxX + 1 } ?? 8)
        dropLine.frame = NSRect(x: x, y: (bounds.height - 20) / 2, width: 2, height: 20)
        dropLine.isHidden = false
    }

    override func draggingEntered(_ info: NSDraggingInfo) -> NSDragOperation { draggingUpdated(info) }
    override func draggingUpdated(_ info: NSDraggingInfo) -> NSDragOperation {
        let isFav = info.draggingPasteboard.string(forType: .ternFavorite) != nil
        guard isFav || info.draggingPasteboard.string(forType: .URL) != nil else { showDrop(nil); return [] }
        showDrop(dropTarget(info))
        return isFav ? .move : .copy
    }
    override func draggingExited(_ info: NSDraggingInfo?) { showDrop(nil) }
    override func draggingEnded(_ info: NSDraggingInfo) { showDrop(nil) }
    override func performDragOperation(_ info: NSDraggingInfo) -> Bool {
        let t = dropTarget(info)
        showDrop(nil)
        let parent = t.folder?.favID
        let index: Int? = t.folder == nil ? t.index : nil
        if let id = info.draggingPasteboard.string(forType: .ternFavorite) { return Favorites.move(id, to: parent, at: index, in: &Store.shared.favorites) }
        return FavoritesBar.dropURL(info.draggingPasteboard, into: parent, at: index)
    }

    /// Scripted runs: drop the bar item at `from` at x, as a real drag would (and leave the drop marker drawn when `show`).
    func scriptDrop(from: Int, x: CGFloat, show: Bool) -> Bool {
        guard from < buttons.count else { return false }
        let id = buttons[from].favID
        let t = dropTarget(at: NSPoint(x: x, y: bounds.midY), dragged: id)
        if show { showDrop(t); return true }
        return Favorites.move(id, to: t.folder?.favID, at: t.folder == nil ? t.index : nil, in: &Store.shared.favorites)
    }
    var hovered: [String] { buttons.filter { $0.hover }.map { $0.title } }
    func buttonFrame(_ i: Int) -> NSRect { i < buttons.count ? buttons[i].frame : .zero }

    /// A link, tab or address dropped from elsewhere becomes a new favorite.
    static func dropURL(_ pb: NSPasteboard, into parent: String?, at index: Int?) -> Bool {
        guard let s = pb.string(forType: .URL), let u = URL(string: s), u.scheme == "http" || u.scheme == "https" else { return false }
        if Favorites.find(url: s, in: Store.shared.favorites) != nil { return false }
        let name = pb.string(forType: .urlName).flatMap { $0.isEmpty ? nil : $0 } ?? u.host ?? s
        return Favorites.insert(Favorite(title: name, url: s), into: parent, at: index, in: &Store.shared.favorites)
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

    /// Finds and highlights matches itself (CSS Custom Highlight API, in Tern's isolated JS world) instead of using the
    /// page's `window.find` or the text selection: sites like Jenkins break those with `user-select: none` or by replacing
    /// `window.find`. All matches get a yellow mark, the current one orange. Falls back to WebKit's find on macOS < 14.2.
    static let findJS = """
    const st = (window.__ternFind ||= { q: null, ranges: [], i: -1 });
    const clear = () => { try { CSS.highlights.delete('tern-find'); CSS.highlights.delete('tern-find-cur'); } catch (e) {} st.q = null; st.ranges = []; st.i = -1; };
    if (q === '') { clear(); return { n: 0, i: -1 }; }
    if (!(window.CSS && CSS.highlights && window.Highlight)) return { n: -1, i: -1 };
    if (!st.sheet) {
      st.sheet = new CSSStyleSheet();
      st.sheet.replaceSync('::highlight(tern-find){background-color:#ffe36e;color:#000}::highlight(tern-find-cur){background-color:#ff9632;color:#000}');
    }
    const roots = [document];
    const stale = st.ranges.some((r) => !r.startContainer.isConnected);
    if (restart || stale || q !== st.q) {
      // Text is joined across inline elements (<b>dev</b><span>_aop01</span> reads "dev_aop01"); a new block
      // (table cell, div, li…) starts a new line, so matches never run from one cell into the next.
      const l = q.toLowerCase(), ranges = [];
      const skip = /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|TEXTAREA|SELECT|OPTION)$/;
      const disp = new Map();
      const blockOf = (el) => {
        for (let e = el; e; e = e.parentElement) {
          let d = disp.get(e);
          if (d === undefined) { d = getComputedStyle(e).display; disp.set(e, d); }
          if (!d.startsWith('inline') && d !== 'contents') return e;
        }
        return null;
      };
      const scan = (root) => {
        if (!root.adoptedStyleSheets.includes(st.sheet)) root.adoptedStyleSheets = [...root.adoptedStyleSheets, st.sheet];
        let text = '', segs = [], last = null;
        const w = document.createTreeWalker(root.body || root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
        for (let n = w.nextNode(); n; n = w.nextNode()) {
          if (n.nodeType === 1) {
            if (n.shadowRoot) scan(n.shadowRoot);
            if (n.tagName === 'BR' || n.tagName === 'IMG') text += '\\n';
            continue;
          }
          const p = n.parentElement;
          if (!p || skip.test(p.tagName) || !n.data || !p.getClientRects().length) continue;
          const b = blockOf(p);
          if (b !== last) { text += '\\n'; last = b; }
          segs.push([n, text.length]);
          text += n.data;
        }
        const t = text.toLowerCase();
        // the text node holding position i (binary search over segment starts)
        const at = (i) => { let lo = 0, hi = segs.length - 1; while (lo < hi) { const m = (lo + hi + 1) >> 1; if (segs[m][1] <= i) lo = m; else hi = m - 1; } return segs[lo]; };
        for (let i = t.indexOf(l); i >= 0 && ranges.length < 5000; i = t.indexOf(l, i + l.length)) {
          const a = at(i), z = at(i + l.length - 1);
          const r = new Range();
          r.setStart(a[0], i - a[1]);
          r.setEnd(z[0], Math.min(i + l.length - z[1], z[0].data.length));
          ranges.push(r);
        }
      };
      scan(document);
      const old = st.ranges[st.i];
      st.q = q; st.ranges = ranges;
      // Start from the first match at or below the top of the window, like Safari.
      st.i = -1;
      if (ranges.length) {
        if (restart || !old) { st.i = ranges.findIndex((r) => r.getBoundingClientRect().bottom >= 0); if (st.i < 0) st.i = 0; if (back) st.i = (st.i - 1 + ranges.length) % ranges.length; }
        else st.i = 0;
      }
    } else if (st.ranges.length) {
      st.i = (st.i + (back ? -1 : 1) + st.ranges.length) % st.ranges.length;
    }
    CSS.highlights.set('tern-find', new Highlight(...st.ranges));
    const cur = st.ranges[st.i];
    if (cur) {
      CSS.highlights.set('tern-find-cur', new Highlight(cur));
      const r = cur.getBoundingClientRect();
      if (r.top < 60 || r.bottom > innerHeight - 40 || r.left < 0 || r.right > innerWidth) cur.startContainer.parentElement.scrollIntoView({ block: 'center', inline: 'nearest' });
    } else CSS.highlights.delete('tern-find-cur');
    return { n: st.ranges.length, i: st.i };
    """

    func run(backwards: Bool, restart: Bool) {
        guard let wv = browser?.current?.webView else { return }
        let q = field.stringValue
        wv.callAsyncJavaScript(FindBar.findJS, arguments: ["q": q, "back": backwards, "restart": restart], in: nil, in: Web.shared.world) { [weak self] r in
            guard let self = self else { return }
            let d = (try? r.get()) as? [String: Any]
            let n = (d?["n"] as? NSNumber)?.intValue ?? -1, i = (d?["i"] as? NSNumber)?.intValue ?? -1
            if q.isEmpty { self.count.stringValue = ""; return }
            if n >= 0 { return self.show(n == 0 ? "No results" : "\(i + 1) of \(n)", bad: n == 0) }
            // No Highlight API (macOS < 14.2): WebKit's own find, which moves the selection.
            let cfg = WKFindConfiguration(); cfg.backwards = backwards; cfg.caseSensitive = false; cfg.wraps = true
            wv.find(q, configuration: cfg) { res in self.show(res.matchFound ? "Found" : "No results", bad: !res.matchFound) }
        }
    }

    private func show(_ s: String, bad: Bool) {
        count.stringValue = s
        count.textColor = bad ? .systemRed : .secondaryLabelColor
    }

    /// Removes the marks when the bar closes.
    static func clear(_ wv: WKWebView?) {
        wv?.callAsyncJavaScript(findJS, arguments: ["q": "", "back": false, "restart": true], in: nil, in: Web.shared.world, completionHandler: nil)
    }
}

extension MCPDispatcher {
    static func jsonString(_ s: String) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: [s], options: [])) ?? Data("[\"\"]".utf8), encoding: .utf8).map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }
}
