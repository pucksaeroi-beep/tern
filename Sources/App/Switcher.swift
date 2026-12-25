import AppKit

/// ⇧⌘K: one field that finds open tabs, commands, favorites and history.
final class Switcher: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared = Switcher()

    struct Item {
        enum Kind { case tab, command, favorite, history }
        let kind: Kind, title: String, detail: String
        var url: URL?, tab: Tab?, menu: NSMenuItem?
        var note = ""
    }

    final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
    private(set) var panel: Panel?
    private let field = NSTextField(), table = NSTableView(), scroll = NSScrollView()
    private let empty = label("Nothing found", size: 13, color: .secondaryLabelColor)
    private weak var browser: BrowserWindowController?
    private(set) var items: [Item] = []
    private var pool: [Item] = []
    private var asked = 0
    private let W: CGFloat = 640, rowH: CGFloat = 40, top: CGFloat = 54

    func toggle(_ b: BrowserWindowController) {
        if panel?.isVisible == true { return hide() }
        guard let win = b.window else { return }
        browser = b
        let p = panel ?? make(); panel = p
        p.appearance = win.appearance
        pool = collect(b)
        field.stringValue = ""
        search()
        let f = win.frame
        let w = min(W, f.width - 40)
        p.setFrameTopLeftPoint(NSPoint(x: f.midX - w / 2, y: f.maxY - min(110, f.height * 0.15)))
        win.addChildWindow(p, ordered: .above)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
    }

    func hide() {
        guard let p = panel, p.isVisible else { return }
        p.parent?.removeChildWindow(p)
        p.orderOut(nil)
        browser?.window?.makeKey()
    }
    func windowDidResignKey(_ n: Notification) { hide() }

    private func make() -> Panel {
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: W, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true; p.isReleasedWhenClosed = false
        p.title = "Quick Switcher"
        p.delegate = self
        let fx = NSVisualEffectView()
        fx.material = .menu; fx.state = .active; fx.wantsLayer = true
        fx.layer?.cornerRadius = 14; fx.layer?.masksToBounds = true
        p.contentView = fx
        let glass = NSImageView(image: sym("magnifyingglass", 16) ?? NSImage())
        glass.contentTintColor = .secondaryLabelColor
        glass.identifier = NSUserInterfaceItemIdentifier("glass")
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .systemFont(ofSize: 18)
        field.placeholderString = "Go to a tab, favorite, page or command"
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("i")))
        table.headerView = nil; table.style = .plain; table.rowHeight = rowH
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.dataSource = self; table.delegate = self
        table.target = self; table.action = #selector(clicked)
        table.refusesFirstResponder = true
        scroll.documentView = table; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        let line = NSBox(); line.boxType = .separator; line.identifier = NSUserInterfaceItemIdentifier("line")
        [glass, field, line, scroll, empty].forEach(fx.addSubview)
        return p
    }

    private func place() {
        guard let p = panel, let v = p.contentView else { return }
        let w = min(W, (browser?.window?.frame.width ?? W + 40) - 40)
        let n = CGFloat(max(1, min(9, items.count)))
        let h = top + n * rowH + 12
        let t = p.frame.maxY
        p.setFrame(NSRect(x: p.frame.minX, y: t - h, width: w, height: h), display: false)
        for s in v.subviews {
            if s.identifier?.rawValue == "glass" { s.frame = NSRect(x: 18, y: h - 37, width: 20, height: 20) }
            if s.identifier?.rawValue == "line" { s.frame = NSRect(x: 0, y: h - top, width: w, height: 1) }
        }
        field.frame = NSRect(x: 48, y: h - 40, width: w - 64, height: 26)
        scroll.frame = NSRect(x: 6, y: 6, width: w - 12, height: n * rowH)
        table.tableColumns[0].width = w - 12
        empty.isHidden = !items.isEmpty
        empty.frame = NSRect(x: 20, y: 16, width: w - 40, height: 20)
    }

    // MARK: what there is to find

    private func collect(_ b: BrowserWindowController) -> [Item] {
        let tabs = b.app.allTabs(includePrivate: b.isPrivate).filter { $0.owner?.isPrivate == b.isPrivate && $0 !== b.current }
            .sorted { $0.lastViewed > $1.lastViewed }
            .map { Item(kind: .tab, title: $0.displayTitle, detail: Switcher.short($0.url), url: $0.url, tab: $0, note: "Open tab") }
        let favs = Favorites.flatten(Store.shared.favorites).compactMap { f in f.url.flatMap { URL(string: $0) }.map { Item(kind: .favorite, title: f.title, detail: Switcher.short($0), url: $0, note: "Favorite") } }
        return tabs + commands() + favs
    }

    /// Everything the menu bar can do, so a new menu item is found here without being listed twice.
    private func commands() -> [Item] {
        var out: [Item] = [], seen = Set<String>()
        func walk(_ m: NSMenu, _ path: String) {
            for i in m.items where !i.isSeparatorItem && !i.isHidden {
                if let s = i.submenu { if m !== NSApp.mainMenu && s.delegate == nil { walk(s, i.title) }; continue }
                guard let a = i.action, !["Tab 1", "Quick Switcher…"].contains(i.title), a != #selector(BrowserWindowController.selectTabN(_:)), i.target != nil || browser?.validateMenuItem(i) != false, seen.insert(i.title).inserted else { continue }
                out.append(Item(kind: .command, title: i.title, detail: path, menu: i, note: Switcher.keys(i)))
            }
        }
        for t in NSApp.mainMenu?.items ?? [] {
            guard let m = t.submenu, !["Edit", "Favorites"].contains(m.title) else { continue }
            if m === NSApp.windowsMenu {
                // macOS adds every open window to this menu.
                for i in m.items where i.action == #selector(NSWindow.performMiniaturize(_:)) || i.action == #selector(NSWindow.performZoom(_:)) { out.append(Item(kind: .command, title: i.title, detail: m.title, menu: i, note: Switcher.keys(i))) }
            } else { walk(m, m.title) }
        }
        return out
    }

    static func short(_ u: URL?) -> String {
        guard let u = u, u.scheme != "tern" else { return "" }
        let s = u.absoluteString.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        return (s.hasPrefix("www.") ? String(s.dropFirst(4)) : s).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    static func keys(_ i: NSMenuItem) -> String {
        guard !i.keyEquivalent.isEmpty else { return "" }
        let m = i.keyEquivalentModifierMask
        return (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "") + (m.contains(.command) ? "⌘" : "")
            + (i.keyEquivalent == "\t" ? "⇥" : i.keyEquivalent.uppercased())
    }

    func type(_ q: String) { field.stringValue = q; search() }

    private func search() {
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        asked += 1
        let id = asked
        if q.isEmpty { return show(Array(pool.filter { $0.kind == .tab }.prefix(8)) + pool.filter { $0.kind == .command && ["Split View", "Reader View", "Task Manager", "New Private Window"].contains($0.title) }) }
        let found = rank(q, pool)
        show(found)
        guard browser?.isPrivate == false else { return }
        History.shared.search(q, limit: 12) { [weak self] h in
            guard let self = self, self.asked == id, self.panel?.isVisible == true else { return }
            let have = Set(found.compactMap { $0.url?.absoluteString })
            let more = h.filter { !have.contains($0.url) }.compactMap { i in URL(string: i.url).map { Item(kind: .history, title: i.title.isEmpty ? i.url : i.title, detail: Switcher.short($0), url: $0, note: "History") } }
            if !more.isEmpty { self.show(found + more, keep: true) }
        }
    }

    private func rank(_ q: String, _ list: [Item]) -> [Item] {
        var seen = Set<String>()
        return list.compactMap { i -> (Int, Item)? in
            guard let s = i.kind == .command ? Fuzzy.score(q, i.title) : Fuzzy.score(q, title: i.title, detail: i.detail) else { return nil }
            return (s + (i.kind == .tab ? 15 : i.kind == .command ? 5 : 0), i)
        }.enumerated().sorted { $0.element.0 != $1.element.0 ? $0.element.0 > $1.element.0 : $0.offset < $1.offset }.map { $0.element.1 }
            .filter { $0.kind != .favorite || seen.insert($0.url?.absoluteString ?? "").inserted }.prefix(40).map { $0 }
    }

    private func show(_ l: [Item], keep: Bool = false) {
        let row = keep ? table.selectedRow : 0
        items = l
        table.reloadData()
        place()
        if !l.isEmpty { select(min(max(0, row), l.count - 1)) }
    }

    private func select(_ r: Int) { table.selectRowIndexes(IndexSet(integer: r), byExtendingSelection: false); table.scrollRowToVisible(r) }

    // MARK: keys and clicks

    func controlTextDidChange(_ n: Notification) { search() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        let r = table.selectedRow, n = items.count
        switch sel {
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.insertTab(_:)): if n > 0 { select((r + 1) % n) }
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.insertBacktab(_:)): if n > 0 { select((r - 1 + n) % n) }
        case #selector(NSResponder.insertNewline(_:)): pick(r)
        case #selector(NSResponder.cancelOperation(_:)): hide()
        default: return false
        }
        return true
    }
    @objc private func clicked() { pick(table.clickedRow) }

    func pick(_ r: Int) {
        guard items.indices.contains(r), let b = browser else { return }
        let i = items[r]
        hide()
        switch i.kind {
        case .tab: if let t = i.tab { b.app.reveal(t) }
        case .command: if let m = i.menu, let a = m.action { DispatchQueue.main.async { b.window?.makeKeyAndOrderFront(nil); NSApp.sendAction(a, to: m.target, from: m) } }
        case .favorite, .history:
            guard let u = i.url else { return }
            // An empty new tab is reused, anything else is left as it is.
            if b.current?.url?.absoluteString == "tern://newtab" { b.navigate(to: u) } else { b.openTab(u, background: false, after: b.current) }
        }
    }

    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SwitcherRow() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let i = items[row], v = NSTableCellView(), w = t.tableColumns[0].width
        let icon = NSImageView()
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.image = i.kind == .command ? sym("command", 13) : Favicons.shared.icon(for: i.url) ?? (i.url?.scheme == "tern" ? NSApp.applicationIconImage : Favicons.placeholder(i.title))
        icon.contentTintColor = .secondaryLabelColor
        icon.frame = NSRect(x: 12, y: (rowH - 18) / 2, width: 18, height: 18)
        let note = label(i.note, size: 11.5, color: .secondaryLabelColor); note.alignment = .right
        let nw = min(120, note.intrinsicContentSize.width + 4)
        note.frame = NSRect(x: w - nw - 14, y: (rowH - 16) / 2, width: nw, height: 16)
        let room = w - nw - 66
        let a = label(i.title, size: 13.5), aw = min(ceil(a.intrinsicContentSize.width) + 4, i.detail.isEmpty ? room : room * 0.62)
        a.frame = NSRect(x: 42, y: (rowH - 18) / 2, width: aw, height: 18)
        let d = label(i.detail, size: 12, color: .secondaryLabelColor)
        d.frame = NSRect(x: 42 + aw + 8, y: (rowH - 16) / 2, width: max(0, room - aw - 8), height: 16)
        [icon, a, d, note].forEach(v.addSubview)
        return v
    }
}

private final class SwitcherRow: NSTableRowView {
    override func drawSelection(in r: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    override var isEmphasized: Bool { get { false } set {} }
}
