import AppKit
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private(set) var browsers: [BrowserWindowController] = []
    weak var lastKey: BrowserWindowController?
    let scripted = ProcessInfo.processInfo.environment["TERN_SCRIPT"] != nil
    var asksInScript = false   // a scripted run that tests the question itself
    lazy var automation = Automation(app: self)
    var mcpServer: MCPServer?
    var mcpError: String?
    var mcpPort: Int { Store.shared.settings.mcp.port }
    let agentToken = MCPSettings.newToken()
    private var recentlyClosed: [(tab: SavedTab, isPrivate: Bool)] = []
    private var settingsWin: SettingsWindow?
    private var walletWin: WalletWindow?
    private var saveWork: DispatchWorkItem?
    private var policyTimer: Timer?
    private var pendingURLs: [URL] = []
    private var launched = false

    /// Keeps macOS from napping Tern while it sits behind other windows or the Mac is locked — it may be driven remotely.
    private var awake: NSObjectProtocol?

    func applicationDidFinishLaunching(_ n: Notification) {
        Shell.loadPath()
        awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "Tern can be controlled remotely")
        NSApp.mainMenu = buildMenu()
        if Store.shared.demo { Demo.seed() }
        restoreSession()
        if browsers.isEmpty { newWindow(isPrivate: false) }
        // After the pass of the run loop that lays the window out and draws it.
        DispatchQueue.main.async { Bench.firstWindow = Bench.sinceStart() }
        for u in pendingURLs { open(u) }
        pendingURLs = []
        launched = true
        // The first new tab should be as quick as the next ones, but not at the expense of the page that is loading now.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { Web.shared.warmNewTab() }
        watchMemory()
        policyTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.applyTabPolicy() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.applyTabPolicy() }
        applyMCP()
        Scripts.shared.start(self)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .ternSettings, object: nil)
        NSApp.activate(ignoringOtherApps: true)
        if let s = ProcessInfo.processInfo.environment["TERN_SCRIPT"] { ScriptRunner(app: self, path: s).run() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { newWindow(isPrivate: false) }
        return true
    }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        let n = Downloads.shared.running().count
        guard n > 0, !scripted || asksInScript else { return .terminateNow }
        var quit = false
        alert(n == 1 ? "A download is still running" : "\(n) downloads are still running", "Quitting Tern stops \(n == 1 ? "it" : "them").", buttons: ["Keep Downloading", "Quit Anyway"], style: .warning) { quit = $0 == 1 }
        return quit ? .terminateNow : .terminateCancel
    }
    func applicationWillTerminate(_ n: Notification) { Downloads.shared.stopAll(); saveSessionNow(); History.shared.flush() }

    func application(_ application: NSApplication, open urls: [URL]) {
        if !launched { pendingURLs += urls; return }
        urls.forEach(open)
    }

    func open(_ u: URL) {
        var url = u
        if u.isFileURL && !["html", "htm", "xhtml", "pdf", "svg", "txt", "md", "json", "png", "jpg", "jpeg", "gif", "webp"].contains(u.pathExtension.lowercased()) { url = u }
        let w = frontBrowser(includePrivate: false) ?? newWindow(isPrivate: false, blank: true)
        w.openTab(url, background: false, after: nil)
        w.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: windows

    @discardableResult
    func newWindow(isPrivate: Bool, blank: Bool = false, frame: NSRect? = nil, restoring: SavedWindow? = nil) -> BrowserWindowController {
        let w = BrowserWindowController(app: self, isPrivate: isPrivate, frame: frame)
        if let k = lastKey?.window, frame == nil { w.window?.setFrameTopLeftPoint(NSPoint(x: k.frame.minX + 26, y: k.frame.maxY - 26)) }
        browsers.append(w)
        if let s = restoring { w.restore(s) } else if !blank { w.newTab() }
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.layoutAll()
        lastKey = w
        return w
    }

    func newWindow(with tab: Tab, isPrivate: Bool) {
        let w = newWindow(isPrivate: isPrivate, blank: true)
        w.adopt(tab)
    }

    @objc func newWindow() { newWindow(isPrivate: false) }
    @objc func newPrivateWindow() { newWindow(isPrivate: true) }

    /// window.open() with a size (sign-in popups and the like) gets its own small window.
    func openPopup(config: WKWebViewConfiguration, size: NSSize, isPrivate: Bool) -> WKWebView? {
        var frame = NSRect(origin: .zero, size: NSSize(width: max(320, size.width), height: max(240, size.height) + 40))
        if let k = (lastKey ?? browsers.last)?.window { frame.origin = NSPoint(x: k.frame.midX - frame.width / 2, y: k.frame.midY - frame.height / 2) }
        let w = BrowserWindowController(app: self, isPrivate: isPrivate, popup: true, frame: frame)
        browsers.append(w)
        let t = w.addTab(url: nil, popup: config, background: false)
        w.showWindow(nil)
        w.window?.makeKeyAndOrderFront(nil)
        w.layoutAll()
        return t.webView
    }

    func windowClosed(_ w: BrowserWindowController) {
        browsers.removeAll { $0 === w }
        if !browsers.contains(where: { $0.isPrivate }) { Web.shared.dropPrivateStore(); Downloads.shared.dropPrivate() }
        sessionChanged()
    }

    func frontBrowser(includePrivate: Bool) -> BrowserWindowController? {
        let ordered = NSApp.orderedWindows.compactMap { win in browsers.first { $0.window === win } }
        return (ordered + browsers).first { (includePrivate || !$0.isPrivate) && !$0.isPopup && !$0.tabs.isEmpty }
            ?? (ordered + browsers).first { (includePrivate || !$0.isPrivate) && !$0.isPopup }
    }

    func allTabs(includePrivate: Bool) -> [Tab] { browsers.filter { includePrivate || !$0.isPrivate }.flatMap { $0.tabs } }

    func reveal(_ t: Tab) {
        guard let w = t.owner else { return }
        w.reveal(t)
        w.window?.makeKeyAndOrderFront(nil)
    }

    // MARK: closed tabs

    func rememberClosed(_ t: Tab, from w: BrowserWindowController) {
        guard !w.isPopup, let u = t.url, u.scheme != "tern" || u.host != "newtab" else { return }
        recentlyClosed.append((t.saved(), w.isPrivate))
        if recentlyClosed.count > 40 { recentlyClosed.removeFirst() }
    }

    @objc func reopenClosedTab() {
        guard let last = recentlyClosed.popLast() else { return }
        restore(last.tab, isPrivate: last.isPrivate)
    }

    private func restore(_ s: SavedTab, isPrivate: Bool) {
        let w = browsers.first { $0.isPrivate == isPrivate && !$0.isPopup && $0 === frontBrowser(includePrivate: true) } ?? frontBrowser(includePrivate: isPrivate) ?? newWindow(isPrivate: isPrivate, blank: true)
        w.addTab(url: URL(string: s.url), title: s.title, pinned: s.pinned, background: false)
        w.window?.makeKeyAndOrderFront(nil)
    }

    @objc func reopenFromMenu(_ i: NSMenuItem) {
        guard i.tag >= 0, i.tag < recentlyClosed.count else { return }
        let e = recentlyClosed.remove(at: i.tag)
        restore(e.tab, isPrivate: e.isPrivate)
    }

    // MARK: tab policy (sleep + auto-close)

    func applyTabPolicy() {
        let s = Store.shared.settings
        let now = Date()
        for w in browsers where !w.isPopup {
            var closed: [SavedTab] = []
            for t in w.tabs {
                let act = TabActivity(lastViewed: t.lastUsed, selected: w.isShown(t), pinned: t.pinned, loaded: !t.isAsleep, busy: t.busy)
                switch TabPolicy.decide(act, now: now, sleepAfter: s.sleepMinutes * 60, closeAfter: s.autoCloseHours * 3600) {
                case .sleep: t.sleep(); w.tabChanged(t)
                case .close: closed.append(t.saved()); w.close(t)
                case .keep: break
                }
            }
            if !closed.isEmpty, w.window?.isVisible == true {
                let hours = s.autoCloseHours.truncatingRemainder(dividingBy: 1) == 0 ? "\(Int(s.autoCloseHours))" : "\(s.autoCloseHours)"
                w.info("Closed \(closed.count) tab\(closed.count == 1 ? "" : "s") you hadn't looked at for \(hours) hours.", icon: "clock.arrow.circlepath", buttons: [("Reopen", { [weak w] in
                    for c in closed { w?.addTab(url: URL(string: c.url), title: c.title, background: true) }
                })], autoHide: 30)
            }
        }
    }

    // MARK: memory

    private var pressure: DispatchSourceMemoryPressure?
    /// When macOS runs short of memory, tabs left alone for 5 minutes go to sleep at once instead of after the usual 30.
    private func watchMemory() {
        let p = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        p.setEventHandler { [weak self, weak p] in
            Web.shared.dropWarmTab()
            if p?.data.contains(.critical) == true { self?.sleepBackgroundTabs(idle: 300) }
        }
        p.resume()
        pressure = p
    }

    /// Puts every tab to sleep that isn't on screen, playing, recording, used in the last `idle` seconds or needed by a script. Returns how many.
    @discardableResult
    func sleepBackgroundTabs(idle: Double = 0) -> Int {
        var n = 0
        for w in browsers where !w.isPopup {
            for t in w.tabs where !t.isAsleep && !w.isShown(t) && !t.busy && Date().timeIntervalSince(t.lastUsed) >= idle { t.sleep(); w.tabChanged(t); n += 1 }
        }
        return n
    }

    // MARK: session

    func sessionChanged() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveSessionNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func saveSessionNow() {
        guard !scripted || Store.shared.custom else { return }
        Store.shared.saveSession(browsers.filter { !$0.isPrivate && !$0.isPopup && !$0.tabs.isEmpty }.map { $0.saved() })
    }

    private func restoreSession() {
        guard Store.shared.settings.restoreSession || Store.shared.demo else { return }
        for sw in Store.shared.loadSession() where !sw.tabs.isEmpty {
            newWindow(isPrivate: false, frame: sw.frame.map { NSRectFromString($0) }, restoring: sw)
        }
    }

    // MARK: MCP

    @objc func settingsChanged() {
        if let s = mcpServer, s.isRunning, Int(s.port) != mcpPort { applyMCP() }
    }

    /// Starts the server when MCP is on (the agent panel starts it on demand too).
    func applyMCP() {
        if Store.shared.settings.mcp.enabled { startMCP { _ in } }
        else { mcpServer?.stop(); mcpServer = nil; NotificationCenter.default.post(name: .ternActivity, object: nil) }
    }

    func ensureMCP(_ done: @escaping (String?) -> Void) {
        if let s = mcpServer, s.isRunning { return done(nil) }
        startMCP(done)
    }

    private func startMCP(_ done: @escaping (String?) -> Void) {
        mcpServer?.stop()
        let server = MCPServer(dispatcher: MCPDispatcher(host: automation)) { [weak self] token in
            guard let self = self else { return nil }
            let s = Store.shared.settings
            if token == self.agentToken {
                return MCPPolicy(access: s.agentCanAct ? "control" : "read", allowScript: s.mcp.allowScript, confirm: s.mcp.confirmActions, client: "Agent", realInput: s.realInput)
            }
            if s.mcp.enabled && token == s.mcp.token && s.mcp.access != "off" {
                return MCPPolicy(access: s.mcp.access, allowScript: s.mcp.allowScript, confirm: s.mcp.confirmActions, client: "AI client", realInput: s.realInput)
            }
            return nil
        }
        mcpServer = server
        server.start(port: UInt16(mcpPort)) { [weak self] err in
            self?.mcpError = err.map { "port \(self?.mcpPort ?? 0) is busy or blocked (\($0.localizedDescription))" }
            if err != nil { self?.mcpServer = nil }
            NotificationCenter.default.post(name: .ternActivity, object: nil)
            done(self?.mcpError)
        }
    }

    // MARK: windows

    @objc func showSettings() {
        if settingsWin == nil { settingsWin = SettingsWindow(app: self) }
        settingsWin?.show()
    }
    func settingsTab(_ t: String) { settingsWin?.show(tab: t) }
    @objc func showAISettings() {
        if settingsWin == nil { settingsWin = SettingsWindow(app: self) }
        settingsWin?.show(tab: "AI & MCP")
    }
    @objc func showWallet() {
        if walletWin == nil { walletWin = WalletWindow(app: self) }
        walletWin?.show(mode: 0)
    }
    private(set) var tasks: TaskManager?
    @objc func showTasks() {
        if tasks == nil { tasks = TaskManager(app: self) }
        tasks?.show()
    }
    private var favWin: FavoritesManager?
    @objc func showFavorites() {
        if favWin == nil { favWin = FavoritesManager(app: self) }
        favWin?.show()
    }
    @objc func showAuthenticator() {
        if walletWin == nil { walletWin = WalletWindow(app: self) }
        walletWin?.show(mode: 1)
    }
    @objc func showGuide() {
        let w = frontBrowser(includePrivate: true) ?? newWindow(isPrivate: false, blank: true)
        w.openTab(URL(string: "tern://guide")!, background: false, after: nil)
        w.window?.makeKeyAndOrderFront(nil)
    }
    @objc func openDownloadsFolder() { NSWorkspace.shared.open(Store.shared.downloads) }

    @objc func importPasswords() {
        let p = NSOpenPanel()
        p.allowedFileTypes = ["csv"]
        p.message = "Choose a passwords CSV exported from Edge, Chrome, Firefox or Safari"
        guard p.runModal() == .OK, let u = p.url, let text = try? String(contentsOf: u) else { return }
        var r = (logins: 0, otps: 0)
        Vault.shared.update { r = $0.importCSV(text) }
        alert("Imported \(r.logins) password\(r.logins == 1 ? "" : "s")\(r.otps > 0 ? " and \(r.otps) authenticator code\(r.otps == 1 ? "" : "s")" : "").",
              "You can delete the CSV file now — it isn't encrypted.", buttons: ["Show in Finder", "OK"]) { i in if i == 0 { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
    }

    @objc func clearHistory() {
        alert("Clear all browsing history?", "Cookies, passwords and favorites are kept.", buttons: ["Clear History", "Cancel"], style: .warning) { i in if i == 0 { History.shared.clear() } }
    }

    @objc func newTabGlobal() { if let w = frontBrowser(includePrivate: true) { w.newTab(); w.window?.makeKeyAndOrderFront(nil) } else { newWindow(isPrivate: false) } }

    // MARK: menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String) -> NSMenu { let i = main.addItem(withTitle: title, action: nil, keyEquivalent: ""); let m = NSMenu(title: title); i.submenu = m; return m }
        func add(_ m: NSMenu, _ t: String, _ s: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = [.command], target: AnyObject? = nil, tag: Int = 0) {
            let i = m.addItem(withTitle: t, action: s, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            i.target = target
            i.tag = tag
        }
        let app = sub("Tern")
        add(app, "About Tern", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        add(app, "Settings…", #selector(showSettings), ",", target: self)
        app.addItem(.separator())
        add(app, "Hide Tern", #selector(NSApplication.hide(_:)), "h")
        add(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        add(app, "Quit Tern", #selector(NSApplication.terminate(_:)), "q")

        let file = sub("File")
        add(file, "New Tab", #selector(newTabGlobal), "t", target: self)
        add(file, "New Window", #selector(newWindow as () -> Void), "n", target: self)
        add(file, "New Private Window", #selector(newPrivateWindow), "n", [.command, .shift], target: self)
        add(file, "Quick Switcher…", #selector(BrowserWindowController.showSwitcher), "k", [.command, .shift])
        add(file, "Open Location…", #selector(BrowserWindowController.focusAddress), "l")
        add(file, "Reopen Closed Tab", #selector(reopenClosedTab), "t", [.command, .shift], target: self)
        file.addItem(.separator())
        add(file, "Close Tab", #selector(BrowserWindowController.closeCurrentTab), "w")
        add(file, "Close Window", #selector(NSWindow.performClose(_:)), "w", [.command, .shift])
        file.addItem(.separator())
        add(file, "Export Page as Markdown…", #selector(BrowserWindowController.exportMarkdown), "e", [.command, .shift])
        add(file, "Copy Page as Markdown", #selector(BrowserWindowController.copyMarkdown), "c", [.command, .shift, .option])
        add(file, "Print…", #selector(BrowserWindowController.printPage), "p")

        let edit = sub("Edit")
        add(edit, "Undo", Selector(("undo:")), "z")
        add(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        add(edit, "Cut", #selector(NSText.cut(_:)), "x")
        add(edit, "Copy", #selector(NSText.copy(_:)), "c")
        add(edit, "Paste", #selector(NSText.paste(_:)), "v")
        add(edit, "Paste and Match Style", #selector(NSTextView.pasteAsPlainText(_:)), "v", [.command, .shift, .option])
        add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        add(edit, "Find…", #selector(BrowserWindowController.showFind), "f")
        add(edit, "Find Next", #selector(BrowserWindowController.findNextMatch), "g")
        add(edit, "Find Previous", #selector(BrowserWindowController.findPrevMatch), "g", [.command, .shift])

        let view = sub("View")
        add(view, "Reload Page", #selector(BrowserWindowController.reloadOrStop), "r")
        add(view, "Reload Ignoring Cache", #selector(BrowserWindowController.reloadHard), "r", [.command, .shift])
        view.addItem(.separator())
        add(view, "Zoom In", #selector(BrowserWindowController.zoomIn), "+")
        add(view, "Zoom In", #selector(BrowserWindowController.zoomIn), "=")
        view.items.last?.isAlternate = false; view.items.last?.isHidden = true; view.items.last?.allowsKeyEquivalentWhenHidden = true
        add(view, "Zoom Out", #selector(BrowserWindowController.zoomOut), "-")
        add(view, "Actual Size", #selector(BrowserWindowController.zoomReset), "0")
        view.addItem(.separator())
        add(view, "Collapse / Expand Tabs", #selector(BrowserWindowController.toggleCollapse), "s", [.command, .option])
        add(view, "Favorites Bar", #selector(BrowserWindowController.toggleFavoritesBar), "b", [.command, .shift])
        add(view, "Manage Favorites…", #selector(showFavorites), "b", [.command, .option], target: self)
        add(view, "Split View", #selector(BrowserWindowController.toggleSplit), "s", [.command, .control])
        add(view, "Swap Split View Sides", #selector(BrowserWindowController.swapSplit))
        add(view, "Reader View", #selector(BrowserWindowController.toggleReader), "r", [.command, .option])
        add(view, "Picture in Picture", #selector(BrowserWindowController.togglePiP), "p", [.command, .control])
        add(view, "Mute Tab", #selector(BrowserWindowController.toggleMuteCurrent), "m", [.command, .control])
        view.addItem(.separator())
        add(view, "Agent Panel", #selector(BrowserWindowController.toggleAgent), "a", [.command, .shift])
        view.addItem(.separator())
        add(view, "Web Inspector", #selector(BrowserWindowController.inspect), "i", [.command, .option])
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let hist = sub("History")
        add(hist, "Back", #selector(BrowserWindowController.goBack), "[")
        add(hist, "Forward", #selector(BrowserWindowController.goForward), "]")
        add(hist, "Home", #selector(BrowserWindowController.goHome), "h", [.command, .shift])
        add(hist, "Show All History", #selector(BrowserWindowController.showHistory), "y")
        hist.addItem(.separator())
        let rc = hist.addItem(withTitle: "Recently Closed", action: nil, keyEquivalent: "")
        rc.submenu = NSMenu(title: "Recently Closed"); rc.submenu?.delegate = self; rc.submenu?.identifier = NSUserInterfaceItemIdentifier("closed")
        hist.addItem(.separator())
        add(hist, "Clear History…", #selector(clearHistory), target: self)

        let fav = sub("Favorites")
        fav.delegate = self
        fav.identifier = NSUserInterfaceItemIdentifier("favorites")

        let cap = sub("Capture")
        add(cap, "Screenshot Visible Area", #selector(BrowserWindowController.screenshotVisible), "4", [.command, .option])
        add(cap, "Screenshot Full Page", #selector(BrowserWindowController.screenshotFullPage), "5", [.command, .option])
        cap.addItem(.separator())
        add(cap, "Record This Tab", #selector(BrowserWindowController.recordTab), "6", [.command, .option])
        add(cap, "Scroll Record", #selector(BrowserWindowController.recordScroll), "7", [.command, .option])
        add(cap, "Record Full Screen", #selector(BrowserWindowController.toggleScreenRecording), "8", [.command, .option])
        add(cap, "Record Part of the Screen…", #selector(BrowserWindowController.recordArea))
        add(cap, "Stop Recording", #selector(BrowserWindowController.stopRecording), ".", [.command, .option])
        cap.addItem(.separator())
        add(cap, "Open Recordings Folder", #selector(BrowserWindowController.openRecordings))

        let tools = sub("Tools")
        add(tools, "Agent — Chat with This Page", #selector(BrowserWindowController.toggleAgent))
        add(tools, "Passwords", #selector(showWallet), "p", [.command, .option], target: self)
        add(tools, "Authenticator Codes", #selector(BrowserWindowController.showCodes(_:)), "o", [.command, .option])
        add(tools, "Manage Authenticator…", #selector(showAuthenticator), target: self)
        add(tools, "Import Passwords from CSV…", #selector(importPasswords), target: self)
        tools.addItem(.separator())
        add(tools, "Task Manager", #selector(showTasks), "t", [.command, .option], target: self)
        add(tools, "AI Access (MCP)…", #selector(showAISettings), target: self)
        add(tools, "Downloads", #selector(BrowserWindowController.showDownloads(_:)), "l", [.command, .option])
        add(tools, "Open Downloads Folder", #selector(openDownloadsFolder), target: self)

        let win = sub("Window")
        add(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(win, "Zoom", #selector(NSWindow.performZoom(_:)))
        win.addItem(.separator())
        add(win, "Next Tab", #selector(BrowserWindowController.nextTab), "\t", [.control])
        add(win, "Previous Tab", #selector(BrowserWindowController.prevTab), "\t", [.control, .shift])
        add(win, "Next Tab", #selector(BrowserWindowController.nextTab), "]", [.command, .shift])
        add(win, "Previous Tab", #selector(BrowserWindowController.prevTab), "[", [.command, .shift])
        for n in 1...9 { add(win, n == 9 ? "Last Tab" : "Tab \(n)", #selector(BrowserWindowController.selectTabN(_:)), "\(n)", tag: n) }
        win.addItem(.separator())
        add(win, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        NSApp.windowsMenu = win

        let help = sub("Help")
        add(help, "Tern Guide", #selector(showGuide), "?", [.command], target: self)
        NSApp.helpMenu = help
        return main
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        if m.identifier?.rawValue == "closed" {
            m.removeAllItems()
            if recentlyClosed.isEmpty { m.addItem(withTitle: "Nothing closed yet", action: nil, keyEquivalent: "").isEnabled = false }
            for (i, e) in recentlyClosed.enumerated().reversed().prefix(20) {
                let it = m.addItem(withTitle: e.tab.title.isEmpty ? e.tab.url : e.tab.title, action: #selector(reopenFromMenu(_:)), keyEquivalent: "")
                it.target = self; it.tag = i
                it.image = Favicons.shared.icon(for: URL(string: e.tab.url)).map(FavoritesBar.small)
            }
        } else if m.identifier?.rawValue == "favorites" {
            m.removeAllItems()
            let a = m.addItem(withTitle: "Add to Favorites", action: #selector(BrowserWindowController.toggleFavorite), keyEquivalent: "d")
            a.keyEquivalentModifierMask = [.command]
            m.addItem(withTitle: "Show / Hide Favorites Bar", action: #selector(BrowserWindowController.toggleFavoritesBar), keyEquivalent: "")
            m.addItem(withTitle: "Manage Favorites…", action: #selector(showFavorites), keyEquivalent: "").target = self
            m.addItem(.separator())
            let w = frontBrowser(includePrivate: true)
            for i in FavoritesBar.menu(for: Store.shared.favorites, target: w?.favbar ?? self).items { m.addItem(i.copy() as! NSMenuItem) }
            m.addItem(.separator())
            let imp = m.addItem(withTitle: "Import from Microsoft Edge", action: #selector(FavoritesBar.importEdge), keyEquivalent: "")
            imp.target = w?.favbar
        }
    }
}

// MARK: - Demo data (TERN_DEMO=1, used for README screenshots)

enum Demo {
    static func seed() {
        let st = Store.shared
        if st.favorites.isEmpty {
            st.favorites = [
                Favorite(title: "Wikipedia", url: "https://en.wikipedia.org/wiki/Main_Page"),
                Favorite(title: "MDN", url: "https://developer.mozilla.org/en-US/"),
                Favorite(title: "Swift", url: "https://www.swift.org/"),
                Favorite(title: "Hacker News", url: "https://news.ycombinator.com/"),
                Favorite(title: "Dev", children: [Favorite(title: "WebKit", url: "https://webkit.org/"), Favorite(title: "Can I use", url: "https://caniuse.com/")]),
                Favorite(title: "Example", url: "https://example.com/"),
            ]
        }
        if st.loadSession().isEmpty {
            let now = Date()
            st.saveSession([SavedWindow(tabs: [
                SavedTab(url: "https://www.swift.org/", title: "Swift.org", pinned: true, lastViewed: now),
                SavedTab(url: "https://en.wikipedia.org/wiki/Arctic_tern", title: "Arctic tern - Wikipedia", pinned: false, lastViewed: now),
                SavedTab(url: "https://webkit.org/", title: "WebKit", pinned: false, lastViewed: now.addingTimeInterval(-3600)),
                SavedTab(url: "https://developer.mozilla.org/en-US/docs/Web/HTML", title: "HTML: HyperText Markup Language | MDN", pinned: false, lastViewed: now.addingTimeInterval(-7200)),
                SavedTab(url: "https://news.ycombinator.com/", title: "Hacker News", pinned: false, lastViewed: now.addingTimeInterval(-600)),
                SavedTab(url: "https://example.com/", title: "Example Domain", pinned: false, lastViewed: now.addingTimeInterval(-60)),
            ], selected: 1, frame: nil)])
        }
        if Vault.shared.data.logins.isEmpty {
            Vault.shared.update { v in
                v.save(host: "example.com", username: "demo@example.com", password: "correct-horse-battery")
                v.save(host: "github.com", username: "octo-demo", password: PasswordGen.make())
                v.save(host: "news.ycombinator.com", username: "tern_demo", password: PasswordGen.make())
                v.otps = [OTPEntry(issuer: "GitHub", account: "octo-demo", secret: "JBSWY3DPEHPK3PXP"),
                          OTPEntry(issuer: "Microsoft", account: "demo@outlook.example", secret: "KRSXG5CTMVRXEZLUKN2XAZLSKNSWG4TFOQ"),
                          OTPEntry(issuer: "AWS", account: "demo-admin", secret: "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ")]
            }
        }
        if History.shared.recent(limit: 1).isEmpty {
            for (u, t) in [("https://en.wikipedia.org/wiki/Arctic_tern", "Arctic tern - Wikipedia"), ("https://www.swift.org/", "Swift.org"), ("https://webkit.org/", "WebKit")] {
                if let url = URL(string: u) { History.shared.visit(url, title: t) }
            }
        }
    }
}
