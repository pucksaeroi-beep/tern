import AppKit
import WebKit

/// One browser window: vertical tabs on the left, toolbar + favorites bar on top, the page, and the agent panel on the right.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    unowned let app: AppDelegate
    let isPrivate: Bool
    let isPopup: Bool
    private(set) var tabs: [Tab] = []
    private(set) var selectedIndex = -1
    var current: Tab? { selectedIndex >= 0 && selectedIndex < tabs.count ? tabs[selectedIndex] : nil }

    let root = RootView()
    private(set) var sidebar: TabSidebar!
    private(set) var toolbar: Toolbar!
    private(set) var favbar: FavoritesBar!
    /// The page's card; in split view the left one, with `rightHost` beside it.
    let contentHost = NSView()
    let rightHost = NSView()
    private let splitter = SplitDivider()
    private var splits: [Split] = []
    /// The web views on screen now.
    private var onScreen: [WKWebView] = []
    private var responderWatch: NSKeyValueObservation?
    private var infobars: [Infobar] = []
    private(set) var findBar: FindBar?
    private(set) var agent: AgentPanel?
    private let divider = SidebarDivider()
    var recording: Recording?
    var recTimer: Timer?

    init(app: AppDelegate, isPrivate: Bool, popup: Bool = false, frame: NSRect? = nil) {
        self.app = app; self.isPrivate = isPrivate; self.isPopup = popup
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let rect = frame ?? NSRect(x: 0, y: 0, width: 1280, height: 820)
        let w = NSWindow(contentRect: rect, styleMask: style, backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.minSize = NSSize(width: popup ? 320 : 560, height: 360)
        w.isMovableByWindowBackground = false
        w.tabbingMode = .disallowed
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        sidebar = TabSidebar(browser: self)
        toolbar = Toolbar(browser: self)
        favbar = FavoritesBar(browser: self)
        root.browser = self
        [contentHost, rightHost, splitter, toolbar, favbar].forEach(root.stage.addSubview)
        rightHost.isHidden = true; splitter.isHidden = true
        splitter.browser = self
        // The tab strip sits above the stage (page, toolbar, favorites bar), so a hover-expanded strip can float over them.
        root.addSubview(sidebar)
        root.addSubview(divider)
        divider.browser = self
        contentHost.wantsLayer = true
        contentHost.layer?.cornerRadius = BrowserWindowController.cardRadius
        contentHost.layer?.masksToBounds = true
        contentHost.layer?.borderWidth = 0.5
        root.cards = [contentHost, rightHost]
        w.contentView = root
        if frame == nil { w.center() }
        if popup { w.setContentSize(rect.size) }
        sidebar.collapsed = Store.shared.settings.sidebarCollapsed
        if isPrivate { root.privateTint = true }
        applyTheme()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .ternSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(faviconChanged), name: .ternFavicon, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(downloadsChanged), name: .ternDownloads, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(favoritesChanged), name: .ternFavorites, object: nil)
        toolbar.downloads.isHidden = popup
        holdTrafficLights()
        // Clicking into the other page of a split makes its tab the current one.
        responderWatch = w.observe(\.firstResponder) { [weak self] w, _ in
            guard let self = self, let s = self.currentSplit, let v = w.firstResponder as? NSView else { return }
            for t in [s.left, s.right] { if let t = t, t !== self.current, let wv = t.webView, v.isDescendant(of: wv) { self.focusPane(t) } }
        }
        if app.scripted { root.solidBackground = true; sidebar.solid = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    static let cardMargin: CGFloat = ChromeLayout.cardMargin
    static let cardRadius: CGFloat = 8

    /// The tab strip's width while its edge is being dragged.
    var liveSidebarWidth: CGFloat?
    private var fullSidebarWidth: Double { liveSidebarWidth.map { Double($0) } ?? Store.shared.settings.sidebarWidth }
    var sidebarWidth: CGFloat { isPopup ? 0 : ChromeLayout.reserved(collapsed: sidebar.collapsed, width: fullSidebarWidth) }

    private var stripWidth: CGFloat { ChromeLayout.shown(collapsed: sidebar.collapsed, peeking: sidebar.peeking, width: fullSidebarWidth) }

    /// Open or close the collapsed tab strip over the page (hover to expand, like Edge).
    func setPeeking(_ on: Bool) {
        guard sidebar.peeking != on, sidebar.collapsed, !isPopup else { return }
        root.covered = 0   // whole again while the strip moves
        sidebar.slide(open: on, to: ChromeLayout.shown(collapsed: true, peeking: on, width: Store.shared.settings.sidebarWidth)) { [weak self] in self?.layoutAll() }
    }

    func layoutAll() {
        let b = root.bounds
        let full = window?.styleMask.contains(.fullScreen) ?? false
        let sw = sidebarWidth
        let aw: CGFloat = agent.map { $0.isHidden ? 0 : min($0.width, $0.maxWidth()) } ?? 0
        sidebar.isHidden = isPopup
        sidebar.headerHeight = 40
        if sidebar.sliding { sidebar.frame.size.height = b.height } else { sidebar.frame = NSRect(x: 0, y: 0, width: stripWidth, height: b.height) }
        root.covered = sidebar.peeking && !sidebar.sliding ? stripWidth : 0
        divider.frame = NSRect(x: sw - 3, y: 0, width: 6, height: b.height)
        divider.isHidden = isPopup || sidebar.collapsed
        let mx = sw, mw = b.width - sw - aw
        var top = b.height
        let tbh: CGFloat = 40
        // Leave room for the traffic lights when the toolbar reaches the window's left edge.
        toolbar.leftInset = full ? 0 : isPopup ? 72 : sidebar.collapsed ? max(0, 78 - sw) : 0
        toolbar.frame = NSRect(x: mx, y: top - tbh, width: mw, height: tbh); top -= tbh
        let showFav = !isPopup && Store.shared.settings.showFavoritesBar
        favbar.isHidden = !showFav
        if showFav { favbar.frame = NSRect(x: mx, y: top - 28, width: mw, height: 28); top -= 28 }
        for ib in infobars { ib.frame = NSRect(x: mx, y: top - 36, width: mw, height: 36); top -= 36 }
        // The page sits on a rounded card inset from the chrome, like Edge with vertical tabs.
        let m: CGFloat = (isPopup || full) ? 0 : BrowserWindowController.cardMargin
        let cardRight = aw > 0 ? m / 2 : m
        contentHost.layer?.cornerRadius = m > 0 ? BrowserWindowController.cardRadius : 0
        let left: CGFloat = isPopup ? m : 0   // the tab strip already spaces the card from the left edge
        let card = NSRect(x: mx + left, y: m, width: max(0, mw - cardRight - left), height: max(0, top - m))
        let s = currentSplit
        rightHost.isHidden = s == nil; splitter.isHidden = s == nil
        if let s = s {
            let w = SplitLayout.widths(total: card.width, ratio: s.ratio)
            contentHost.frame = NSRect(x: card.minX, y: card.minY, width: w.left, height: card.height)
            splitter.frame = NSRect(x: card.minX + w.left, y: card.minY, width: SplitLayout.gap, height: card.height)
            rightHost.frame = NSRect(x: card.maxX - w.right, y: card.minY, width: w.right, height: card.height)
            rightHost.layer?.cornerRadius = contentHost.layer?.cornerRadius ?? 0
            s.left?.webView?.frame = contentHost.bounds
            s.right?.webView?.frame = rightHost.bounds
        } else {
            contentHost.frame = card
            current?.webView?.frame = contentHost.bounds
        }
        let host = s != nil && s?.right === current ? rightHost : contentHost
        if let f = findBar { let w = min(360, host.frame.width - 24); f.frame = NSRect(x: host.frame.maxX - w - 12, y: top - 48, width: w, height: 40) }
        if let a = agent, !a.isHidden { a.frame = NSRect(x: b.width - aw + m / 2, y: m, width: aw - m - m / 2, height: b.height - 2 * m) }
        if !full && !isPopup { positionTrafficLights() }
    }

    /// AppKit lays its title bar out again whenever the window's title changes (every tab switch), which made the traffic lights
    /// jump 4 points up until something else moved.
    private func holdTrafficLights() {
        guard !isPopup, let b = window?.standardWindowButton(.closeButton), let c = b.superview?.superview else { return }
        for v in [b, c] {
            v.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(titleBarMoved), name: NSView.frameDidChangeNotification, object: v)
        }
    }
    private var placingLights = false
    /// Not from inside AppKit's own layout, which would win: the window's next layout pass, still before anything is drawn.
    @objc private func titleBarMoved() { if !placingLights { root.needsLayout = true } }

    func positionTrafficLights() {
        guard let w = window, let close = w.standardWindowButton(.closeButton), let container = close.superview?.superview else { return }
        placingLights = true
        defer { placingLights = false }
        let h: CGFloat = 40
        var f = container.frame
        f.size.height = h; f.origin.y = w.frame.height - h
        container.frame = f
        let types: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        for (i, t) in types.enumerated() {
            guard let b = w.standardWindowButton(t) else { continue }
            b.setFrameOrigin(NSPoint(x: 14 + CGFloat(i) * 20, y: (h - b.frame.height) / 2))
        }
    }

    func windowDidResize(_ n: Notification) { layoutAll() }
    func windowDidExitFullScreen(_ n: Notification) { layoutAll() }
    func windowDidEnterFullScreen(_ n: Notification) { layoutAll() }
    func windowDidResignKey(_ n: Notification) { sidebar.closePeekIfOutside() }
    func windowDidBecomeKey(_ n: Notification) { app.lastKey = self; current?.lastViewed = Date() }

    func windowWillClose(_ n: Notification) {
        recording?.stop { _, _ in }
        agent?.stop()
        for t in tabs { app.rememberClosed(t, from: self) }
        tabs.forEach { $0.sleep() }
        app.windowClosed(self)
    }

    @objc func settingsChanged() {
        sidebar.collapsed = Store.shared.settings.sidebarCollapsed
        applyTheme()
        layoutAll()
    }
    @objc func faviconChanged(_ n: Notification) { if let k = n.object as? String { sidebar.iconChanged(k) } }
    @objc func favoritesChanged() { updateToolbar() }
    @objc func downloadsChanged() {
        downloadsPanel.refresh()
    }

    private var theme = ""
    func applyTheme() {
        guard theme != Store.shared.settings.theme else { return }
        theme = Store.shared.settings.theme
        window?.appearance = theme == "light" ? NSAppearance(named: .aqua) : theme == "dark" ? NSAppearance(named: .darkAqua) : nil
    }

    // MARK: tabs

    /// Is this tab's page on screen in this window?
    func isShown(_ t: Tab) -> Bool { t === current || currentSplit?.has(t) == true }

    // MARK: split view

    func split(of t: Tab?) -> Split? { t.flatMap { t in splits.first { $0.has(t) } } }
    var currentSplit: Split? { split(of: current) }

    /// Puts the current tab's page on its card, together with the page it is paired with.
    private func showPages() {
        let s = currentSplit
        let want: [(Tab, NSView)] = s.map { s in [(s.left, contentHost), (s.right, rightHost)].compactMap { p in p.0.map { ($0, p.1) } } } ?? current.map { [($0, contentHost)] } ?? []
        let views = want.map { $0.0.ensureWebView() }
        for w in onScreen where !views.contains(w) { w.removeFromSuperview() }
        onScreen = views
        for (i, w) in views.enumerated() where w.superview !== want[i].1 { w.frame = want[i].1.bounds; want[i].1.addSubview(w) }
        if rightHost.isHidden != (s == nil) || s != nil { layoutAll() }
        markPane()
    }

    /// The current page of a split has an accent edge.
    func markPane() {
        let s = currentSplit
        for h in [contentHost, rightHost] {
            let on = s != nil && (h === rightHost) == (s?.right === current)
            h.layer?.borderWidth = on ? 2 : 0.5
            if on { root.effectiveAppearance.performAsCurrentDrawingAppearance { h.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor } }
            else { h.layer?.borderColor = root.cardEdge }
        }
    }

    /// The other page of the split was clicked: everything around the pages follows it, the pages themselves stay put.
    private func focusPane(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        current?.lastViewed = Date(); t.lastViewed = Date()
        selectedIndex = i
        layoutAll(); markPane()
        sidebar.reload(); updateToolbar(); agent?.tabChanged()
        app.sessionChanged()
    }

    private func pair(_ a: Tab, _ b: Tab) {
        guard !isPopup, a !== b else { return }
        splits.removeAll { $0.has(a) || $0.has(b) }
        splits.append(Split(a, b))
    }
    private func unpair(_ t: Tab) { splits.removeAll { $0.has(t) } }

    @objc func toggleSplit() {
        guard let cur = current, !isPopup else { return }
        if currentSplit != nil { unpair(cur); select(selectedIndex); return }
        let t = addTab(url: URL(string: "tern://newtab"), background: true, at: selectedIndex + 1)
        pair(cur, t)
        reveal(t)
    }
    @objc func swapSplit() {
        guard let s = currentSplit else { return }
        (s.left, s.right) = (s.right, s.left); s.ratio = 1 - s.ratio
        showPages()
        app.sessionChanged()
    }
    @objc func menuSplitWith(_ i: NSMenuItem) { if let t = tab(i) { splitWith(t) } }
    func splitWith(_ t: Tab) { if let cur = current { pair(cur, t); select(selectedIndex) } }
    @objc func menuUnsplit(_ i: NSMenuItem) { if let t = tab(i) { unpair(t); select(selectedIndex) } }
    func setSplitRatio(_ x: CGFloat) {
        guard let s = currentSplit else { return }
        s.ratio = SplitLayout.ratio(x: x - contentHost.frame.minX, total: rightHost.frame.maxX - contentHost.frame.minX)
        layoutAll()
    }

    // MARK: sound, reader, switcher, site panel

    func setMuted(_ t: Tab, _ on: Bool) { t.muted = on; tabChanged(t) }
    @objc func menuMute(_ i: NSMenuItem) { if let t = tab(i) { setMuted(t, !t.muted) } }
    @objc func toggleMuteCurrent() { if let t = current { setMuted(t, !t.muted) } }
    @objc func togglePiP() {
        // From another tab, bring back the video that floats now.
        let t = tabs.first { $0.inPiP } ?? current
        t?.togglePiP { [weak self] ok in if !ok { self?.info("No video to float on this page. Start playing it first.", icon: "pip", autoHide: 5) } }
    }
    @objc func toggleReader() {
        guard let t = current, t.webView != nil, t.url?.scheme != "tern" else { return }
        t.toggleReader { [weak self] e in if let e = e { self?.info(e.localizedDescription, icon: "doc.plaintext", autoHide: 5) } }
    }
    @objc func showSwitcher() { Switcher.shared.toggle(self) }
    @objc func showSitePanel(_ b: NSButton) { if let t = current { SitePanel.toggle(t, from: b) } }

    /// Last session's tabs, all at once and before the window shows (one by one took 100 ms for 40 tabs).
    func restore(_ s: SavedWindow) {
        let all = s.tabs.map { Tab(owner: self, url: URL(string: $0.url), title: $0.title, pinned: $0.pinned, lastViewed: $0.lastViewed, isPrivate: isPrivate) }
        guard !all.isEmpty else { return }
        let sel = all[min(max(0, s.selected), all.count - 1)]
        tabs = all.filter { $0.pinned } + all.filter { !$0.pinned }
        selectedIndex = tabs.firstIndex { $0 === sel } ?? 0
        for p in s.splits ?? [] where all.indices.contains(p.left) && all.indices.contains(p.right) && p.left != p.right { splits.append(Split(all[p.left], all[p.right], p.ratio)) }
        sidebar.reload()
        updateToolbar()
        // Show the window first: starting WebKit takes 80 ms, and nothing would be on screen until then.
        DispatchQueue.main.async { [weak self] in DispatchQueue.main.async { if let s = self, s.current === sel, sel.isAsleep { s.select(s.selectedIndex) } } }
    }

    var pinnedCount: Int { tabs.filter { $0.pinned }.count }

    @discardableResult
    func addTab(url: URL?, title: String = "", pinned: Bool = false, lastViewed: Date = Date(), popup: WKWebViewConfiguration? = nil, background: Bool, at index: Int? = nil, after: Tab? = nil) -> Tab {
        let t = Tab(owner: self, url: url, title: title, pinned: pinned, lastViewed: lastViewed, isPrivate: isPrivate, popup: popup)
        var i = index ?? (after.flatMap { a in tabs.firstIndex { $0 === a }.map { $0 + 1 } } ?? tabs.count)
        if after != nil { while i < tabs.count && tabs[i].openerID == after!.id { i += 1 } }
        i = pinned ? min(i, pinnedCount) : max(i, pinnedCount)
        i = min(i, tabs.count)
        t.openerID = after?.id
        tabs.insert(t, at: i)
        if selectedIndex >= i { selectedIndex += 1 }
        sidebar.reload()
        if !background || selectedIndex < 0 { select(i) }
        app.sessionChanged()
        return t
    }

    func openTab(_ u: URL, background: Bool, after: Tab?) {
        addTab(url: u, background: background, after: after ?? current)
    }

    @objc func newTab() {
        addTab(url: URL(string: "tern://newtab"), background: false)
        DispatchQueue.main.async { self.toolbar.address.focus() }
    }

    func select(_ i: Int) {
        guard i >= 0, i < tabs.count else { return }
        let old = current
        if old !== tabs[i] { old?.lastViewed = Date(); [split(of: old)?.left, split(of: old)?.right].forEach { $0?.lastViewed = Date() } }
        selectedIndex = i
        let t = tabs[i]
        t.lastViewed = Date()
        let wv = t.ensureWebView()
        showPages()
        if let f = findBar { root.stage.addSubview(f, positioned: .above, relativeTo: nil) }
        sidebar.reload()
        sidebar.scrollToSelected()
        updateToolbar()
        if t.url?.scheme == "tern" && t.url?.host == "newtab" { DispatchQueue.main.async { self.toolbar.address.focus() } }
        else { window?.makeFirstResponder(wv) }
        agent?.tabChanged()
        app.sessionChanged()
    }

    func reveal(_ t: Tab) { if let i = tabs.firstIndex(where: { $0 === t }) { select(i) } }

    func close(_ t: Tab) {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return }
        if t.recording { stopRecording() }
        app.rememberClosed(t, from: self)
        let wasSelected = i == selectedIndex, wasShown = isShown(t)
        let beside = split(of: t).map { $0.left === t ? $0.right : $0.left } ?? nil
        unpair(t)
        t.sleep()
        tabs.remove(at: i)
        if tabs.isEmpty { selectedIndex = -1; window?.close(); return }
        if wasSelected {
            selectedIndex = -1
            let opener = t.openerID.flatMap { id in tabs.firstIndex { $0.id == id } }
            select(beside.flatMap { b in tabs.firstIndex { $0 === b } } ?? (i < tabs.count ? i : (opener ?? tabs.count - 1)))
        } else {
            if i < selectedIndex { selectedIndex -= 1 }
            if wasShown { select(selectedIndex) } else { sidebar.reload() }
        }
        app.sessionChanged()
    }

    /// A link that opened a tab of its own only to download a file leaves an empty page behind.
    func closeIfOnlyDownload(_ t: Tab) {
        guard let w = t.webView, w.backForwardList.currentItem == nil, tabs.count > 1 || isPopup else { return }
        // Not while WebKit is still handing the download over.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self, weak t] in
            guard let self = self, let t = t, t.webView?.backForwardList.currentItem == nil, t.webView?.isLoading == false, self.tabs.count > 1 || self.isPopup else { return }
            if t === self.current, let i = self.tabs.firstIndex(where: { $0.id == t.openerID }) { self.select(i) }
            t.url = nil   // nothing to reopen
            self.close(t)
        }
    }

    /// Takes a tab out of this window without closing its page (used to move it to another window).
    func detach(_ t: Tab) -> Tab? {
        guard let i = tabs.firstIndex(where: { $0 === t }) else { return nil }
        let wasShown = isShown(t)
        unpair(t)
        t.webView?.removeFromSuperview()
        onScreen.removeAll { $0 === t.webView }
        tabs.remove(at: i)
        if tabs.isEmpty { selectedIndex = -1; window?.close(); return t }
        if i == selectedIndex { selectedIndex = -1; select(min(i, tabs.count - 1)) } else {
            if i < selectedIndex { selectedIndex -= 1 }
            if wasShown { select(selectedIndex) }
        }
        sidebar.reload()
        return t
    }

    func adopt(_ t: Tab) {
        t.owner = self
        tabs.append(t)
        sidebar.reload()
        select(tabs.count - 1)
    }

    func moveTab(from: Int, to: Int) {
        guard from >= 0, from < tabs.count else { return }
        let t = tabs[from]
        let sel = current
        var dest = to > from ? to - 1 : to
        let pc = pinnedCount - (t.pinned ? 1 : 0)
        dest = t.pinned ? min(dest, pc) : max(dest, pc)
        tabs.remove(at: from)
        tabs.insert(t, at: min(dest, tabs.count))
        selectedIndex = tabs.firstIndex { $0 === sel } ?? 0
        sidebar.reload()
        app.sessionChanged()
    }

    func tabChanged(_ t: Tab) {
        if let i = tabs.firstIndex(where: { $0 === t }) { sidebar.reloadTab(i) }
        if t === current { updateToolbar(); agent?.tabChanged() }
        app.sessionChanged()
    }

    func tabProgress(_ t: Tab) { if t === current { toolbar.setProgress(t.progress, loading: t.isLoading) } }

    func updateToolbar() {
        let t = current
        toolbar.back.isEnabled = t?.webView?.canGoBack ?? false
        toolbar.forward.isEnabled = t?.webView?.canGoForward ?? false
        let loading = t?.isLoading ?? false
        toolbar.reload.image = sym(loading ? "xmark" : "arrow.clockwise", loading ? 13 : 14)
        toolbar.reload.toolTip = loading ? "Stop" : "Reload (⌘R)"
        toolbar.setProgress(t?.progress ?? 0, loading: loading)
        toolbar.address.show(url: t?.url, secure: t?.isSecure ?? false, isPrivate: isPrivate)
        let fav = t?.url.flatMap { Favorites.find(url: $0.absoluteString, in: Store.shared.favorites) } != nil
        toolbar.address.star.image = sym(fav ? "star.fill" : "star", 13)
        toolbar.address.star.contentTintColor = fav ? .systemYellow : .secondaryLabelColor
        toolbar.address.star.isHidden = t?.url == nil || t?.url?.scheme == "tern"
        let hasLogins = !(t.map { Vault.shared.data.logins(for: $0.host) }?.isEmpty ?? true)
        let showKey = !isPrivate && (t?.hasLoginForm == true || t?.hasOTPField == true || hasLogins)
        if toolbar.address.key.isHidden == showKey { toolbar.address.key.isHidden = !showKey; toolbar.address.needsLayout = true }
        toolbar.address.reader.isHidden = !(t?.article == true || t?.reading == true)
        toolbar.address.reader.active = t?.reading == true
        toolbar.address.reader.contentTintColor = t?.reading == true ? .controlAccentColor : .secondaryLabelColor
        let z = t?.webView?.pageZoom ?? 1
        toolbar.address.zoom.isHidden = abs(z - 1) < 0.01
        toolbar.address.zoom.title = "\(Int((z * 100).rounded()))%"
        toolbar.address.needsLayout = true
        let name = t?.displayTitle ?? "Tern"
        if window?.title != name { window?.title = name }
    }

    func navigate(to u: URL) {
        guard let t = current else { return openTab(u, background: false, after: nil) }
        t.load(u)
        window?.makeFirstResponder(t.webView)
    }

    // MARK: toolbar actions

    @objc func goBack() { current?.webView?.goBack() }
    @objc func goForward() { current?.webView?.goForward() }
    @objc func reloadOrStop() { if current?.isLoading == true { current?.webView?.stopLoading() } else { current?.webView?.reload() } }
    @objc func reloadHard() { current?.webView?.reloadFromOrigin() }
    @objc func goHome() { navigate(to: URL(string: "tern://newtab")!) }
    @objc func focusAddress() { toolbar.address.focus() }
    @objc func closeCurrentTab() { if let t = current { close(t) } else { window?.close() } }
    @objc func nextTab() { if !tabs.isEmpty { select((selectedIndex + 1) % tabs.count) } }
    @objc func prevTab() { if !tabs.isEmpty { select((selectedIndex - 1 + tabs.count) % tabs.count) } }
    @objc func selectTabN(_ s: NSMenuItem) { let n = s.tag; if n == 9 { select(tabs.count - 1) } else if n - 1 < tabs.count { select(n - 1) } }

    @objc func toggleCollapse() { Store.shared.settings.sidebarCollapsed.toggle() }
    @objc func toggleFavoritesBar() { Store.shared.settings.showFavoritesBar.toggle() }

    static let zoomSteps: [CGFloat] = [0.5, 0.67, 0.75, 0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3]
    @objc func zoomIn() { zoomStep(1) }
    @objc func zoomOut() { zoomStep(-1) }
    @objc func zoomReset() { setZoom(1) }
    func zoomStep(_ d: Int) {
        let z = current?.webView?.pageZoom ?? 1
        let steps = BrowserWindowController.zoomSteps
        let i = steps.firstIndex { $0 >= z - 0.001 } ?? 5
        let ni = d > 0 ? min(steps.count - 1, (steps[i] > z + 0.001 ? i : i + 1)) : max(0, i - 1)
        setZoom(steps[ni])
    }
    func setZoom(_ z: CGFloat) {
        guard let wv = current?.webView else { return }
        wv.pageZoom = z
        if let h = current?.url?.host { UserDefaults.standard.set(Double(z), forKey: "zoom." + h) }
        updateToolbar()
    }

    lazy var favPopover = FavoritePopover()
    /// The star / ⌘D: saves the page (into the folder used last time) and opens the popover to rename it, pick a folder or remove it.
    @objc func toggleFavorite() {
        guard let t = current, let u = t.url, u.scheme != "tern" else { return }
        if favPopover.popover.isShown { favPopover.popover.performClose(nil); return }
        var isNew = false
        var f = Favorites.find(url: u.absoluteString, in: Store.shared.favorites)
        if f == nil {
            let nf = Favorite(title: t.displayTitle, url: u.absoluteString)
            var list = Store.shared.favorites
            let last = UserDefaults.standard.string(forKey: FavoritePopover.lastFolderKey)
            if !(last.map { Favorites.insert(nf, into: $0, in: &list) } ?? false) { list.append(nf) }
            Store.shared.favorites = list
            f = nf; isNew = true
        }
        updateToolbar()
        let star = toolbar.address.star
        if star.window != nil, !star.isHidden, let f = f { favPopover.show(for: f, isNew: isNew, from: star) }
    }

    lazy var codes = CodesPopover(browser: self)
    /// One click opens the codes, a second copies one.
    @objc func showCodes(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        codes.toggle(from: toolbar.codes)
    }

    lazy var downloadsPanel = DownloadsPanel(browser: self)
    @objc func showDownloads(_ sender: Any?) {
        window?.makeKeyAndOrderFront(nil)
        showDownloadsButton()
        downloadsPanel.toggle(from: toolbar.downloads)
    }
    /// Small popup windows only have the button once they need it.
    func showDownloadsButton() {
        guard toolbar.downloads.isHidden else { return }
        toolbar.downloads.isHidden = false; toolbar.needsLayout = true; toolbar.layoutSubtreeIfNeeded()
    }

    // MARK: menus

    @objc func showMoreMenu(_ b: NSButton) {
        let m = NSMenu()
        func add(_ t: String, _ s: Selector, _ key: String = "", _ img: String? = nil, target: AnyObject? = nil) {
            let i = m.addItem(withTitle: t, action: s, keyEquivalent: "")
            i.target = target ?? self
            if let im = img { i.image = sym(im, 13) }
            if !key.isEmpty { i.toolTip = key }
        }
        add("New Tab", #selector(newTab), "⌘T", "plus.square.on.square")
        add("New Window", #selector(AppDelegate.newWindow as (AppDelegate) -> () -> Void), "⌘N", "macwindow", target: app)
        add("New Private Window", #selector(AppDelegate.newPrivateWindow), "⇧⌘N", "eyeglasses", target: app)
        add("Quick Switcher…", #selector(showSwitcher), "⇧⌘K", "magnifyingglass")
        m.addItem(.separator())
        add(currentSplit == nil ? "Split View" : "Leave Split View", #selector(toggleSplit), "⌃⌘S", "rectangle.split.2x1")
        add("Reader View", #selector(toggleReader), "⌥⌘R", "doc.plaintext")
        add("Picture in Picture", #selector(togglePiP), "⌃⌘P", "pip.enter")
        if let t = current, t.playing || t.muted { add(t.muted ? "Unmute Tab" : "Mute Tab", #selector(toggleMuteCurrent), "⌃⌘M", t.muted ? "speaker.wave.2" : "speaker.slash") }
        m.addItem(.separator())
        let z = current?.webView?.pageZoom ?? 1
        add("Zoom In", #selector(zoomIn), "⌘+", "plus.magnifyingglass")
        add("Zoom Out", #selector(zoomOut), "⌘−", "minus.magnifyingglass")
        add("Actual Size (\(Int(z * 100))%)", #selector(zoomReset), "⌘0", "1.magnifyingglass")
        m.addItem(.separator())
        add("Find on Page…", #selector(showFind), "⌘F", "text.magnifyingglass")
        add("Export Page as Markdown…", #selector(exportMarkdown), "⇧⌘E", "doc.richtext")
        add("Copy Page as Markdown", #selector(copyMarkdown), "", "doc.on.clipboard")
        add("Print…", #selector(printPage), "⌘P", "printer")
        m.addItem(.separator())
        add("Downloads", #selector(showDownloads(_:)), "⌥⌘L", "arrow.down.circle")
        add("History", #selector(showHistory), "⌘Y", "clock")
        add("Passwords", #selector(AppDelegate.showWallet), "⌥⌘P", "key", target: app)
        add("Authenticator Codes", #selector(showCodes(_:)), "⌥⌘O", "lock.shield")
        add(Store.shared.settings.showFavoritesBar ? "Hide Favorites Bar" : "Show Favorites Bar", #selector(toggleFavoritesBar), "⇧⌘B", "star")
        add(sidebar.collapsed ? "Expand Tabs" : "Collapse Tabs", #selector(toggleCollapse), "⌥⌘S", "sidebar.left")
        add("Task Manager", #selector(AppDelegate.showTasks), "⌥⌘T", "speedometer", target: app)
        add("Web Inspector", #selector(inspect), "⌥⌘I", "hammer")
        m.addItem(.separator())
        add("Settings…", #selector(AppDelegate.showSettings), "⌘,", "gearshape", target: app)
        add("Tern Guide", #selector(AppDelegate.showGuide), "", "questionmark.circle", target: app)
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: b.bounds.height + 4), in: b)
    }

    @objc func showKeyMenu(_ b: NSButton) {
        guard let t = current else { return }
        guard Vault.shared.ready else { Vault.shared.unlock { [weak self, weak b] in if let b = b { self?.showKeyMenu(b) } }; return }
        let m = NSMenu()
        let logins = Vault.shared.data.logins(for: t.host)
        if !logins.isEmpty {
            m.addItem(withTitle: "Fill sign-in", action: nil, keyEquivalent: "").isEnabled = false
            for l in logins {
                let i = m.addItem(withTitle: l.username.isEmpty ? "(no username) · \(l.host)" : "\(l.username) · \(l.host)", action: #selector(fillLogin(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = l.id; i.image = sym("person.crop.circle", 13)
            }
        } else if t.hasLoginForm {
            m.addItem(withTitle: "No saved passwords for \(HostMatch.normalize(t.host))", action: nil, keyEquivalent: "").isEnabled = false
        }
        let otps = Vault.shared.data.otps
        let matching = otps.filter { HostMatch.issuer($0.issuer, matches: t.host) }
        let shown = matching.isEmpty && t.hasOTPField ? otps : matching
        if !shown.isEmpty {
            m.addItem(.separator())
            m.addItem(withTitle: "Authenticator codes", action: nil, keyEquivalent: "").isEnabled = false
            for e in shown.prefix(12) {
                let code = TOTP.code(e)
                let pretty = code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
                let i = m.addItem(withTitle: "\(pretty)  \(e.issuer.isEmpty ? e.account : e.issuer)  (\(TOTP.remaining(e))s)", action: #selector(fillCode(_:)), keyEquivalent: "")
                i.target = self; i.representedObject = e.id; i.image = sym("clock.badge.checkmark", 13)
                i.toolTip = t.hasOTPField ? "Fill the code on the page (also copies it)" : "Copy the code"
            }
        }
        if t.hasLoginForm {
            m.addItem(.separator())
            let g = m.addItem(withTitle: "Suggest a strong password", action: #selector(suggestPassword), keyEquivalent: "")
            g.target = self; g.image = sym("wand.and.stars", 13)
        }
        m.addItem(.separator())
        let o = m.addItem(withTitle: "Passwords & Authenticator…", action: #selector(AppDelegate.showWallet), keyEquivalent: ""); o.target = app
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: b)
    }

    @objc func fillLogin(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let l = Vault.shared.data.logins.first(where: { $0.id == id }) else { return }
        current?.fill(l)
    }
    @objc func fillCode(_ i: NSMenuItem) {
        guard let id = i.representedObject as? String, let e = Vault.shared.data.otps.first(where: { $0.id == id }) else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(TOTP.code(e), forType: .string)
        if current?.hasOTPField == true { current?.fillOTP(e) } else { info("Code copied.", icon: "doc.on.doc", autoHide: 3) }
    }
    @objc func suggestPassword() {
        let pw = PasswordGen.make()
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(pw, forType: .string)
        current?.webView?.callAsyncJavaScript("const f=[...document.querySelectorAll('input[type=password]')].filter(e=>!e.value); f.forEach(e=>{const s=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set; s.call(e,p); e.dispatchEvent(new Event('input',{bubbles:true}));}); return f.length", arguments: ["p": pw], in: current?.loginFrame, in: Web.shared.world) { _ in }
        info("A strong password was filled and copied. Tern will offer to save it when you submit.", icon: "wand.and.stars", autoHide: 6)
    }

    // MARK: infobars

    func info(_ msg: String, icon: String = "info.circle", buttons: [(String, () -> Void)] = [], autoHide: Double? = 8) {
        let ib = Infobar(msg, icon: icon, buttons: buttons, autoHide: autoHide)
        ib.onClose = { [weak self, weak ib] in
            guard let self = self, let ib = ib else { return }
            self.infobars.removeAll { $0 === ib }; ib.removeFromSuperview(); self.layoutAll()
        }
        if infobars.count >= 3 { infobars.first?.dismiss() }
        infobars.append(ib)
        root.stage.addSubview(ib)
        layoutAll()
    }

    func offerSavePassword(_ t: Tab, host: String, username: String, password: String, update: Bool) {
        let who = username.isEmpty ? "" : " for \(username)"
        info(update ? "Update the saved password\(who) on \(host)?" : "Save the password\(who) on \(host)?", icon: "key.fill", buttons: [
            (update ? "Update" : "Save", { [weak self] in
                Vault.shared.update { $0.save(host: host, username: username, password: password) }
                self?.updateToolbar()
            }),
            ("Never for this site", { Vault.shared.update { $0.never.append(host) } }),
        ], autoHide: nil)
    }

    // MARK: find

    @objc func showFind() {
        if findBar == nil { let f = FindBar(browser: self); findBar = f; root.stage.addSubview(f); layoutAll() }
        root.stage.addSubview(findBar!, positioned: .above, relativeTo: nil)
        window?.makeFirstResponder(findBar?.field)
        if let s = findBar?.field.stringValue, !s.isEmpty { findBar?.field.currentEditor()?.selectAll(nil) }
    }
    @objc func findNextMatch() { if findBar == nil { showFind() } else { findBar?.findNext() } }
    @objc func findPrevMatch() { findBar?.findPrev() }
    func hideFind() {
        findBar?.removeFromSuperview(); findBar = nil
        FindBar.clear(current?.webView)
        window?.makeFirstResponder(current?.webView)
    }

    // MARK: page actions

    @objc func showHistory() { openTab(URL(string: "tern://history")!, background: false, after: current) }
    @objc func inspect() {
        // WebKit opens the inspector from the context menu ("Inspect Element"); this shows it directly when the private API exists.
        guard let wv = current?.webView else { return }
        let sel = NSSelectorFromString("_inspector")
        if wv.responds(to: sel), let ins = wv.perform(sel)?.takeUnretainedValue() as? NSObject, ins.responds(to: NSSelectorFromString("show")) { ins.perform(NSSelectorFromString("show")) }
        else { info("Right-click the page and choose “Inspect Element”.", icon: "hammer") }
    }
    @objc func printPage() {
        guard let wv = current?.webView, let w = window else { return }
        let op = wv.printOperation(with: NSPrintInfo.shared)
        op.view?.frame = wv.bounds
        op.runModal(for: w, delegate: nil, didRun: nil, contextInfo: nil)
    }
    @objc func exportMarkdown() {
        guard let t = current else { return }
        Markdown.of(t, full: false) { [weak self] r in
            guard let self = self, let w = self.window else { return }
            switch r {
            case .failure(let e): self.info("Could not read the page: \(e.localizedDescription)", icon: "exclamationmark.triangle")
            case .success(let md):
                let p = NSSavePanel()
                p.nameFieldStringValue = Markdown.fileName(t.displayTitle)
                p.allowedFileTypes = ["md"]
                p.directoryURL = Store.shared.downloads
                let full = NSButton(checkboxWithTitle: "Whole page (not just the article)", target: nil, action: nil)
                p.accessoryView = full
                p.beginSheetModal(for: w) { resp in
                    guard resp == .OK, let u = p.url else { return }
                    let write: (String) -> Void = { s in
                        do { try s.write(to: u, atomically: true, encoding: .utf8)
                            self.info("Saved \(u.lastPathComponent)", icon: "doc.richtext", buttons: [("Show in Finder", { NSWorkspace.shared.activateFileViewerSelecting([u]) }), ("Open", { NSWorkspace.shared.open(u) })])
                        } catch { self.info("Could not save: \(error.localizedDescription)", icon: "exclamationmark.triangle") }
                    }
                    if full.state == .on { Markdown.of(t, full: true) { r2 in if case .success(let s) = r2 { write(s) } } } else { write(md) }
                }
            }
        }
    }
    @objc func copyMarkdown() {
        guard let t = current else { return }
        Markdown.of(t, full: false) { [weak self] r in
            if case .success(let md) = r {
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(md, forType: .string)
                self?.info("Copied \(md.count) characters of Markdown.", icon: "doc.on.clipboard", autoHide: 4)
            } else if case .failure(let e) = r { self?.info("Could not read the page: \(e.localizedDescription)", icon: "exclamationmark.triangle") }
        }
    }

    // MARK: agent

    @objc func toggleAgent() {
        if agent == nil { let a = AgentPanel(browser: self); agent = a; root.stage.addSubview(a); root.cards.append(a); a.isHidden = true }
        agent!.isHidden.toggle()
        toolbar.agent.contentTintColor = agent!.isHidden ? .secondaryLabelColor : .controlAccentColor
        (toolbar.agent as? HoverButton)?.active = !agent!.isHidden
        layoutAll()
        if !agent!.isHidden { agent!.focusInput() }
    }

    // MARK: tab context menu

    private func tab(_ i: NSMenuItem) -> Tab? { i.representedObject as? Tab }
    @objc func menuTogglePin(_ i: NSMenuItem) {
        guard let t = tab(i), let from = tabs.firstIndex(where: { $0 === t }) else { return }
        let sel = current
        tabs.remove(at: from)
        t.pinned.toggle()
        let pc = tabs.filter { $0.pinned }.count
        tabs.insert(t, at: t.pinned ? pc : pc)
        selectedIndex = tabs.firstIndex { $0 === sel } ?? 0
        sidebar.reload(); app.sessionChanged()
    }
    @objc func menuDuplicate(_ i: NSMenuItem) { if let t = tab(i), let u = t.url { addTab(url: u, title: t.title, background: false, after: t) } }
    @objc func menuFavorite(_ i: NSMenuItem) {
        guard let t = tab(i), let u = t.url, Favorites.find(url: u.absoluteString, in: Store.shared.favorites) == nil else { return }
        Store.shared.favorites.append(Favorite(title: t.displayTitle, url: u.absoluteString))
    }
    @objc func menuCopyLink(_ i: NSMenuItem) { if let u = tab(i)?.url { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) } }
    @objc func menuMoveToWindow(_ i: NSMenuItem) { if let t = tab(i), tabs.count > 1, let d = detach(t) { app.newWindow(with: d, isPrivate: isPrivate) } }
    @objc func menuSleep(_ i: NSMenuItem) { tab(i)?.sleep(); sidebar.reload() }
    @objc func menuClose(_ i: NSMenuItem) { if let t = tab(i) { close(t) } }
    @objc func menuCloseOthers(_ i: NSMenuItem) { guard let t = tab(i) else { return }; for x in tabs where x !== t && !x.pinned { close(x) } }
    @objc func menuCloseBelow(_ i: NSMenuItem) { guard let t = tab(i), let idx = tabs.firstIndex(where: { $0 === t }) else { return }; for x in tabs[(idx + 1)...] { close(x) } }

    // MARK: session

    func saved() -> SavedWindow {
        let list = tabs.filter { $0.url?.scheme != "about" }
        let pairs = splits.compactMap { s -> SavedSplit? in
            guard let l = list.firstIndex(where: { $0 === s.left }), let r = list.firstIndex(where: { $0 === s.right }) else { return nil }
            return SavedSplit(left: l, right: r, ratio: s.ratio)
        }
        return SavedWindow(tabs: list.map { $0.saved() }, selected: max(0, selectedIndex), frame: window.map { NSStringFromRect($0.frame) }, splits: pairs.isEmpty ? nil : pairs)
    }
}

/// Lays out the window and paints the chrome: one translucent surface behind the tabs, toolbar and favorites bar, with the page on a card.
final class RootView: NSView {
    weak var browser: BrowserWindowController?
    let chrome = NSVisualEffectView()
    /// The page, toolbar, favorites bar, info bars and agent panel: everything a hover-expanded tab strip can lie over.
    let stage = NSView()
    /// How much of the stage's left side the open tab strip covers. That part is cut off, not just hidden behind the strip:
    /// AppKit gives hover, tooltips and cursors to covered views too, so a bookmark's label used to pop up over the tabs.
    /// Coordinates inside the stage stay those of the window whatever is cut off.
    var covered: CGFloat = 0 { didSet { if covered != oldValue { placeStage() } } }
    var cards: [NSView] = [] { didSet { styleCards() } }
    var privateTint = false { didSet { needsDisplay = true } }
    var solidBackground = false { didSet { chrome.isHidden = solidBackground; needsDisplay = true } }
    override var isFlipped: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        chrome.material = .sidebar
        chrome.blendingMode = .behindWindow
        chrome.state = .followsWindowActiveState
        chrome.autoresizingMask = [.width, .height]
        addSubview(chrome)
        stage.wantsLayer = true
        stage.clipsToBounds = true
        addSubview(stage)
    }

    private func placeStage() {
        stage.frame = NSRect(x: covered, y: 0, width: max(0, bounds.width - covered), height: bounds.height)
        stage.setBoundsOrigin(NSPoint(x: covered, y: 0))
    }
    required init?(coder: NSCoder) { fatalError() }

    var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    override func layout() { chrome.frame = bounds; super.layout(); browser?.layoutAll(); placeStage() }
    override func draw(_ r: NSRect) {
        if solidBackground {
            (isDark ? NSColor(white: 0.155, alpha: 1) : NSColor(white: 0.925, alpha: 1)).setFill(); bounds.fill()
        }
        if privateTint { NSColor.systemPurple.withAlphaComponent(isDark ? 0.16 : 0.10).setFill(); bounds.fill() }
    }
    var cardEdge: CGColor { (isDark ? NSColor(white: 1, alpha: 0.10) : NSColor(white: 0, alpha: 0.12)).cgColor }
    func styleCards() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for c in cards {
                c.wantsLayer = true
                c.layer?.cornerRadius = BrowserWindowController.cardRadius
                c.layer?.masksToBounds = true
                c.layer?.borderWidth = 0.5
                c.layer?.borderColor = cardEdge
                c.layer?.backgroundColor = (isDark ? NSColor(white: 0.12, alpha: 1) : NSColor.white).cgColor
            }
        }
        if browser?.currentSplit != nil { browser?.markPane() }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); styleCards(); needsDisplay = true }
}

/// Drag the sidebar's edge to resize it.
final class SidebarDivider: NSView {
    weak var browser: BrowserWindowController?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    /// Follows the pointer; the width is saved once, on release (saving wrote the settings file on every mouse move).
    override func mouseDown(with e: NSEvent) {
        guard let b = browser, let w = window else { return }
        while let ev = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            b.liveSidebarWidth = min(420, max(170, ev.locationInWindow.x))
            b.layoutAll()
            if ev.type == .leftMouseUp { break }
        }
        if let x = b.liveSidebarWidth { b.liveSidebarWidth = nil; Store.shared.settings.sidebarWidth = Double(x) }
    }
}

/// Two tabs of a window shown side by side.
final class Split {
    weak var left: Tab?, right: Tab?
    var ratio: Double
    init(_ l: Tab, _ r: Tab, _ ratio: Double = 0.5) { left = l; right = r; self.ratio = ratio }
    func has(_ t: Tab) -> Bool { left === t || right === t }
}

/// Drag to share the width between two pages, double-click for equal halves.
final class SplitDivider: NSView {
    weak var browser: BrowserWindowController?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func draw(_ r: NSRect) {
        NSColor.tertiaryLabelColor.setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - 1.5, y: bounds.midY - 18, width: 3, height: 36), xRadius: 1.5, yRadius: 1.5).fill()
    }
    override func mouseDown(with e: NSEvent) {
        guard let b = browser, let w = window else { return }
        if e.clickCount == 2 { b.currentSplit?.ratio = 0.5; b.layoutAll(); b.app.sessionChanged(); return }
        while let ev = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if ev.type == .leftMouseUp { break }
            b.setSplitRatio(ev.locationInWindow.x)
        }
        b.app.sessionChanged()
    }
}

extension BrowserWindowController: NSMenuItemValidation {
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(toggleSplit): i.state = currentSplit != nil && i.menu?.title == "View" ? .on : .off; return !isPopup && current != nil
        case #selector(swapSplit): return currentSplit != nil
        case #selector(toggleMuteCurrent): i.title = current?.muted == true ? "Unmute Tab" : "Mute Tab"; return current != nil
        case #selector(toggleReader): return current?.url?.scheme?.hasPrefix("http") == true
        default: return true
        }
    }
}

enum PasswordGen {
    static func make(length: Int = 18) -> String {
        let sets = ["abcdefghijkmnopqrstuvwxyz", "ABCDEFGHJKLMNPQRSTUVWXYZ", "23456789", "-_.!@#"]
        let all = Array(sets.joined())
        var out = sets.map { s -> Character in let a = Array(s); return a[Int.random(in: 0..<a.count)] }
        while out.count < length { out.append(all[Int.random(in: 0..<all.count)]) }
        return String(out.shuffled())
    }
}
