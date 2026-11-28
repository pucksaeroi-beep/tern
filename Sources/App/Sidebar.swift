import AppKit

private let tabDragType = NSPasteboard.PasteboardType("local.tern.tab")

/// Vertical tabs, like Edge: pinned tabs first, a header with collapse / new tab, drag to reorder.
final class TabSidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    weak var browser: BrowserWindowController?
    let table = NSTableView()
    let scroll = NSScrollView()
    let header = NSView()
    let footer = NewTabRow()
    let collapseBtn: NSButton
    let expandBtn = iconButton("sidebar.left", "Expand tabs (⌥⌘S)", nil, #selector(BrowserWindowController.toggleCollapse), size: 14)
    let newBtn: NSButton
    var collapsed = false { didSet { if !collapsed { peeking = false }; TabPeek.shared.hide(); table.reloadData(); needsLayout = true } }
    /// The collapsed strip is open over the page because the pointer is on it.
    var peeking = false { didSet { if peeking != oldValue { TabPeek.shared.hide(); updateOverlay(); table.reloadData(); needsLayout = true } } }
    /// Icons only: collapsed and not hover-expanded.
    var compact: Bool { collapsed && !peeking }
    var headerHeight: CGFloat = 40
    private let overlay = NSVisualEffectView()
    private var hoverArea: NSTrackingArea?
    private var hoverWork: DispatchWorkItem?
    private var menuOpen = false

    init(browser: BrowserWindowController) {
        self.browser = browser
        collapseBtn = iconButton("sidebar.left", "Collapse tabs (⌥⌘S)", nil, #selector(BrowserWindowController.toggleCollapse), size: 14)
        newBtn = iconButton("plus", "New tab (⌘T)", nil, #selector(BrowserWindowController.newTab), size: 14)
        super.init(frame: .zero)
        // The window's chrome (RootView) paints the sidebar background, so the sidebar, toolbar and favorites bar read as one surface.
        // Only a hover-expanded strip, which floats over the page, gets its own background and shadow.
        wantsLayer = true
        overlay.material = .sidebar
        overlay.blendingMode = .behindWindow   // the same material as the window chrome, so the open strip matches the rail
        overlay.state = .active
        overlay.isHidden = true
        overlay.autoresizingMask = [.width, .height]
        addSubview(overlay)
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        // macOS 11 defaults to the "inset" style, which pads every row and pushed the tabs past the sidebar's right edge.
        table.style = .plain
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.rowHeight = 36
        table.intercellSpacing = NSSize(width: 0, height: 3)
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([tabDragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.target = self
        table.action = #selector(clicked)
        table.menu = NSMenu()
        table.menu?.delegate = self
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        addSubview(scroll)
        addSubview(header)
        collapseBtn.target = browser; newBtn.target = browser
        header.addSubview(collapseBtn); header.addSubview(newBtn)
        for b in [collapseBtn, newBtn] { (b as? HoverButton)?.dragsWindow = true }
        footer.target = browser
        footer.action = #selector(BrowserWindowController.newTab)
        addSubview(footer)
        expandBtn.target = browser
        addSubview(expandBtn)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        overlay.frame = bounds
        collapseBtn.toolTip = peeking ? "Keep tabs open (⌥⌘S)" : "Collapse tabs (⌥⌘S)"
        header.frame = NSRect(x: 0, y: h - headerHeight, width: w, height: headerHeight)
        if compact {
            collapseBtn.isHidden = true
            newBtn.isHidden = true
        } else {
            collapseBtn.isHidden = false; newBtn.isHidden = false
            collapseBtn.frame = NSRect(x: w - 64, y: (headerHeight - 26) / 2 - 1, width: 28, height: 26)
            newBtn.frame = NSRect(x: w - 34, y: (headerHeight - 26) / 2 - 1, width: 28, height: 26)
        }
        // Like Edge, "+" sits right under the last tab; with many tabs the list scrolls and "+" stays at its bottom.
        expandBtn.isHidden = !compact
        expandBtn.frame = NSRect(x: (w - 32) / 2, y: 8, width: 32, height: 32)
        footer.compact = compact
        // The "+ New tab" row has the same size, inset and icon column as a tab row.
        let top = h - headerHeight - 4, floor: CGFloat = compact ? 48 : 8, btn: CGFloat = compact ? 32 : table.rowHeight
        let listH = ChromeLayout.tabListHeight(rows: table.numberOfRows, rowHeight: table.rowHeight + table.intercellSpacing.height, available: top - floor - btn - 2)
        scroll.frame = NSRect(x: 0, y: top - listH, width: w, height: listH)
        footer.frame = compact ? NSRect(x: (w - btn) / 2, y: scroll.frame.minY - btn - 2, width: btn, height: btn) : NSRect(x: 8, y: scroll.frame.minY - btn - table.intercellSpacing.height, width: w - 16, height: btn)
        table.frame.size.width = scroll.contentSize.width
        table.tableColumns.first?.width = scroll.contentSize.width
    }

    /// Scripted runs paint a solid chrome; match it when the strip floats over the page.
    var solid = false
    override func draw(_ r: NSRect) {
        guard solid, peeking else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.155, alpha: 1) : NSColor(white: 0.925, alpha: 1)).setFill(); bounds.fill()
        (dark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.12)).setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
    }

    private func updateOverlay() {
        overlay.isHidden = !peeking || solid
        needsDisplay = true
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = peeking ? 0.22 : 0
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 2, height: 0)
        layer?.masksToBounds = false
    }

    // MARK: hover to expand (Edge's auto-collapse): the strip opens over the page while the pointer is on it

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = hoverArea { removeTrackingArea(a) }
        hoverArea = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(hoverArea!)
    }

    private var pointerInside: Bool {
        guard let w = window else { return false }
        return bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }

    override func mouseEntered(with e: NSEvent) {
        hoverWork?.cancel()
        guard collapsed, !peeking, Store.shared.settings.sidebarHoverExpand else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.collapsed, self.pointerInside, NSEvent.pressedMouseButtons == 0 else { return }
            self.browser?.setPeeking(true)
        }
        hoverWork = work
        // A short pause, so passing over the strip on the way to the page doesn't open it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    override func mouseExited(with e: NSEvent) {
        hoverWork?.cancel()
        guard peeking else { return }
        let work = DispatchWorkItem { [weak self] in self?.closePeekIfOutside() }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    func closePeekIfOutside() {
        guard peeking, !menuOpen, !pointerInside else { return }
        // Still dragging a tab or the window: check again when the button is released.
        if NSEvent.pressedMouseButtons != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.closePeekIfOutside() }
            return
        }
        browser?.setPeeking(false)
    }

    func reload() {
        table.reloadData()
        needsLayout = true
    }

    func reloadTab(_ i: Int) {
        guard i >= 0, i < table.numberOfRows else { return reload() }
        if let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false) as? TabCell, let b = browser { cell.configure(b.tabs[i], selected: i == b.selectedIndex, collapsed: compact) }
        else { table.reloadData(forRowIndexes: IndexSet(integer: i), columnIndexes: IndexSet(integer: 0)) }
    }

    func scrollToSelected() { if let b = browser, b.selectedIndex >= 0 { table.scrollRowToVisible(b.selectedIndex) } }

    @objc func clicked() {
        let r = table.clickedRow
        TabPeek.shared.hide()
        if r >= 0 { browser?.select(r) }
    }

    func numberOfRows(in t: NSTableView) -> Int { browser?.tabs.count ?? 0 }

    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        guard let b = browser, row < b.tabs.count else { return nil }
        let cell = (t.makeView(withIdentifier: TabCell.ident, owner: self) as? TabCell) ?? TabCell()
        cell.sidebar = self
        cell.configure(b.tabs[row], selected: row == b.selectedIndex, collapsed: compact)
        return cell
    }

    func tableView(_ t: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRow() }
    func tableView(_ t: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    // drag to reorder (pinned and unpinned tabs stay in their own groups)
    func tableView(_ t: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem(); item.setString(String(row), forType: tabDragType); return item
    }
    func tableView(_ t: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if op == .on { t.setDropRow(row, dropOperation: .above) }
        return .move
    }
    func tableView(_ t: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let s = info.draggingPasteboard.pasteboardItems?.first?.string(forType: tabDragType), let from = Int(s) else { return false }
        browser?.moveTab(from: from, to: row)
        return true
    }
}

extension TabSidebar: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) { menuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        menuOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.closePeekIfOutside() }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let r = table.clickedRow
        guard let b = browser, r >= 0, r < b.tabs.count else {
            menu.addItem(withTitle: "New Tab", action: #selector(BrowserWindowController.newTab), keyEquivalent: "").target = browser
            return
        }
        let t = b.tabs[r]
        func add(_ title: String, _ sel: Selector) { let i = menu.addItem(withTitle: title, action: sel, keyEquivalent: ""); i.target = b; i.representedObject = t }
        add(t.pinned ? "Unpin Tab" : "Pin Tab", #selector(BrowserWindowController.menuTogglePin(_:)))
        add("Duplicate Tab", #selector(BrowserWindowController.menuDuplicate(_:)))
        add("Add to Favorites", #selector(BrowserWindowController.menuFavorite(_:)))
        add("Copy Link", #selector(BrowserWindowController.menuCopyLink(_:)))
        add("Move to New Window", #selector(BrowserWindowController.menuMoveToWindow(_:)))
        if !t.isAsleep && r != b.selectedIndex { add("Put Tab to Sleep", #selector(BrowserWindowController.menuSleep(_:))) }
        menu.addItem(.separator())
        add("Close Tab", #selector(BrowserWindowController.menuClose(_:)))
        add("Close Other Tabs", #selector(BrowserWindowController.menuCloseOthers(_:)))
        add("Close Tabs Below", #selector(BrowserWindowController.menuCloseBelow(_:)))
    }
}

final class PlainRow: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool { get { false } set {} }
}

final class TabCell: NSTableCellView {
    static let ident = NSUserInterfaceItemIdentifier("TabCell")
    weak var sidebar: TabSidebar?
    let icon = NSImageView()
    let title = NSTextField(labelWithString: "")
    let close = HoverButton(image: sym("xmark", 10, .semibold) ?? NSImage(), target: nil, action: nil)
    let badge = NSImageView()
    let spinner = NSProgressIndicator()
    let bg = NSView()
    private weak var tab: Tab?
    private var selected = false, collapsed = false, hover = false
    private var area: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        identifier = TabCell.ident
        wantsLayer = true
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        title.cell?.truncatesLastVisibleLine = true
        close.isBordered = false
        close.contentTintColor = .secondaryLabelColor
        close.target = self
        close.action = #selector(doClose)
        close.toolTip = "Close tab (⌘W)"
        badge.contentTintColor = .secondaryLabelColor
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 8
        bg.layer?.shadowOffset = NSSize(width: 0, height: -1)
        bg.layer?.shadowRadius = 2
        [bg, icon, title, close, badge, spinner].forEach(addSubview)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ t: Tab, selected s: Bool, collapsed c: Bool) {
        tab = t; selected = s; collapsed = c
        icon.image = t.favicon ?? (t.url?.scheme == "tern" ? NSApp.applicationIconImage : Favicons.placeholder(t.displayTitle))
        icon.alphaValue = t.isAsleep && !s ? 0.55 : 1
        title.stringValue = t.displayTitle
        title.textColor = t.isAsleep && !s ? .secondaryLabelColor : .labelColor
        title.font = .systemFont(ofSize: 13, weight: s ? .medium : .regular)
        // Collapsed tabs show a peek card on hover instead of the slow system tooltip.
        toolTip = c ? nil : t.displayTitle + (t.url.map { "\n" + $0.absoluteString } ?? "") + (t.isAsleep ? "\n(sleeping — reloads when you open it)" : "")
        if hover && c { TabPeek.shared.show(for: t, at: self) }
        if t.recording { badge.image = sym("record.circle", 11); badge.contentTintColor = .systemRed }
        else if t.playing { badge.image = sym("speaker.wave.2.fill", 11); badge.contentTintColor = .secondaryLabelColor }
        else if t.pinned { badge.image = sym("pin.fill", 10); badge.contentTintColor = .tertiaryLabelColor }
        else { badge.image = nil }
        if t.isLoading && !c { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        needsLayout = true
        needsDisplay = true
        updateLook()
    }

    /// Edge look: the selected tab is a raised card, hovered tabs get a faint wash.
    private func updateLook() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let card = dark ? NSColor(white: 1, alpha: 0.13) : NSColor(white: 1, alpha: 0.95)
        let wash = dark ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.05)
        bg.layer?.backgroundColor = (selected ? card : hover ? wash : .clear).cgColor
        bg.layer?.shadowColor = NSColor.black.cgColor
        bg.layer?.shadowOpacity = selected ? (dark ? 0.35 : 0.12) : 0
        close.isHidden = collapsed || !(hover || selected) || (tab?.pinned ?? false)
    }

    override func layout() {
        super.layout()
        let h = bounds.height
        // Collapsed: a square highlight around the icon, like Edge.
        let side = min(32, h)
        let r = collapsed ? NSRect(x: (bounds.width - side) / 2, y: (h - side) / 2, width: side, height: side) : bounds.insetBy(dx: 8, dy: 0)
        bg.frame = r
        let x0 = r.minX, W = r.maxX
        if collapsed {
            icon.frame = NSRect(x: x0 + (r.width - 18) / 2, y: (h - 18) / 2, width: 18, height: 18)
            icon.isHidden = false
            title.isHidden = true; badge.isHidden = tab?.recording != true
            badge.frame = NSRect(x: W - 9, y: r.maxY - 9, width: 11, height: 11)
            spinner.frame = .zero
        } else {
            title.isHidden = false; badge.isHidden = badge.image == nil
            icon.frame = NSRect(x: x0 + 10, y: (h - 16) / 2, width: 16, height: 16)
            spinner.frame = NSRect(x: x0 + 9, y: (h - 18) / 2, width: 18, height: 18)
            icon.isHidden = tab?.isLoading == true
            var right = W - 6
            if !close.isHidden { close.frame = NSRect(x: right - 22, y: (h - 22) / 2, width: 22, height: 22); right -= 24 }
            if !badge.isHidden { badge.frame = NSRect(x: right - 16, y: (h - 13) / 2, width: 14, height: 13); right -= 18 }
            title.frame = NSRect(x: x0 + 34, y: (h - 17) / 2, width: max(0, right - x0 - 36), height: 17)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateLook() }
    override func mouseEntered(with e: NSEvent) {
        hover = true; updateLook(); needsLayout = true
        if collapsed, !Store.shared.settings.sidebarHoverExpand, let t = tab { TabPeek.shared.show(for: t, at: self) }
    }
    override func mouseExited(with e: NSEvent) { hover = false; updateLook(); needsLayout = true; TabPeek.shared.hide(from: self) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { TabPeek.shared.hide(from: self) } }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { doClose() } }

    @objc func doClose() { if let t = tab { sidebar?.browser?.close(t) } }
}

/// Edge-style hover card for collapsed tabs: the page title and its site, right next to the icon.
final class TabPeek {
    static let shared = TabPeek()
    let panel: NSPanel
    private let title = NSTextField(labelWithString: "")
    private let host = NSTextField(labelWithString: "")
    private let icon = NSImageView()
    private weak var owner: NSView?
    private var pending: DispatchWorkItem?

    private init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 200, height: 44), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.title = "Tab Peek"
        panel.isReleasedWhenClosed = false
        let fx = NSVisualEffectView()
        fx.material = .menu
        fx.state = .active
        fx.blendingMode = .behindWindow
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 8
        fx.layer?.masksToBounds = true
        panel.contentView = fx
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        host.font = .systemFont(ofSize: 11)
        host.textColor = .secondaryLabelColor
        host.lineBreakMode = .byTruncatingMiddle
        icon.imageScaling = .scaleProportionallyUpOrDown
        [icon, title, host].forEach(fx.addSubview)
    }

    func show(for t: Tab, at v: NSView) {
        pending?.cancel()
        owner = v
        title.stringValue = t.displayTitle
        host.stringValue = TabPeekText.site(t.url, asleep: t.isAsleep)
        icon.image = t.favicon ?? (t.url?.scheme == "tern" ? NSApp.applicationIconImage : Favicons.placeholder(t.displayTitle))
        title.sizeToFit(); host.sizeToFit()
        let w = min(360, max(150, max(title.frame.width, host.frame.width) + 60)), h: CGFloat = 46
        icon.frame = NSRect(x: 12, y: (h - 18) / 2, width: 18, height: 18)
        title.frame = NSRect(x: 38, y: 24, width: w - 46, height: 16)
        host.frame = NSRect(x: 38, y: 7, width: w - 46, height: 14)
        let work = DispatchWorkItem { [weak self, weak v] in
            guard let self = self, let v = v, let win = v.window, self.owner === v else { return }
            let r = win.convertToScreen(v.convert(v.bounds, to: nil))
            self.panel.appearance = win.effectiveAppearance
            self.panel.setFrame(NSRect(x: r.maxX + 4, y: r.midY - h / 2, width: w, height: h), display: true)
            self.panel.orderFront(nil)
        }
        pending = work
        // A short delay, so sweeping the mouse down the strip doesn't flash every card.
        DispatchQueue.main.asyncAfter(deadline: .now() + (panel.isVisible ? 0 : 0.18), execute: work)
    }

    func hide(from v: NSView? = nil) {
        if let v = v, owner !== v { return }
        pending?.cancel(); owner = nil
        panel.orderOut(nil)
    }
}

/// "+ New tab" under the last tab. Expanded it lines up with a tab row: same 8pt inset, same rounded wash,
/// "+" in the favicon column and the label where tab titles start. Collapsed it is a square "+".
final class NewTabRow: HoverButton {
    private let plus = NSImageView()
    private let label = NSTextField(labelWithString: "New tab")
    var compact = false { didSet { label.isHidden = compact; needsLayout = true; needsDisplay = true } }

    init() {
        super.init(frame: .zero)
        title = ""; isBordered = false; imagePosition = .noImage
        toolTip = "New tab (⌘T)"
        plus.image = sym("plus", 13, .medium)
        plus.contentTintColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        addSubview(plus); addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Clicks on the icon or label belong to the button.
    override func hitTest(_ p: NSPoint) -> NSView? { frame.contains(p) ? self : nil }

    override func layout() {
        super.layout()
        let h = bounds.height
        plus.frame = compact ? NSRect(x: (bounds.width - 16) / 2, y: (h - 16) / 2, width: 16, height: 16)
                             : NSRect(x: 10, y: (h - 16) / 2, width: 16, height: 16)
        label.frame = NSRect(x: 34, y: (h - 17) / 2, width: max(0, bounds.width - 40), height: 17)
    }

    override func draw(_ r: NSRect) {
        guard hover && isEnabled else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 1, alpha: 0.06) : NSColor(white: 0, alpha: 0.05)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }
}
