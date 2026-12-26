import AppKit

/// Back / forward / reload, the address bar, and the tool buttons.
final class Toolbar: NSView {
    weak var browser: BrowserWindowController?
    let back: NSButton, forward: NSButton, reload: NSButton
    let address = AddressBox()
    let capture: HoverButton
    let recLabel = NSTextField(labelWithString: "")
    let agent: NSButton, downloads: DownloadsButton, moreBtn: NSButton, codes: NSButton
    let progress = NSView()
    var leftInset: CGFloat = 0 { didSet { needsLayout = true } }
    private var progressValue: Double = 0

    init(browser: BrowserWindowController) {
        self.browser = browser
        back = iconButton("chevron.left", "Back (⌘[)", browser, #selector(BrowserWindowController.goBack), size: 15)
        forward = iconButton("chevron.right", "Forward (⌘])", browser, #selector(BrowserWindowController.goForward), size: 15)
        reload = iconButton("arrow.clockwise", "Reload (⌘R)", browser, #selector(BrowserWindowController.reloadOrStop), size: 14)
        capture = iconButton("record.circle", "Capture & record", browser, #selector(BrowserWindowController.showCaptureMenu(_:)), size: 15) as! HoverButton
        agent = iconButton("sparkles", "Agent — chat with this page (⌘⇧A)", browser, #selector(BrowserWindowController.toggleAgent), size: 15)
        downloads = styled(DownloadsButton(image: sym("arrow.down.circle", 15) ?? NSImage(), target: browser, action: #selector(BrowserWindowController.showDownloads(_:))), "Downloads (⌥⌘L)")
        codes = iconButton("lock.shield", "Authenticator codes — click one to copy (⌥⌘O)", browser, #selector(BrowserWindowController.showCodes(_:)), size: 15)
        moreBtn = iconButton("ellipsis", "More", browser, #selector(BrowserWindowController.showMoreMenu(_:)), size: 15)
        super.init(frame: .zero)
        recLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        recLabel.textColor = .systemRed
        recLabel.isHidden = true
        progress.wantsLayer = true
        progress.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        [back, forward, reload, address, capture, recLabel, codes, agent, downloads, moreBtn, progress].forEach(addSubview)
        for b in [back, forward, reload, capture, codes, agent, downloads, moreBtn] { (b as? HoverButton)?.dragsWindow = true }
        address.browser = browser
    }
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { window?.performZoom(nil) } else { super.mouseDown(with: e) }
    }
    override var mouseDownCanMoveWindow: Bool { true }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width, y = (h - 28) / 2
        var x: CGFloat = 8 + leftInset
        for b in [back, forward, reload] { b.frame = NSRect(x: x, y: y, width: 30, height: 28); x += 31 }
        var r = w - 8
        moreBtn.frame = NSRect(x: r - 30, y: y, width: 30, height: 28); r -= 32
        if !downloads.isHidden { downloads.frame = NSRect(x: r - 30, y: y, width: 30, height: 28); r -= 32 }
        agent.frame = NSRect(x: r - 30, y: y, width: 30, height: 28); r -= 32
        codes.frame = NSRect(x: r - 30, y: y, width: 30, height: 28); r -= 32
        if !recLabel.isHidden { recLabel.sizeToFit(); recLabel.frame = NSRect(x: r - recLabel.frame.width - 2, y: (h - 15) / 2, width: recLabel.frame.width, height: 15); r -= recLabel.frame.width + 4 }
        capture.frame = NSRect(x: r - 30, y: y, width: 30, height: 28); r -= 36
        address.frame = NSRect(x: x + 6, y: (h - 30) / 2, width: max(120, r - x - 6), height: 30)
        layoutProgress()
    }

    func setProgress(_ p: Double, loading: Bool) {
        progressValue = loading ? max(0.08, p) : 0
        progress.isHidden = !loading
        layoutProgress()
    }
    private func layoutProgress() {
        progress.frame = NSRect(x: 0, y: 0, width: bounds.width * CGFloat(progressValue), height: 2)
    }

    func setRecording(_ text: String?) {
        if let t = text {
            recLabel.stringValue = t; recLabel.isHidden = false
            capture.image = sym("stop.circle.fill", 15); capture.contentTintColor = .systemRed
            capture.toolTip = "Stop recording"
        } else {
            recLabel.isHidden = true
            capture.image = sym("record.circle", 15); capture.contentTintColor = .secondaryLabelColor
            capture.toolTip = "Capture & record"
        }
        needsLayout = true
    }
}

/// The rounded address field with a site icon, the saved-password key and the favorite star.
final class AddressBox: NSView, NSTextFieldDelegate {
    weak var browser: BrowserWindowController?
    let field = AddressField()
    let site: HoverButton
    let reader: HoverButton
    let key: HoverButton
    let star: HoverButton
    let zoom = NSButton(title: "", target: nil, action: nil)
    private let suggestions = SuggestionPanel()
    private var remoteTask: URLSessionDataTask?
    private var editing = false

    override init(frame: NSRect) {
        key = iconButton("key.fill", "Passwords & codes for this site", nil, #selector(BrowserWindowController.showKeyMenu(_:)), size: 12) as! HoverButton
        star = iconButton("star", "Add to favorites (⌘D)", nil, #selector(BrowserWindowController.toggleFavorite), size: 13) as! HoverButton
        site = iconButton("globe", "About this site", nil, #selector(BrowserWindowController.showSitePanel(_:)), size: 11) as! HoverButton
        reader = iconButton("doc.plaintext", "Reader view (⌥⌘R)", nil, #selector(BrowserWindowController.toggleReader), size: 13) as! HoverButton
        reader.isHidden = true
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 9
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = "Search Google or type a URL"
        field.delegate = self
        field.cell?.lineBreakMode = .byTruncatingTail
        field.cell?.usesSingleLineMode = true
        field.box = self
        zoom.bezelStyle = .inline
        zoom.controlSize = .small
        zoom.font = .systemFont(ofSize: 10, weight: .medium)
        zoom.isHidden = true
        zoom.action = #selector(BrowserWindowController.zoomReset)
        zoom.toolTip = "Reset zoom (⌘0)"
        [site, field, reader, key, star, zoom].forEach(addSubview)
        suggestions.onPick = { [weak self] s in self?.go(s) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        key.target = browser; star.target = browser; zoom.target = browser; site.target = browser; reader.target = browser
        updateColors()
    }
    override func viewDidChangeEffectiveAppearance() { updateColors() }
    func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = (self.editing ? NSColor.textBackgroundColor : NSColor.labelColor.withAlphaComponent(0.065)).cgColor
            self.layer?.borderWidth = self.editing ? 2 : 0
            self.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.6).cgColor
        }
    }

    override func layout() {
        super.layout()
        let h = bounds.height, w = bounds.width
        site.frame = NSRect(x: 4, y: (h - 24) / 2, width: 26, height: 24)
        var r = w - 4
        star.frame = NSRect(x: r - 26, y: (h - 24) / 2, width: 26, height: 24); r -= 26
        if !key.isHidden { key.frame = NSRect(x: r - 26, y: (h - 24) / 2, width: 26, height: 24); r -= 26 }
        if !reader.isHidden { reader.frame = NSRect(x: r - 26, y: (h - 24) / 2, width: 26, height: 24); r -= 26 }
        if !zoom.isHidden { zoom.sizeToFit(); zoom.frame = NSRect(x: r - zoom.frame.width - 2, y: (h - 18) / 2, width: zoom.frame.width, height: 18); r -= zoom.frame.width + 4 }
        field.frame = NSRect(x: 30, y: (h - 18) / 2, width: max(10, r - 32), height: 18)
    }

    func show(url: URL?, secure: Bool, isPrivate: Bool) {
        guard !editing else { return }
        field.stringValue = AddressInput.display(url)
        if url?.scheme == "tern" { site.image = sym("sparkle", 12) }
        else if isPrivate && (url == nil || field.stringValue.isEmpty) { site.image = sym("eyeglasses", 12) }
        else { site.image = sym(secure ? "lock.fill" : (url?.scheme == "http" || url?.scheme == "https" ? "exclamationmark.triangle" : "globe"), 11) }
        site.isEnabled = url?.scheme == "https" || url?.scheme == "http"
        site.toolTip = secure ? "Secure connection (HTTPS)" : url?.scheme == "http" ? "Not secure (HTTP)"
            : url?.scheme == "https" ? "Certificate not trusted by macOS — you chose to visit this site anyway" : nil
        field.placeholderString = isPrivate ? "Private window — search or type a URL" : "Search \(Store.shared.engine.name) or type a URL"
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func controlTextDidBeginEditing(_ n: Notification) { editing = true; updateColors() }
    func fieldFocused() { editing = true; updateColors() }

    func controlTextDidEndEditing(_ n: Notification) {
        editing = false; asked = ""; updateColors()
        suggestions.hide()
        if let b = browser { show(url: b.current?.url, secure: b.current?.isSecure ?? false, isPrivate: b.isPrivate) }
    }

    func controlTextDidChange(_ n: Notification) {
        let q = field.stringValue
        remoteTask?.cancel()
        History.shared.cancelSearch()
        asked = q; local = []; remote = []
        if q.trimmingCharacters(in: .whitespaces).isEmpty { suggestions.hide(); return }
        let first = localSuggestions(q)
        if browser?.isPrivate ?? false { local = first; refreshSuggestions() }
        else {
            // The database answers within a few milliseconds, off the main thread; the list is drawn once, with its answer.
            History.shared.search(q, limit: 8) { [weak self] h in
                guard let self = self, self.asked == q else { return }
                self.local = self.with(h, first); self.refreshSuggestions()
            }
        }
        guard Store.shared.settings.searchSuggestions, !(browser?.isPrivate ?? false), !q.contains("://"), let u = Store.shared.engine.suggestURL(for: q) else { return }
        remoteTask = URLSession.shared.dataTask(with: u) { [weak self] d, _, _ in
            guard let d = d, let j = try? JSONSerialization.jsonObject(with: d) as? [Any], j.count > 1, let list = j[1] as? [String] else { return }
            DispatchQueue.main.async {
                guard let self = self, self.asked == q else { return }
                self.remote = list
                if !self.local.isEmpty { self.refreshSuggestions() }
            }
        }
        remoteTask?.resume()
    }

    /// What was typed, and what is known about it so far: open tabs, favorites and history, then the search engine's ideas.
    private var asked = "", local: [Suggestion] = [], remote: [String] = []
    private func refreshSuggestions() {
        guard editing, field.stringValue == asked else { return }
        let have = Set(local.map { $0.title.lowercased() })
        suggestions.show(local + remote.filter { !have.contains($0.lowercased()) && $0.lowercased() != asked.lowercased() }.prefix(4).map {
            Suggestion(kind: .search, title: $0, detail: "", url: Store.shared.engine.url(for: $0), tab: nil)
        }, below: self)
    }

    func localSuggestions(_ q: String) -> [Suggestion] {
        let eng = Store.shared.engine
        let resolved = AddressInput.resolve(q, engine: eng)
        var out: [Suggestion] = []
        if let u = resolved, u.host != URL(string: eng.template)?.host || q.contains("://") {
            out.append(Suggestion(kind: .url, title: q, detail: u.absoluteString, url: u, tab: nil))
        } else {
            out.append(Suggestion(kind: .search, title: q, detail: "Search \(eng.name)", url: eng.url(for: q), tab: nil))
        }
        let lq = q.lowercased()
        var seen = Set(out.compactMap { $0.url?.absoluteString })
        if let b = browser {
            for t in b.app.allTabs(includePrivate: b.isPrivate) where t !== b.current {
                let s = (t.displayTitle + " " + (t.url?.absoluteString ?? "")).lowercased()
                if s.contains(lq), let u = t.url, !seen.contains(u.absoluteString) { seen.insert(u.absoluteString); out.append(Suggestion(kind: .tab, title: t.displayTitle, detail: "Switch to tab", url: u, tab: t)) }
                if out.count >= 4 { break }
            }
        }
        for f in Favorites.flatten(Store.shared.favorites) {
            guard let us = f.url, let u = URL(string: us), !seen.contains(us), (f.title + " " + us).lowercased().contains(lq) else { continue }
            seen.insert(us); out.append(Suggestion(kind: .favorite, title: f.title, detail: us, url: u, tab: nil))
            if out.count >= 6 { break }
        }
        return out
    }

    private func with(_ history: [History.Item], _ list: [Suggestion]) -> [Suggestion] {
        var out = list, seen = Set(list.compactMap { $0.url?.absoluteString })
        for h in history where out.count < 8 && !seen.contains(h.url) {
            seen.insert(h.url)
            if let u = URL(string: h.url) { out.append(Suggestion(kind: .history, title: h.title.isEmpty ? h.url : h.title, detail: h.url, url: u, tab: nil)) }
        }
        return out
    }

    func go(_ s: Suggestion?) {
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        let newTab = mods.contains(.option) || mods.contains(.command)
        asked = ""
        suggestions.hide()
        guard let b = browser else { return }
        if let s = s, s.kind == .tab, let t = s.tab { b.app.reveal(t); return }
        let url = s?.url ?? AddressInput.resolve(field.stringValue, engine: Store.shared.engine)
        guard let u = url else { return }
        editing = false; updateColors()
        window?.makeFirstResponder(b.current?.webView)
        if newTab { b.openTab(u, background: false, after: b.current) } else { b.navigate(to: u) }
    }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): if suggestions.visible { suggestions.move(1); preview(); return true }
        case #selector(NSResponder.moveUp(_:)): if suggestions.visible { suggestions.move(-1); preview(); return true }
        case #selector(NSResponder.insertNewline(_:)):
            go(suggestions.visible && suggestions.selected >= 0 ? suggestions.current : nil); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if suggestions.visible { asked = ""; suggestions.hide(); return true }
            if let b = browser { editing = false; show(url: b.current?.url, secure: b.current?.isSecure ?? false, isPrivate: b.isPrivate); window?.makeFirstResponder(b.current?.webView) }
            return true
        default: break
        }
        return false
    }

    private func preview() {
        guard let s = suggestions.current else { return }
        let text = s.kind == .search ? s.title : (s.url?.absoluteString ?? s.title)
        field.currentEditor()?.string = text
    }
}

final class AddressField: NSTextField {
    weak var box: AddressBox?
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            box?.fieldFocused()
            DispatchQueue.main.async { self.currentEditor()?.selectAll(nil) }
        }
        return ok
    }
}

struct Suggestion {
    enum Kind { case url, search, tab, favorite, history }
    let kind: Kind
    let title: String
    let detail: String
    let url: URL?
    let tab: Tab?
}

/// The drop-down under the address bar.
final class SuggestionPanel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private var panel: NSPanel?
    private let table = NSTableView()
    private var items: [Suggestion] = []
    var selected = -1
    var onPick: ((Suggestion) -> Void)?
    var visible: Bool { panel?.isVisible ?? false }
    var current: Suggestion? { selected >= 0 && selected < items.count ? items[selected] : nil }

    override init() {
        super.init()
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("s")))
        table.headerView = nil
        table.rowHeight = 30
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.target = self
        table.action = #selector(clicked)
        table.style = .plain
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        let fx = NSVisualEffectView()
        fx.material = .menu
        fx.state = .active
        fx.wantsLayer = true
        fx.layer?.cornerRadius = 10
        fx.layer?.masksToBounds = true
        let sc = NSScrollView()
        sc.documentView = table
        sc.drawsBackground = false
        sc.autoresizingMask = [.width, .height]
        fx.addSubview(sc)
        p.contentView = fx
        return p
    }

    func show(_ list: [Suggestion], below v: NSView) {
        items = list
        // First of all: resizing the panel or the column below makes the table ask for its rows, and with fewer rows than
        // before it asked for one that was gone — Tern crashed while typing after the window had changed size.
        table.reloadData()
        selected = -1
        guard let win = v.window, !list.isEmpty else { return hide() }
        if panel == nil { panel = makePanel() }
        let p = panel!
        let r = win.convertToScreen(v.convert(v.bounds, to: nil))
        let h = CGFloat(list.count) * 32 + 10
        p.setFrame(NSRect(x: r.minX, y: r.minY - h - 4, width: r.width, height: h), display: false)
        if let sc = p.contentView?.subviews.first { sc.frame = p.contentView!.bounds.insetBy(dx: 5, dy: 5) }
        table.tableColumns[0].width = r.width - 10
        if p.parent == nil { win.addChildWindow(p, ordered: .above) }
        p.orderFront(nil)
    }

    func hide() { if let p = panel { p.parent?.removeChildWindow(p); p.orderOut(nil) }; selected = -1 }

    func move(_ d: Int) {
        selected = max(-1, min(items.count - 1, selected + d))
        if selected >= 0 { table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false); table.scrollRowToVisible(selected) } else { table.deselectAll(nil) }
    }

    @objc func clicked() { let r = table.clickedRow; if r >= 0 && r < items.count { onPick?(items[r]) } }

    func numberOfRows(in t: NSTableView) -> Int { items.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let s = items[row]
        let v = NSTableCellView()
        let icon = NSImageView()
        switch s.kind {
        case .search: icon.image = sym("magnifyingglass", 12)
        case .tab: icon.image = sym("square.on.square", 12)
        case .url, .favorite, .history: icon.image = Favicons.shared.icon(for: s.url) ?? sym(s.kind == .favorite ? "star" : s.kind == .history ? "clock" : "globe", 12)
        }
        icon.contentTintColor = .secondaryLabelColor
        icon.frame = NSRect(x: 8, y: 7, width: 16, height: 16)
        let t1 = label(s.title, size: 13)
        let t2 = label(s.detail, size: 12, color: .secondaryLabelColor)
        let w = t.tableColumns[0].width
        t1.sizeToFit()
        let tw = min(t1.frame.width, w * 0.55)
        t1.frame = NSRect(x: 32, y: 6, width: tw, height: 18)
        t2.frame = NSRect(x: 32 + tw + 10, y: 6, width: max(0, w - tw - 52), height: 18)
        [icon, t1, t2].forEach(v.addSubview)
        return v
    }
}
