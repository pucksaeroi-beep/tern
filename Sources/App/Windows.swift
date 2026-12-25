import AppKit
import LocalAuthentication
import CoreImage

// MARK: - Form helpers

private func row(_ title: String, _ views: [NSView]) -> [NSView] {
    let l = NSTextField(labelWithString: title)
    l.alignment = .right
    l.font = .systemFont(ofSize: 13)
    let s = NSStackView(views: views); s.orientation = .horizontal; s.spacing = 8; s.alignment = .centerY
    return [l, s]
}
private func note(_ s: String) -> NSTextField {
    let l = NSTextField(wrappingLabelWithString: s)
    l.font = .systemFont(ofSize: 11.5); l.textColor = .secondaryLabelColor
    l.preferredMaxLayoutWidth = 420
    return l
}
private func popup(_ items: [(String, String)], _ cur: String, _ target: AnyObject, _ action: Selector) -> NSPopUpButton {
    let p = NSPopUpButton(frame: .zero, pullsDown: false)
    for (t, v) in items { p.addItem(withTitle: t); p.lastItem?.representedObject = v }
    p.selectItem(at: items.firstIndex { $0.1 == cur } ?? 0)
    p.target = target; p.action = action
    return p
}
private func check(_ title: String, _ on: Bool, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(checkboxWithTitle: title, target: target, action: action); b.state = on ? .on : .off; return b
}
private func grid(_ rows: [[NSView]]) -> NSView {
    let g = NSGridView(views: rows)
    g.rowSpacing = 12; g.columnSpacing = 12
    g.column(at: 0).xPlacement = .trailing
    g.column(at: 0).width = 150
    for i in 0..<g.numberOfRows where g.cell(atColumnIndex: 0, rowIndex: i).contentView is NSTextField && (g.cell(atColumnIndex: 0, rowIndex: i).contentView as! NSTextField).stringValue.isEmpty {
        g.row(at: i).topPadding = -6
    }
    g.translatesAutoresizingMaskIntoConstraints = false
    let v = NSView()
    v.addSubview(g)
    NSLayoutConstraint.activate([g.topAnchor.constraint(equalTo: v.topAnchor, constant: 24), g.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20), g.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20)])
    return v
}

// MARK: - Settings

final class SettingsWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    unowned let app: AppDelegate
    /// Toolbar-style panes like Safari's settings. (The old NSTabView strip drew white labels on a white bar in dark mode.)
    private let tabs = NSTabViewController()
    private var mcpStatus = NSTextField(labelWithString: "")
    private var tokenField = NSTextField(labelWithString: "")
    private var showToken = false
    private var cmdField = NSTextField(wrappingLabelWithString: "")
    private var portField = NSTextField()
    private var claudeStatus = NSTextField(labelWithString: "")
    private let activity = NSTableView()
    private var recFolder = NSTextField(labelWithString: "")
    private var dlFolder = NSTextField(labelWithString: "")
    private var neverLabel = NSTextField(labelWithString: "")
    private let serverList = NSStackView()
    private let serverMsg = NSTextField(wrappingLabelWithString: "")

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 540), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Tern Settings"
        w.isReleasedWhenClosed = false
        w.toolbarStyle = .preference
        super.init(window: w)
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = false
        tabs.addTabViewItem(item("General", "gearshape", general()))
        tabs.addTabViewItem(item("Tabs", "sidebar.left", tabsPane()))
        tabs.addTabViewItem(item("Passwords", "key", passwords()))
        tabs.addTabViewItem(item("AI & MCP", "sparkles", ai()))
        tabs.addTabViewItem(item("Agent", "terminal", agentPane()))
        tabs.addTabViewItem(item("Recording", "record.circle", recordingPane()))
        w.contentViewController = tabs
        w.setContentSize(NSSize(width: 680, height: 540))
        w.center()
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .ternActivity, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .ternSettings, object: nil)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(tab: String? = nil) {
        if let t = tab, let i = tabs.tabViewItems.firstIndex(where: { $0.label == t }) { tabs.selectedTabViewItemIndex = i }
        showWindow(nil); window?.makeKeyAndOrderFront(nil)
        refresh()
    }

    private func item(_ title: String, _ symbol: String, _ v: NSView) -> NSTabViewItem {
        let vc = NSViewController()
        v.frame = NSRect(x: 0, y: 0, width: 680, height: 540)
        vc.view = v
        vc.preferredContentSize = NSSize(width: 680, height: 540)
        let i = NSTabViewItem(viewController: vc)
        i.label = title
        i.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        return i
    }
    private var s: Settings { get { Store.shared.settings } set { Store.shared.settings = newValue } }

    private let clearBlock = NSButton(title: "", target: nil, action: nil)
    @objc func setBlockAds(_ b: NSButton) { s.blockAds = b.state == .on }
    @objc func clearBlockOff() { s.blockOff = [] }

    private func general() -> NSView {
        clearBlock.target = self; clearBlock.action = #selector(clearBlockOff); clearBlock.bezelStyle = .rounded; clearBlock.controlSize = .small
        let engines = SearchEngine.all.map { ($0.name, $0.id) }
        dlFolder.lineBreakMode = .byTruncatingMiddle
        dlFolder.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseDownloads))
        let def = NSButton(title: "Make Tern the default browser", target: self, action: #selector(makeDefault))
        return grid([
            row("Search engine:", [popup(engines, s.searchEngine, self, #selector(setEngine(_:)))]),
            row("", [check("Show search suggestions while typing", s.searchSuggestions, self, #selector(setSuggest(_:)))]),
            row("Privacy:", [check("Block ads and trackers", s.blockAds, self, #selector(setBlockAds(_:))), clearBlock]),
            row("", [note("Pages load faster and see less of you. If a site misbehaves, click the lock in the address bar and switch it off there.")]),
            row("On launch:", [check("Reopen the tabs from last time", s.restoreSession, self, #selector(setRestore(_:)))]),
            row("Appearance:", [popup([("Follow macOS", "system"), ("Light", "light"), ("Dark", "dark")], s.theme, self, #selector(setTheme(_:)))]),
            row("Downloads:", [dlFolder, choose]),
            row("", [def]),
        ])
    }

    private func tabsPane() -> NSView {
        let close = popup([("Never", "0"), ("1 hour", "1"), ("4 hours", "4"), ("8 hours", "8"), ("12 hours", "12"), ("1 day", "24"), ("3 days", "72")], String(Int(s.autoCloseHours)), self, #selector(setClose(_:)))
        let sleep = popup([("Never", "0"), ("5 minutes", "5"), ("15 minutes", "15"), ("30 minutes", "30"), ("1 hour", "60"), ("2 hours", "120")], String(Int(s.sleepMinutes)), self, #selector(setSleep(_:)))
        return grid([
            row("Close tabs I haven't viewed for:", [close]),
            row("", [note("Pinned tabs and tabs playing sound or being recorded are never closed. Closed tabs can be reopened from History → Recently Closed (⇧⌘T).")]),
            row("Put background tabs to sleep after:", [sleep]),
            row("", [note("A sleeping tab frees its memory and reloads when you open it — this keeps Tern light even with many tabs.")]),
            row("Tab bar:", [check("Collapse the vertical tabs to icons", s.sidebarCollapsed, self, #selector(setCollapsed(_:)))]),
            row("", [check("Open collapsed tabs when the pointer is on them", s.sidebarHoverExpand, self, #selector(setHoverExpand(_:)))]),
            row("", [note("Like Edge: the tab strip slides open over the page while you point at it. Turn off to open it only with the button (⌥⌘S); pointing at a tab then shows its name.")]),
            row("", [check("Show the favorites bar", s.showFavoritesBar, self, #selector(setFavBar(_:)))]),
        ])
    }

    private func passwords() -> NSView {
        let open = NSButton(title: "Open Passwords & Authenticator…", target: app, action: #selector(AppDelegate.showWallet))
        let imp = NSButton(title: "Import from CSV…", target: app, action: #selector(AppDelegate.importPasswords))
        let clr = NSButton(title: "Clear list", target: self, action: #selector(clearNever))
        return grid([
            row("Passwords:", [check("Offer to save passwords", s.savePasswords, self, #selector(setSave(_:)))]),
            row("", [check("Fill sign-in forms and authenticator codes automatically", s.autofill, self, #selector(setAutofill(_:)))]),
            row("", [note("Passwords and authenticator secrets are stored encrypted on this Mac (AES-GCM, key in your Keychain). They are never shared with AI tools. Seeing a password needs Touch ID or your Mac password.")]),
            row("", [open]),
            row("Import:", [imp]),
            row("", [note("Edge: edge://settings/passwords → ⋯ → Export passwords. Chrome, Firefox and Safari (with codes) CSV files work too.")]),
            row("Never saved for:", [neverLabel, clr]),
        ])
    }

    private func ai() -> NSView {
        portField.stringValue = String(s.mcp.port)
        portField.widthAnchor.constraint(equalToConstant: 64).isActive = true
        portField.target = self; portField.action = #selector(setPort(_:))
        tokenField.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        tokenField.lineBreakMode = .byTruncatingMiddle
        tokenField.widthAnchor.constraint(equalToConstant: 200).isActive = true
        cmdField.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
        cmdField.isSelectable = true
        cmdField.preferredMaxLayoutWidth = 440
        let eye = iconButton("eye", "Show / hide", self, #selector(toggleToken))
        let regen = iconButton("arrow.clockwise", "New token (AI clients must be set up again)", self, #selector(regenToken))
        let copyCmd = NSButton(title: "Copy Claude Code command", target: self, action: #selector(copyCmd))
        let copyJSON = NSButton(title: "Copy JSON config", target: self, action: #selector(copyJSON))
        let models = [("Claude Code default", ""), ("Fable", "fable"), ("Opus", "opus"), ("Sonnet", "sonnet"), ("Haiku (fastest, cheapest)", "haiku")]
        activity.addTableColumn(col("time", "Time", 58)); activity.addTableColumn(col("client", "Client", 70)); activity.addTableColumn(col("tool", "Tool", 100))
        activity.addTableColumn(col("target", "Target", 120)); activity.addTableColumn(col("result", "Result", 52)); activity.addTableColumn(col("ms", "ms", 36))
        activity.style = .plain
        activity.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        activity.dataSource = self; activity.delegate = self
        activity.rowHeight = 18
        activity.usesAlternatingRowBackgroundColors = true
        let sc = NSScrollView(); sc.documentView = activity; sc.hasVerticalScroller = true; sc.borderType = .bezelBorder
        sc.heightAnchor.constraint(equalToConstant: 110).isActive = true
        sc.widthAnchor.constraint(equalToConstant: 470).isActive = true
        let g = grid([
            row("MCP server:", [check("Let AI clients use Tern (Claude Code, Claude Desktop…)", s.mcp.enabled, self, #selector(setMCP(_:)))]),
            row("", [mcpStatus]),
            row("Access:", [popup([("Read only — tabs, page text, screenshots", "read"), ("Read & control — also click, type, open pages", "control")], s.mcp.access, self, #selector(setAccess(_:)))]),
            row("", [check("Ask me before every action", s.mcp.confirmActions, self, #selector(setConfirm(_:))), check("Allow run_js", s.mcp.allowScript, self, #selector(setScript(_:)))]),
            row("Port / token:", [portField, tokenField, eye, regen]),
            row("Connect:", [copyCmd, copyJSON]),
            row("", [cmdField]),
            row("Agent panel:", [claudeStatus]),
            row("Model:", [popup(models, s.agentModel, self, #selector(setModel(_:))), check("Agent may click and type on pages", s.agentCanAct, self, #selector(setAgentAct(_:)))]),
            row("", [check("Mouse & keyboard mode — real clicks at screenshot positions and real key presses (also for AI clients)", s.realInput, self, #selector(setRealInput(_:)))]),
            row("Recent AI activity:", [sc]),
        ])
        return g
    }

    /// What the agent panel may use on this Mac: Claude Code's file and terminal tools, and other MCP servers.
    private func agentPane() -> NSView {
        let files = [("Off — web pages only", "off"), ("Read files", "read"), ("Read & edit files", "write"), ("Edit files & run terminal commands", "full")]
        serverList.orientation = .vertical; serverList.alignment = .leading; serverList.spacing = 4
        serverMsg.font = .systemFont(ofSize: 11.5); serverMsg.textColor = .secondaryLabelColor; serverMsg.preferredMaxLayoutWidth = 420
        let edit = NSButton(title: "Edit servers.json…", target: self, action: #selector(editServers))
        let pel = NSButton(title: "Add Pelican", target: self, action: #selector(addPelican))
        let reload = iconButton("arrow.clockwise", "Reload the list", self, #selector(reloadServers))
        let g = grid([
            row("Files & terminal:", [popup(files, s.agentFiles, self, #selector(setAgentFiles(_:)))]),
            row("", [note("Uses Claude Code's own Read / Edit / Bash tools. Folders: paste a folder path into the chat (or drop a folder on it) and the AI may read it, even when this is off. Edits and commands stay inside those folders, except commands in the last mode.")]),
            row("MCP servers:", [check("Use my Claude Code MCP servers (~/.claude.json)", s.agentClaudeMCP, self, #selector(setClaudeMCP(_:)))]),
            row("", [serverList]),
            row("", [edit, pel, reload]),
            row("", [serverMsg]),
            row("", [note("Local (stdio) servers such as filesystem or a terminal run as your user while the agent works. Kestrel runs Claude Code itself and has no MCP server to add; Pelican's server shares only the databases you allow in Pelican.")]),
        ])
        reloadServers()
        return g
    }

    @objc func setAgentFiles(_ p: NSPopUpButton) { s.agentFiles = val(p) }
    @objc func setClaudeMCP(_ b: NSButton) { s.agentClaudeMCP = b.state == .on; reloadServers() }
    @objc func editServers() { AgentServers.edit(); serverMsg.stringValue = "Save the file, then press ↻." }
    @objc func addPelican() { serverMsg.stringValue = AgentServers.addPelican(); reloadServers() }
    @objc func toggleServer(_ b: NSButton) {
        let n = b.identifier?.rawValue ?? ""
        var off = s.agentMCPOff; off.removeAll { $0 == n }
        if b.state == .off { off.append(n) }
        s.agentMCPOff = off
    }
    @objc func reloadServers() {
        serverList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let all = AgentServers.all()
        if all.isEmpty { serverList.addArrangedSubview(note("No other servers yet.")) }
        for e in all {
            let b = check("\(e.name)  —  \(e.kind), from \(e.source)", e.on, self, #selector(toggleServer(_:)))
            b.identifier = NSUserInterfaceItemIdentifier(e.name)
            serverList.addArrangedSubview(b)
        }
    }

    private func col(_ id: String, _ t: String, _ w: CGFloat) -> NSTableColumn {
        let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = t; c.width = w; return c
    }

    private func recordingPane() -> NSView {
        recFolder.lineBreakMode = .byTruncatingMiddle
        recFolder.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
        return grid([
            row("Save to:", [recFolder, NSButton(title: "Choose…", target: self, action: #selector(chooseRecordings))]),
            row("Tab video:", [popup([("24 fps", "24"), ("30 fps", "30"), ("60 fps", "60")], String(s.recordFps), self, #selector(setFps(_:)))]),
            row("", [note("“Record This Tab” and “Scroll Record” capture only the page, need no permission, and have no sound.")]),
            row("Screen video:", [check("Show mouse clicks", s.recordShowClicks, self, #selector(setClicks(_:)))]),
            row("", [check("Record the microphone", s.recordMic, self, #selector(setMic(_:)))]),
            row("", [note("“Record Full Screen” uses macOS screen recording. The first time, macOS asks you to allow Tern in Privacy & Security → Screen & System Audio Recording.")]),
        ])
    }

    @objc func refresh() {
        let m = s.mcp
        let running = app.mcpServer?.isRunning ?? false
        mcpStatus.stringValue = m.enabled ? (running ? "● Running at http://127.0.0.1:\(m.port)/mcp" : "○ Not running — \(app.mcpError ?? "starting…")") : "Off. The Agent panel still works (it uses its own private token)."
        mcpStatus.textColor = m.enabled && running ? .systemGreen : .secondaryLabelColor
        tokenField.stringValue = showToken ? m.token : String(repeating: "•", count: 22)
        cmdField.stringValue = showToken ? claudeCmd() : claudeCmd().replacingOccurrences(of: m.token, with: "••••••")
        claudeStatus.stringValue = Shell.claudeBinary().map { "Claude Code found: \(($0 as NSString).abbreviatingWithTildeInPath)" } ?? "Claude Code CLI not found — install it and run `claude` once to sign in."
        claudeStatus.textColor = Shell.claudeBinary() == nil ? .systemOrange : .secondaryLabelColor
        recFolder.stringValue = s.recordingsDir
        dlFolder.stringValue = s.downloadsDir
        clearBlock.title = "Forget \(s.blockOff.count) exception\(s.blockOff.count == 1 ? "" : "s")"
        clearBlock.isHidden = s.blockOff.isEmpty
        neverLabel.stringValue = Vault.shared.data.never.isEmpty ? "(none)" : Vault.shared.data.never.prefix(4).joined(separator: ", ") + (Vault.shared.data.never.count > 4 ? " +\(Vault.shared.data.never.count - 4)" : "")
        activity.reloadData()
    }

    func claudeCmd() -> String { "claude mcp add --transport http tern http://127.0.0.1:\(s.mcp.port)/mcp --header \"Authorization: Bearer \(s.mcp.token)\"" }

    func numberOfRows(in t: NSTableView) -> Int { app.automation.activity.count }
    func tableView(_ t: NSTableView, objectValueFor c: NSTableColumn?, row: Int) -> Any? {
        let list = app.automation.activity
        let e = list[list.count - 1 - row]
        switch c?.identifier.rawValue ?? "" {
        case "time": let f = DateFormatter(); f.dateFormat = "HH:mm:ss"; return f.string(from: e.time)
        case "client": return e.client
        case "tool": return e.tool
        case "target": return e.target
        case "result": return e.ok ? "ok" : e.denied ? "denied" : "error"
        case "ms": return e.ms
        default: return nil
        }
    }
    func tableView(_ t: NSTableView, willDisplayCell cell: Any, for c: NSTableColumn?, row: Int) {
        guard let tc = cell as? NSTextFieldCell else { return }
        tc.font = .systemFont(ofSize: 11)
        let list = app.automation.activity
        let e = list[list.count - 1 - row]
        tc.textColor = c?.identifier.rawValue == "result" ? (e.ok ? .systemGreen : e.denied ? .systemOrange : .systemRed) : .labelColor
    }

    private func val(_ p: NSPopUpButton) -> String { p.selectedItem?.representedObject as? String ?? "" }
    @objc func setEngine(_ p: NSPopUpButton) { s.searchEngine = val(p) }
    @objc func setSuggest(_ b: NSButton) { s.searchSuggestions = b.state == .on }
    @objc func setRestore(_ b: NSButton) { s.restoreSession = b.state == .on }
    @objc func setTheme(_ p: NSPopUpButton) { s.theme = val(p) }
    @objc func setClose(_ p: NSPopUpButton) { s.autoCloseHours = Double(val(p)) ?? 8 }
    @objc func setSleep(_ p: NSPopUpButton) { s.sleepMinutes = Double(val(p)) ?? 30 }
    @objc func setCollapsed(_ b: NSButton) { s.sidebarCollapsed = b.state == .on }
    @objc func setHoverExpand(_ b: NSButton) { s.sidebarHoverExpand = b.state == .on }
    @objc func setFavBar(_ b: NSButton) { s.showFavoritesBar = b.state == .on }
    @objc func setSave(_ b: NSButton) { s.savePasswords = b.state == .on }
    @objc func setAutofill(_ b: NSButton) { s.autofill = b.state == .on }
    @objc func clearNever() { Vault.shared.update { $0.never = [] }; refresh() }
    @objc func setMCP(_ b: NSButton) { s.mcp.enabled = b.state == .on; app.applyMCP() }
    @objc func setAccess(_ p: NSPopUpButton) { s.mcp.access = val(p) }
    @objc func setConfirm(_ b: NSButton) { s.mcp.confirmActions = b.state == .on }
    @objc func setScript(_ b: NSButton) { s.mcp.allowScript = b.state == .on }
    @objc func setPort(_ f: NSTextField) { if let p = Int(f.stringValue), (1024...65535).contains(p) { s.mcp.port = p; app.applyMCP() } else { f.stringValue = String(s.mcp.port) } }
    @objc func toggleToken() { showToken.toggle(); refresh() }
    @objc func regenToken() { s.mcp.token = MCPSettings.newToken(); refresh() }
    @objc func copyCmd() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(claudeCmd(), forType: .string) }
    @objc func copyJSON() {
        let j: [String: Any] = ["mcpServers": ["tern": ["type": "http", "url": "http://127.0.0.1:\(s.mcp.port)/mcp", "headers": ["Authorization": "Bearer \(s.mcp.token)"]]]]
        let d = (try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(String(decoding: d, as: UTF8.self), forType: .string)
    }
    @objc func setModel(_ p: NSPopUpButton) { s.agentModel = val(p) }
    @objc func setAgentAct(_ b: NSButton) { s.agentCanAct = b.state == .on }
    @objc func setRealInput(_ b: NSButton) { s.realInput = b.state == .on }
    @objc func setFps(_ p: NSPopUpButton) { s.recordFps = Int(val(p)) ?? 30 }
    @objc func setClicks(_ b: NSButton) { s.recordShowClicks = b.state == .on }
    @objc func setMic(_ b: NSButton) { s.recordMic = b.state == .on }
    @objc func chooseRecordings() { pickFolder { self.s.recordingsDir = ($0 as NSString).abbreviatingWithTildeInPath; self.refresh() } }
    @objc func chooseDownloads() { pickFolder { self.s.downloadsDir = ($0 as NSString).abbreviatingWithTildeInPath; self.refresh() } }
    private func pickFolder(_ done: @escaping (String) -> Void) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.beginSheetModal(for: window!) { r in if r == .OK, let u = p.url { done(u.path) } }
    }
    @objc func makeDefault() {
        let id = Bundle.main.bundleIdentifier ?? "local.tern.app" as CFString as String
        LSSetDefaultHandlerForURLScheme("http" as CFString, id as CFString)
        LSSetDefaultHandlerForURLScheme("https" as CFString, id as CFString)
    }
}

// MARK: - Passwords & Authenticator

final class WalletWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    unowned let app: AppDelegate
    private let seg = NSSegmentedControl(labels: ["Passwords", "Authenticator"], trackingMode: .selectOne, target: nil, action: nil)
    private let search = NSSearchField()
    private let table = NSTableView()
    private let buttons = NSStackView()
    private let empty = NSTextField(labelWithString: "")
    private var unlockedUntil = Date.distantPast
    private var revealed: Set<String> = []
    private var timer: Timer?
    private var mode: Int { seg.selectedSegment }

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Passwords & Authenticator"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 320)
        super.init(window: w)
        let v = NSView()
        seg.selectedSegment = 0
        seg.target = self; seg.action = #selector(modeChanged)
        search.placeholderString = "Search"
        search.delegate = self
        table.dataSource = self; table.delegate = self
        table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.doubleAction = #selector(copyMain)
        table.target = self
        table.style = .plain
        let sc = NSScrollView(); sc.documentView = table; sc.hasVerticalScroller = true
        buttons.orientation = .horizontal; buttons.spacing = 8
        empty.textColor = .secondaryLabelColor; empty.alignment = .center
        for x in [seg, search, sc, buttons, empty] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            seg.topAnchor.constraint(equalTo: v.topAnchor, constant: 14), seg.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
            search.centerYAnchor.constraint(equalTo: seg.centerYAnchor), search.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16), search.widthAnchor.constraint(equalToConstant: 220),
            sc.topAnchor.constraint(equalTo: seg.bottomAnchor, constant: 12), sc.leadingAnchor.constraint(equalTo: v.leadingAnchor), sc.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            sc.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16), buttons.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -16), buttons.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            empty.centerXAnchor.constraint(equalTo: sc.centerXAnchor), empty.centerYAnchor.constraint(equalTo: sc.centerYAnchor),
        ])
        w.contentView = v
        w.center()
        setupColumns()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternVault, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func show(mode m: Int = 0) {
        seg.selectedSegment = m
        setupColumns()
        showWindow(nil); window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in if self?.mode == 1 && self?.window?.isVisible == true { self?.refreshCodes() } }
    }

    @objc func modeChanged() { revealed = []; setupColumns() }

    private func setupColumns() {
        table.tableColumns.forEach(table.removeTableColumn)
        func c(_ id: String, _ t: String, _ w: CGFloat) { let x = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); x.title = t; x.width = w; table.addTableColumn(x) }
        buttons.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func b(_ t: String, _ s: Selector) { buttons.addArrangedSubview(NSButton(title: t, target: self, action: s)) }
        if mode == 0 {
            c("site", "Website", 220); c("user", "Username", 220); c("pass", "Password", 180)
            b("Add…", #selector(addLogin)); b("Copy Username", #selector(copyUser)); b("Copy Password", #selector(copyPass)); b("Show", #selector(reveal)); b("Delete", #selector(deleteItem))
            b("Import CSV…", #selector(AppDelegate.importPasswords)); (buttons.arrangedSubviews.last as? NSButton)?.target = app
            b("Export CSV…", #selector(exportCSV))
        } else {
            c("acct", "Account", 300); c("code", "Code", 160); c("left", "Changes in", 120)
            b("Add…", #selector(addOTP)); b("Scan QR on Page", #selector(scanPage)); b("Scan QR Image…", #selector(scanImage)); b("Copy Code", #selector(copyMain)); b("Delete", #selector(deleteItem))
        }
        reload()
    }

    private var logins: [Login] {
        let q = search.stringValue.lowercased()
        return Vault.shared.data.logins.filter { q.isEmpty || $0.host.contains(q) || $0.username.lowercased().contains(q) }.sorted { $0.host < $1.host }
    }
    private var otps: [OTPEntry] {
        let q = search.stringValue.lowercased()
        return Vault.shared.data.otps.filter { q.isEmpty || $0.issuer.lowercased().contains(q) || $0.account.lowercased().contains(q) }
    }

    @objc func reload() {
        if !Vault.shared.ready { Vault.shared.unlock() }
        table.reloadData()
        let n = mode == 0 ? logins.count : otps.count
        empty.isHidden = n > 0
        empty.stringValue = mode == 0 ? "No saved passwords yet. Tern offers to save them when you sign in, or import a CSV from Edge." : "No authenticator accounts. Add one with a setup key, an otpauth:// link, or scan the QR code a site shows you."
        if let e = Vault.shared.error { empty.stringValue = e; empty.isHidden = false }
    }
    private func refreshCodes() {
        guard table.numberOfRows > 0 else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: 0..<table.numberOfRows), columnIndexes: IndexSet(integersIn: 1..<3))
    }
    func controlTextDidChange(_ n: Notification) { reload() }

    func numberOfRows(in t: NSTableView) -> Int { mode == 0 ? logins.count : otps.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let id = c?.identifier.rawValue ?? ""
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        if mode == 0 {
            let l = logins[row]
            switch id {
            case "site": f.stringValue = l.host
            case "user": f.stringValue = l.username.isEmpty ? "—" : l.username
            default: f.stringValue = revealed.contains(l.id) ? l.password : String(repeating: "•", count: 10); f.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            }
        } else {
            let e = otps[row]
            switch id {
            case "acct": f.stringValue = e.issuer.isEmpty ? e.account : "\(e.issuer) — \(e.account)"
            case "code":
                let code = TOTP.code(e)
                f.stringValue = code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
                f.font = .monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
                f.textColor = TOTP.remaining(e) <= 5 ? .systemRed : .labelColor
            default: f.stringValue = "\(TOTP.remaining(e)) s"; f.textColor = .secondaryLabelColor
            }
        }
        let cell = NSTableCellView(); cell.addSubview(f)
        f.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([f.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), f.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4), f.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    private var selLogin: Login? { mode == 0 && table.selectedRow >= 0 && table.selectedRow < logins.count ? logins[table.selectedRow] : nil }
    private var selOTP: OTPEntry? { mode == 1 && table.selectedRow >= 0 && table.selectedRow < otps.count ? otps[table.selectedRow] : nil }
    private func copy(_ s: String) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s, forType: .string) }

    /// Touch ID / Mac password before showing or exporting passwords (remembered for 5 minutes).
    private func unlock(_ reason: String, _ then: @escaping () -> Void) {
        if Date() < unlockedUntil || Store.shared.custom { return then() }
        let ctx = LAContext()
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else { return then() }
        ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async { if ok { self.unlockedUntil = Date().addingTimeInterval(300); then() } }
        }
    }

    @objc func copyUser() { if let l = selLogin { copy(l.username) } }
    @objc func copyPass() { if let l = selLogin { unlock("copy a saved password") { self.copy(l.password) } } }
    @objc func reveal() { if let l = selLogin { unlock("show a saved password") { if self.revealed.contains(l.id) { self.revealed.remove(l.id) } else { self.revealed.insert(l.id) }; self.table.reloadData() } } }
    @objc func copyMain() { if mode == 1, let e = selOTP { copy(TOTP.code(e)) } else if mode == 0 { copyPass() } }

    @objc func deleteItem() {
        let name = selLogin.map { "\($0.username) on \($0.host)" } ?? selOTP.map { $0.issuer.isEmpty ? $0.account : $0.issuer }
        guard let n = name, let w = window else { return }
        alert("Delete \(n)?", mode == 1 ? "You can't sign in with this code anymore unless you set it up again." : "", buttons: ["Delete", "Cancel"], style: .warning, window: w) { r in
            guard r == 0 else { return }
            if let l = self.selLogin { Vault.shared.update { $0.logins.removeAll { $0.id == l.id } } }
            if let e = self.selOTP { Vault.shared.update { $0.otps.removeAll { $0.id == e.id } } }
        }
    }

    @objc func addLogin() {
        form("Add password", [("Website (e.g. github.com)", app.frontBrowser(includePrivate: false)?.current?.host ?? ""), ("Username", ""), ("Password", "")], secure: 2) { v in
            guard !v[0].isEmpty, !v[2].isEmpty else { return }
            Vault.shared.update { $0.save(host: v[0], username: v[1], password: v[2]) }
        }
    }

    @objc func exportCSV() {
        unlock("export your passwords") {
            let p = NSSavePanel(); p.nameFieldStringValue = "Tern Passwords.csv"; p.allowedFileTypes = ["csv"]
            p.message = "The file is NOT encrypted. Delete it after you import it somewhere else."
            p.beginSheetModal(for: self.window!) { r in if r == .OK, let u = p.url { try? Vault.shared.data.exportCSV().write(to: u, atomically: true, encoding: .utf8) } }
        }
    }

    @objc func addOTP() {
        form("Add authenticator account", [("otpauth:// link — or leave empty and fill the fields below", NSPasteboard.general.string(forType: .string).flatMap { $0.hasPrefix("otpauth://") ? $0 : nil } ?? ""),
                                           ("Setup key (secret)", ""), ("Service (e.g. GitHub)", ""), ("Account (e.g. you@example.com)", "")], secure: nil) { v in
            var e: OTPEntry?
            if !v[0].isEmpty { e = OTPEntry.parse(uri: v[0]) }
            else if Base32.decode(v[1]) != nil { e = OTPEntry(issuer: v[2], account: v[3], secret: v[1]) }
            guard let entry = e else { return alert("That doesn't look like a valid key or otpauth:// link.", window: self.window) }
            self.addEntry(entry)
        }
    }

    private func addEntry(_ e: OTPEntry) {
        if Vault.shared.data.otps.contains(where: { $0.secret == e.secret }) { return alert("\(e.issuer) — \(e.account) is already in the authenticator.", window: window) }
        Vault.shared.update { $0.otps.append(e) }
        alert("Added \(e.issuer.isEmpty ? e.account : e.issuer)", "The current code is \(TOTP.code(e)). Enter it on the site to finish turning on two-step sign-in.", window: window)
    }

    @objc func scanPage() {
        guard let wv = app.frontBrowser(includePrivate: false)?.current?.webView else { return alert("Open the page that shows the QR code first.", window: window) }
        Snap.visible(wv) { img in
            guard let img = img else { return }
            self.scan(img, source: "the current page")
        }
    }

    @objc func scanImage() {
        if let img = NSPasteboard.general.readObjects(forClasses: [NSImage.self])?.first as? NSImage, let cg = img.cg { return scan(cg, source: "the clipboard") }
        let p = NSOpenPanel(); p.allowedFileTypes = ["png", "jpg", "jpeg", "heic", "gif", "tiff", "pdf"]
        p.beginSheetModal(for: window!) { r in
            if r == .OK, let u = p.url, let img = NSImage(contentsOf: u), let cg = img.cg { self.scan(cg, source: u.lastPathComponent) }
        }
    }

    private func scan(_ img: CGImage, source: String) {
        let det = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let found = (det?.features(in: CIImage(cgImage: img)) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        guard let s = found.first(where: { $0.hasPrefix("otpauth://totp") }), let e = OTPEntry.parse(uri: s) else {
            return alert("No authenticator QR code found in \(source).", found.isEmpty ? "Make sure the whole QR code is visible." : "Found a QR code, but it isn't an authenticator (otpauth://totp) code.", window: window)
        }
        addEntry(e)
    }

    private func form(_ title: String, _ fields: [(String, String)], secure: Int?, done: @escaping ([String]) -> Void) {
        let a = NSAlert(); a.messageText = title
        let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 360, height: CGFloat(fields.count) * 30)); stack.orientation = .vertical; stack.spacing = 6
        let tfs = fields.enumerated().map { (i, f) -> NSTextField in
            let t = i == secure ? NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24)) : NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
            t.placeholderString = f.0; t.stringValue = f.1; stack.addArrangedSubview(t); return t
        }
        a.accessoryView = stack
        a.addButton(withTitle: "Add"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = tfs.first
        a.beginSheetModal(for: window!) { r in if r == .alertFirstButtonReturn { done(tfs.map { $0.stringValue.trimmingCharacters(in: .whitespaces) }) } }
    }
}
