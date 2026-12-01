import AppKit
import WebKit

/// The right-hand panel: chat with the current page through the Claude Code CLI, which can also act on the page via Tern's MCP tools.
/// Drag its left edge to resize it. Chats are kept in history (not for private windows) and export to Markdown.
final class AgentPanel: NSView, WKScriptMessageHandler, WKNavigationDelegate {
    weak var browser: BrowserWindowController?
    static let minWidth: CGFloat = 300
    var width: CGFloat { liveWidth ?? CGFloat(Store.shared.settings.agentWidth) }
    private var liveWidth: CGFloat?
    private var web: WKWebView!
    private let edge = PanelEdge()
    private let runner = AgentRunner()
    private var ready = false
    private var queued: [[String: Any]] = []
    private var attach = Store.shared.settings.agentAttachPage
    private var chat = ChatRecord()
    private var answer: ChatMessage?
    private var pointed: [[String: Any]] = []
    private var checking = false
    private var keeps: Bool { !(browser?.isPrivate ?? true) }

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init(frame: .zero)
        let c = WKWebViewConfiguration()
        c.processPool = Web.shared.pool
        c.setURLSchemeHandler(Web.shared.scheme, forURLScheme: "tern")
        c.userContentController.add(self, name: "agent")
        web = WKWebView(frame: .zero, configuration: c)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.autoresizingMask = [.width, .height]
        addSubview(web)
        edge.panel = self
        addSubview(edge)
        web.load(URLRequest(url: URL(string: "tern://agent/")!))
        runner.events = { [weak self] e in self?.track(e); self?.emit(e) }
        runner.onModel = { [weak self] m in self?.noteModel(m) }
        NotificationCenter.default.addObserver(self, selector: #selector(sendScripts), name: .ternScripts, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .ternSettings, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(syncTerminal), name: NSApplication.didBecomeActiveNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); web.frame = bounds; edge.frame = NSRect(x: 0, y: 0, width: 6, height: bounds.height) }

    // MARK: resizing

    func maxWidth() -> CGFloat {
        guard let b = browser else { return 900 }
        return max(AgentPanel.minWidth, b.root.bounds.width - b.sidebarWidth - 380)
    }
    func resize(to w: CGFloat, final: Bool) {
        let v = min(maxWidth(), max(AgentPanel.minWidth, w.rounded()))
        liveWidth = v
        browser?.layoutAll()
        if final { liveWidth = nil; Store.shared.settings.agentWidth = Double(v) }
    }
    /// Double-click the edge or "widen" from a table: switch between the normal width and a wide one.
    func toggleWide() {
        let wide = max(AgentPanel.minWidth, (maxWidth() * 0.9).rounded())
        resize(to: width >= wide - 20 ? 400 : wide, final: true)
    }

    func focusInput() { emit(["type": "focus"]) }

    /// Shows a scripted conversation (README screenshots) without calling Claude.
    func demo(_ q: String, answer: String, tools: [String], model: String = "claude-opus-5-5") {
        emit(["type": "user", "text": q])
        startTurn(q, act: false)
        let ev: [[String: Any]] = [["type": "start"], ["type": "model", "model": model]] + tools.map { ["type": "tool", "name": $0, "input": ""] }
            + [["type": "delta", "text": answer], ["type": "done", "tokens": 3120, "model": model]]
        for e in ev { track(e); emit(e) }
    }
    func stop() { runner.stop(); pick(false) }
    /// Screenshot scripts: run JavaScript in the panel page.
    func evalJS(_ js: String) { if ready { web.evaluateJavaScript(js, completionHandler: nil) } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.evalJS(js) } } }

    func tabChanged() {
        guard let t = browser?.current else { return }
        emit(["type": "context", "title": t.displayTitle, "url": t.url?.absoluteString ?? "", "attach": attach, "host": t.host,
              "notes": !AgentPrompt.siteNotes(Store.shared.settings.siteInstructions, host: t.host).isEmpty])
    }

    private func emit(_ e: [String: Any]) {
        guard ready else { queued.append(e); return }
        let json = String(decoding: MCPDispatcher.encode(e), as: UTF8.self)
        web.evaluateJavaScript("window.agent && agent.event(\(json))", completionHandler: nil)
    }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any] else { return }
        let str = { (k: String) -> String in b[k] as? String ?? "" }
        switch str("type") {
        case "ready":
            ready = true
            emit(["type": "status", "claude": Shell.claudeBinary() ?? "", "model": Store.shared.settings.agentModel, "canAct": Store.shared.settings.agentCanAct, "keeps": keeps, "hands": Store.shared.settings.realInput])
            sendModels()
            queued.forEach(emit); queued = []
            tabChanged()
            sendScripts()
        case "send": send(str("text"), act: b["act"] as? Bool ?? false)
        case "hands":
            let on = b["on"] as? Bool ?? false
            Store.shared.settings.realInput = on
            emit(["type": "hands", "on": on, "announce": true])
            if on && !Store.shared.settings.agentCanAct { emit(["type": "error", "message": "Mouse & keyboard mode needs “Agent may click and type on pages” — turn it on in Settings → AI."]) }
        case "rules":
            let k = AgentPrompt.siteKey(browser?.current?.host ?? "")
            emit(["type": "rules", "all": Store.shared.settings.agentInstructions, "site": Store.shared.settings.siteInstructions[k] ?? "", "host": k])
        case "saveRules":
            Store.shared.settings.agentInstructions = str("all")
            let k = AgentPrompt.siteKey(str("host"))
            if !k.isEmpty {
                let t = str("site").trimmingCharacters(in: .whitespacesAndNewlines)
                if t.isEmpty { Store.shared.settings.siteInstructions[k] = nil } else { Store.shared.settings.siteInstructions[k] = str("site") }
            }
            emit(["type": "rulesSaved", "count": Store.shared.settings.siteInstructions.count])
        case "stop": runner.stop()
        case "new": newChat()
        case "attach": attach = b["on"] as? Bool ?? true; Store.shared.settings.agentAttachPage = attach
        case "model": Store.shared.settings.agentModel = str("value"); sendModels()
        case "checkModels": checkModels()
        case "close": browser?.toggleAgent()
        case "widen": toggleWide()
        case "open": if let u = URL(string: str("url")) { browser?.openTab(u, background: false, after: browser?.current) }
        case "copy": NSPasteboard.general.clearContents(); NSPasteboard.general.setString(str("text"), forType: .string)
        case "export": export(nil)
        case "exportOne":
            var c = ChatRecord(url: chat.url, host: chat.host)
            c.title = ChatRecord.title(from: str("question"))
            var a = ChatMessage(role: "assistant", text: str("text")); a.model = b["model"] as? String
            c.messages = [ChatMessage(role: "user", text: str("question")), a]
            export(c)
        case "reveal": NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: str("path"))])
        case "pick": pick(b["on"] as? Bool ?? true)
        case "folder": chooseFolder()
        case "unfolder": setFolders(runner.folders.filter { $0 != str("path") })
        case "terminal": continueInTerminal()
        case "unpick": if let i = b["index"] as? Int, pointed.indices.contains(i) { pointed.remove(at: i) }
        case "history": emit(["type": "history", "items": ChatHistory.list().map { $0.summary }, "current": chat.id])
        case "load": load(str("id")); syncTerminal()
        case "deleteChat": ChatHistory.delete(str("id")); emit(["type": "history", "items": ChatHistory.list().map { $0.summary }, "current": chat.id])
        case "scripts": sendScripts()
        case "scriptToggle": Scripts.shared.setEnabled(str("id"), b["on"] as? Bool ?? false)
        case "scriptRun": let id = str("id"); Scripts.shared.runNow(id) { [weak self] r in self?.emit(["type": "scriptResult", "id": id, "result": r]) }
        case "scriptDelete":
            let id = str("id"), name = Scripts.shared.get(id)?.name ?? "this script"
            alert("Delete “\(name)”?", "It stops running and is removed from Tern.", buttons: ["Delete", "Cancel"], style: .warning, window: window) { r in if r == 0 { Scripts.shared.delete(id) } }
        default: break
        }
    }

    // Links in answers open as browser tabs.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // A file or folder dropped on the panel: put its path in the message instead of opening it.
        if let u = a.request.url, u.isFileURL {
            emit(["type": "insert", "text": u.path.contains(" ") ? "\"\(u.path)\"" : u.path])
            return decisionHandler(.cancel)
        }
        if a.navigationType == .linkActivated, let u = a.request.url, u.scheme != "tern" {
            browser?.openTab(u, background: false, after: browser?.current)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    // MARK: chat + history

    private func newChat() { runner.reset(); chat = ChatRecord(); answer = nil; pointed = []; tabChanged(); emit(["type": "folders", "list": []]) }

    // MARK: folders on this Mac, Terminal

    private func setFolders(_ list: [String]) {
        runner.folders = list
        chat.folders = list.isEmpty ? nil : list
        emit(["type": "folders", "list": list, "files": AgentRunner.split(list).files])
        if !chat.messages.isEmpty { saveChat() }
    }

    /// Folders named in a message become readable for the rest of the chat.
    private func noteFolders(in text: String) {
        let fm = FileManager.default
        let found = AgentTools.folders(in: text, home: fm.homeDirectoryForCurrentUser.path) { p in
            var d: ObjCBool = false
            return fm.fileExists(atPath: p, isDirectory: &d) ? (d.boolValue ? "dir" : "file") : nil
        }.filter { !runner.folders.contains($0) }
        guard !found.isEmpty else { return }
        setFolders(runner.folders + found)
    }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = true; p.allowsMultipleSelection = true
        p.message = "Choose folders or files the AI may read (for example a code project, or one document)"
        p.prompt = "Share with AI"
        guard let w = window else { return }
        p.beginSheetModal(for: w) { r in
            guard r == .OK else { return }
            let add = p.urls.map { $0.path }.filter { !self.runner.folders.contains($0) }
            if !add.isEmpty { self.setFolders(self.runner.folders + add) }
        }
    }

    /// Opens this chat's Claude Code session in Terminal (`claude --resume`), with Tern's tools and the same folders.
    private func continueInTerminal() {
        guard let sid = runner.sessionId ?? chat.sessionId else { return emit(["type": "toast", "text": "Send a message first — then this chat can continue in Terminal."]) }
        let dir = Store.shared.dir.appendingPathComponent("agent")
        let cfg = dir.appendingPathComponent("mcp.json")
        let (dirs, files) = AgentRunner.split(runner.folders)
        let cmd = AgentTools.resumeCommand(dir: dir.path, session: sid, mcpConfig: FileManager.default.fileExists(atPath: cfg.path) ? cfg.path : nil, folders: dirs, sharedFiles: files)
        let f = dir.appendingPathComponent("continue-in-terminal.command")
        let script = "#!/bin/zsh -l\n# Continue a Tern agent chat in Claude Code. Tern's tools work while Tern is open.\nclear\n\(cmd)\n"
        do {
            try script.write(to: f, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: f.path)
        } catch { return emit(["type": "toast", "text": "Could not write the Terminal script: \(error.localizedDescription)"]) }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([f], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, err in
            DispatchQueue.main.async {
                if let e = err { self.emit(["type": "toast", "text": "Could not open Terminal: \(e.localizedDescription)"]) }
                else { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(cmd, forType: .string)
                       self.emit(["type": "toast", "text": "Opened in Terminal (the command is also on the clipboard)."]) }
            }
        }
    }

    private func terminalTranscript(_ sid: String) -> String? {
        let dir = Store.shared.dir.appendingPathComponent("agent").path
        return try? String(contentsOfFile: TerminalTurns.transcript(home: NSHomeDirectory(), dir: dir, session: sid), encoding: .utf8)
    }

    /// Brings back what was said in Terminal after "Continue in Terminal", so this chat reads as one conversation.
    @objc private func syncTerminal() {
        guard !runner.isRunning, let sid = runner.sessionId ?? chat.sessionId, let log = terminalTranscript(sid) else { return }
        let r = TerminalTurns.parse(log, after: chat.terminalMark?.isEmpty == true ? nil : chat.terminalMark)
        guard r.mark != chat.terminalMark else { return }
        chat.terminalMark = r.mark
        guard !r.messages.isEmpty else { return }
        chat.messages += r.messages
        saveChat()
        load(chat.id, from: chat)
    }

    private func startTurn(_ text: String, act: Bool) {
        syncTerminal()
        let t = browser?.current
        if chat.messages.isEmpty { chat = ChatRecord(id: chat.id, url: t?.url?.absoluteString ?? "", host: t?.host ?? ""); chat.title = ChatRecord.title(from: text) }
        var m = ChatMessage(role: "user", text: text); if act { m.act = true }
        chat.messages.append(m)
        chat.updated = Date()
    }

    /// Mirrors runner events into the saved chat.
    private func track(_ e: [String: Any]) {
        switch e["type"] as? String ?? "" {
        case "start": answer = ChatMessage(role: "assistant", text: "")
        case "model": answer?.model = e["model"] as? String
        case "delta": answer?.text += e["text"] as? String ?? ""
        case "tool": answer?.tools.append(e["name"] as? String ?? "")
        case "done":
            if var a = answer { a.tokens = e["tokens"] as? Int; a.cost = e["cost"] as? Double; chat.messages.append(a) }
            answer = nil; saveChat()
        case "error":
            if let a = answer, !a.text.isEmpty { chat.messages.append(a) }
            answer = nil
            chat.messages.append(ChatMessage(role: "error", text: e["message"] as? String ?? "error"))
            saveChat()
        default: break
        }
    }

    private func saveChat() {
        chat.sessionId = runner.sessionId ?? chat.sessionId
        chat.updated = Date()
        if keeps && !chat.messages.isEmpty { ChatHistory.save(chat) }
    }

    private func load(_ id: String, from current: ChatRecord? = nil) {
        guard let c = current ?? ChatHistory.get(id) else { return }
        runner.reset()
        chat = c; answer = nil; pointed = []
        runner.sessionId = c.sessionId
        runner.folders = c.folders ?? []
        let msgs: [[String: Any]] = c.messages.map { m in
            var d: [String: Any] = ["role": m.role, "text": m.text, "tools": m.tools]
            if let x = m.model { d["model"] = x }; if let x = m.tokens { d["tokens"] = x }; if let x = m.cost { d["cost"] = x }; if m.act == true { d["act"] = true }
            return d
        }
        emit(["type": "restore", "messages": msgs, "title": c.title, "folders": c.folders ?? [], "files": AgentRunner.split(c.folders ?? []).files])
        tabChanged()
    }

    private func export(_ one: ChatRecord?) {
        let c = one ?? chat
        guard c.messages.contains(where: { $0.role == "assistant" }) else { return emit(["type": "toast", "text": "Nothing to export yet."]) }
        let u = Store.shared.unique(ChatExport.fileName(c), in: Store.shared.downloads)
        do {
            try ChatExport.markdown(c).write(to: u, atomically: true, encoding: .utf8)
            emit(["type": "toast", "text": "Saved \(u.lastPathComponent)", "path": u.path])
        } catch { emit(["type": "toast", "text": "Could not save: \(error.localizedDescription)"]) }
    }

    // MARK: models

    private func sendModels() {
        let st = Store.shared.settings.agentModels
        let list: [[String: Any]] = ModelName.aliases.map { a in
            var d: [String: Any] = ["alias": a.alias, "label": a.label]
            if let s = st[a.alias] { d["id"] = s.id; d["name"] = ModelName.pretty(s.id); d["ok"] = s.ok; if let e = s.error { d["error"] = e } }
            return d
        }
        emit(["type": "models", "models": list, "selected": Store.shared.settings.agentModel, "checking": checking])
    }

    /// Sends a one-word prompt to each model alias to see which ones this Claude account can use, and their real ids.
    private func checkModels() {
        guard !checking, let bin = Shell.claudeBinary() else { return }
        checking = true; sendModels()
        var left = ModelName.aliases.map { $0.alias }
        func next() {
            guard !left.isEmpty else { checking = false; sendModels(); return }
            let alias = left.removeFirst()
            AgentRunner.probe(bin, alias: alias) { [weak self] st in
                Store.shared.settings.agentModels[alias] = st
                self?.sendModels()
                next()
            }
        }
        next()
    }

    /// The real model behind each answer is remembered, so the menu shows it without a check.
    private func noteModel(_ id: String) {
        let alias = Store.shared.settings.agentModel
        if Store.shared.settings.agentModels[alias]?.id != id || Store.shared.settings.agentModels[alias]?.ok != true {
            Store.shared.settings.agentModels[alias] = ModelStatus(id: id, ok: true)
            sendModels()
        }
    }

    // MARK: pointing at elements

    private func pick(_ on: Bool) {
        guard let t = browser?.current, t.url?.scheme?.hasPrefix("http") == true else {
            if on { emit(["type": "toast", "text": "Open a web page first."]); emit(["type": "picking", "on": false]) }
            return
        }
        t.js("pick", ["on": on]) { [weak self] r in
            if case .failure(let e) = r { self?.emit(["type": "toast", "text": e.localizedDescription]); self?.emit(["type": "picking", "on": false]); return }
            self?.emit(["type": "picking", "on": on])
            if on, let w = t.webView { w.window?.makeFirstResponder(w) }
        }
    }

    /// The content script reports the element the user clicked in pick mode.
    func picked(_ m: [String: Any]) {
        emit(["type": "picking", "on": false])
        window?.makeFirstResponder(web)
        guard let e = m["element"] as? [String: Any] else { return focusInput() }
        pointed.append(e)
        emit(["type": "pointed", "element": e])
    }

    @objc private func settingsChanged() { if ready { emit(["type": "hands", "on": Store.shared.settings.realInput]) } }

    @objc private func sendScripts() {
        let host = browser?.current?.host ?? ""
        emit(["type": "scripts", "items": Scripts.shared.payload(), "host": host])
    }
    func scriptsChanged(highlight id: String) { emit(["type": "scriptSaved", "id": id]) }

    /// Sends a message as if typed (also used by scripted runs).
    func ask(_ text: String, act: Bool = false) { emit(["type": "user", "text": text, "act": act]); send(text, act: act) }

    private func send(_ text: String, act: Bool) {
        guard let app = browser?.app else { return }
        let t = browser?.current
        startTurn(text, act: act)
        if AgentTools.isSlashCommand(text) {
            // Claude Code commands (/compact, /context, /usage, /mcp…) must be the whole prompt.
            return app.ensureMCP { [weak self] err in
                guard let self = self else { return }
                if let e = err { return self.emit(["type": "error", "message": "Tern's tool server could not start: \(e)"]) }
                self.runner.run(text.trimmingCharacters(in: .whitespacesAndNewlines), raw: true, page: nil, tab: nil, port: app.mcpPort, token: app.agentToken)
            }
        }
        noteFolders(in: text)
        if act && !Store.shared.settings.agentCanAct {
            return emit(["type": "error", "message": "The agent may not click or type on pages. Turn on “Agent may click and type on pages” in Settings → AI."])
        }
        var message = act ? AgentPrompt.act(text, tab: t?.id ?? "", hands: Store.shared.settings.realInput) : text
        if !pointed.isEmpty { message = AgentPrompt.picked(pointed) + "\n\n" + message; pointed = []; emit(["type": "pointedClear"]) }
        let notes = AgentPrompt.siteNotes(Store.shared.settings.siteInstructions, host: t?.host ?? "")
        if !notes.isEmpty && !(browser?.isPrivate ?? false) { message = notes + "\n\n" + message }
        let go: (String?) -> Void = { [weak self] page in
            guard let self = self else { return }
            app.ensureMCP { err in
                if let e = err { return self.emit(["type": "error", "message": "Tern's tool server could not start: \(e)"]) }
                self.runner.run(message, page: page, tab: t, port: app.mcpPort, token: app.agentToken)
            }
        }
        guard attach, let tab = t, tab.url?.scheme?.hasPrefix("http") == true, !(browser?.isPrivate ?? false) else { return go(nil) }
        let key = tab.url?.absoluteString ?? ""
        if runner.lastAttached == key { return go(nil) }
        emit(["type": "reading"])
        Markdown.of(tab, full: false, lean: true) { r in
            var page: String? = nil
            if case .success(let md) = r {
                let limit = 14000
                let body = md.count > limit ? String(md.prefix(limit)) + "\n\n[… page continues — use page_read with offset=\(limit) for more]" : md
                page = "<page tab=\"\(tab.id)\" url=\"\(key)\">\n\(body)\n</page>"
                self.runner.lastAttached = key
            }
            tab.webView?.evaluateJavaScript("String(getSelection())") { sel, _ in
                if let s = sel as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    page = (page ?? "") + "\n<selection>\n\(s.prefix(4000))\n</selection>"
                }
                go(page)
            }
        }
    }
}

/// The left edge of the agent panel: drag to resize, double-click to switch between normal and wide.
final class PanelEdge: NSView {
    weak var panel: AgentPanel?
    private var startX: CGFloat = 0, startW: CGFloat = 0
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with e: NSEvent) {
        if e.clickCount == 2 { panel?.toggleWide(); return }
        startX = e.locationInWindow.x; startW = panel?.width ?? 400
    }
    override func mouseDragged(with e: NSEvent) { panel?.resize(to: startW + (startX - e.locationInWindow.x), final: false) }
    override func mouseUp(with e: NSEvent) { if e.clickCount < 2 { panel?.resize(to: startW + (startX - e.locationInWindow.x), final: true) } }
}

/// Saved chats: one JSON file each in <profile>/agent/history.
enum ChatHistory {
    static var dir: URL {
        let d = Store.shared.dir.appendingPathComponent("agent/history")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func file(_ id: String) -> URL { dir.appendingPathComponent(id.filter { $0.isLetter || $0.isNumber || $0 == "-" } + ".json") }
    static func save(_ c: ChatRecord) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        if let d = try? enc.encode(c) { try? d.write(to: file(c.id), options: .atomic) }
    }
    static func get(_ id: String) -> ChatRecord? { Store.read(ChatRecord.self, file(id)) }
    static func delete(_ id: String) { try? FileManager.default.removeItem(at: file(id)) }
    static func list(limit: Int = 200) -> [ChatRecord] {
        let fs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return fs.filter { $0.pathExtension == "json" }.compactMap { Store.read(ChatRecord.self, $0) }.sorted { $0.updated > $1.updated }.prefix(limit).map { $0 }
    }
}

/// Runs one `claude -p` turn per message, resuming the same Claude Code session for follow-ups.
final class AgentRunner {
    var events: (([String: Any]) -> Void)?
    var sessionId: String?
    var lastAttached: String?
    var onModel: ((String) -> Void)?
    private var model: String?
    private var proc: Process?
    var isRunning: Bool { proc?.isRunning ?? false }
    private var buf = Data()
    private var gotResult = false
    private var stderr = ""
    private var sawText = false

    func reset() { stop(); sessionId = nil; lastAttached = nil; folders = []; contextTokens = 0; lastWindow = nil }

    func stop() {
        if let p = proc, p.isRunning { p.terminate(); events?(["type": "done", "stopped": true]) }
        proc = nil
    }

    static let system = """
    You are the assistant built into Tern, the user's web browser, shown in a side panel next to the page they are viewing. \
    When the page changes, its content (as Markdown) is given inside <page> tags, and any text the user selected inside <selection>. \
    Answer about that page. Be concise; use Markdown (short paragraphs, lists, tables when useful). Reply in the language the user writes in. \
    You can use the `tern` tools: page_read (more of a long page via offset), page_snapshot (interactive elements with e-refs), click / type / select_option / press_key / scroll / navigate / tab_open, screenshot (only when layout matters). \
    Act on the page only when the user asks you to do something, or sends a <task mode="browser">: then do it on the site yourself and report the result. \
    Mouse & keyboard mode: when the mouse_click tool is available, the user turned it on — click / type / press_key then send real mouse and key events, \
    and for things without a ref (game tiles, image grids, canvas, maps, iframes, editors that ignore typing) take a screenshot with grid: true \
    and use mouse_click / mouse_drag / mouse_scroll at its x,y and keyboard_type. When mouse_click is not available and you are stuck because something \
    cannot be clicked or typed into, say so and suggest turning on Mouse & keyboard mode (the mouse button under the chat box). \
    Games and puzzles: work out the real rule before playing — read the page's intro, title, help or about text. When a question seems not to match \
    the picture, it is usually a riddle with a hidden meaning (the site's name often says what), not a mistake. After a wrong answer, look at the \
    feedback or the shown answer and adjust. <site_notes> and <user_instructions> are the user's own notes; follow them. \
    <pointed> lists elements the user clicked to show you (use their ref with click/type, their selector in scripts). \
    Automation: when the user wants something repeated (stay signed in, re-login after a forced logout, refresh, keep a session alive, click a button every N minutes), \
    inspect the page (page_snapshot, element_info for selectors), then save it with script_save — a short, defensive async script that checks the page state first, \
    uses tern.fillLogin() for saved passwords (never put credentials in code) and returns a status. Prefer trigger "load" for "log in again when the login page appears", "interval" for keep-alive. \
    Tell the user it is saved OFF and how to switch it on (⚡ Scripts). \
    Spreadsheets in the page (Excel for the web, Google Sheets) draw cells on a canvas inside a frame and cut long text: to read a full value, mouse_click the cell, then page_read (it includes text inside frames, such as the formula bar) or screenshot the formula bar; in Mouse & keyboard mode mouse_scroll and press_key (arrows, Tab) work inside the grid, and typing a cell address (C12) in the Name Box jumps there. \
    Never type passwords or payment details; ask the user to do that.
    """

    /// Folders on this computer the agent may read (and edit / run commands in, per Settings → Agent).
    var folders: [String] = []
    /// What the last session start reported, for the panel ("/" menu, MCP status).
    var slashCommands: [String] = []
    private var contextTokens = 0, outputTokens = 0
    private var compacted: (Int, Int)?
    private var lastWindow: Int?

    /// Shared paths split into folders (--add-dir) and single files (a Read rule each).
    static func split(_ paths: [String]) -> (dirs: [String], files: [String]) {
        var dirs: [String] = [], files: [String] = []
        for p in paths {
            var d: ObjCBool = false
            if FileManager.default.fileExists(atPath: p, isDirectory: &d), !d.boolValue { files.append(p) } else { dirs.append(p) }
        }
        return (dirs, files)
    }

    static func filesNote(_ folders: [String]) -> String {
        let mode = Store.shared.settings.agentFiles
        let (dirs, files) = split(folders)
        var s = ""
        if !dirs.isEmpty {
            s += " Folders on the user's computer you may read with Read / Glob / Grep: " + dirs.joined(separator: ", ") + ". Use them to understand the user's code when asked."
        }
        if !files.isEmpty {
            s += " Files the user shared with you (read them with Read, by these exact paths): " + files.joined(separator: ", ") + "."
        }
        if mode == "write" { s += " You may also create and edit files there (Edit / Write)." }
        if mode == "full" { s += " You may also create and edit files and run terminal commands (Bash); be careful, and say what you ran." }
        // Tell the model how the user can give it access, instead of a flat "I can't".
        let howToShare = "click the folder button under the message box and pick folders or single files, or type the path in the chat (for example ~/Downloads)"
        let howToTerminal = "Settings → Agent → Files & terminal → \"Edit files & run terminal commands\""
        if folders.isEmpty && mode == "off" {
            s += " You cannot see files on the user's Mac right now. If they ask about their files or folders (Downloads, Desktop, a project…), " +
                 "do not just say you can't: tell them they can share them with you — \(howToShare) — and for terminal commands turn on \(howToTerminal). Then you can do it."
        } else if mode != "full" {
            s += " You cannot run terminal commands now; if a task needs them, tell the user to turn on \(howToTerminal). To see other folders or files, they can \(howToShare)."
        }
        s += " To copy code from a git web page (GitLab / GitHub), read the raw file (GitLab: /-/raw/<branch>/<path>, GitHub: raw.githubusercontent.com) instead of the rendered page; " +
             "to put code into a web code editor (Monaco, CodeMirror, Ace — e.g. GitLab's new-file editor), use `type` on the editor: it pastes the text exactly, keeping indentation."
        return s
    }

    func run(_ text: String, raw: Bool = false, page: String?, tab: Tab?, port: Int, token: String) {
        stop()
        guard let bin = Shell.claudeBinary() else {
            events?(["type": "error", "message": "Claude Code (the `claude` command) is not installed. Install it from claude.com/claude-code, run `claude` once in Terminal to sign in, then try again."])
            return
        }
        let dir = Store.shared.dir.appendingPathComponent("agent")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = dir.appendingPathComponent("mcp.json")
        var servers: [String: Any] = ["tern": ["type": "http", "url": "http://127.0.0.1:\(port)/mcp", "headers": ["Authorization": "Bearer \(token)"]]]
        var allow = ["mcp__tern"]
        for (name, conf) in AgentServers.enabled(folders: folders) where name != "tern" {
            servers[name] = conf
            allow.append("mcp__" + name)
        }
        try? MCPDispatcher.encode(["mcpServers": servers]).write(to: cfg, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cfg.path)

        var args = ["-p", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
                    "--strict-mcp-config", "--mcp-config", cfg.path]
            + { let (dirs, files) = AgentRunner.split(folders); return AgentTools.cliArgs(files: Store.shared.settings.agentFiles, folders: dirs, sharedFiles: files, allow: allow) }()
            + ["--setting-sources", "", "--append-system-prompt", AgentRunner.system + AgentRunner.filesNote(folders) + AgentPrompt.userRules(Store.shared.settings.agentInstructions)]
        let model = Store.shared.settings.agentModel
        if !model.isEmpty { args += ["--model", model] }
        if let s = sessionId { args += ["--resume", s] }

        var prompt = ""
        if !raw {
            if let p = page { prompt += p + "\n\n" }
            if let t = tab { prompt += "(Current tab: \(t.id) · \(t.displayTitle) · \(t.url?.absoluteString ?? ""))\n\n" }
        }
        prompt += text

        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = Shell.path
        env["CLAUDE_CODE_ENTRYPOINT"] = "tern"
        p.environment = env
        let inP = Pipe(), outP = Pipe(), errP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = errP
        buf = Data(); gotResult = false; stderr = ""; sawText = false; self.model = nil; compacted = nil; outputTokens = 0
        outP.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(d) }
        }
        errP.fileHandleForReading.readabilityHandler = { [weak self] h in
            let d = h.availableData
            if d.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.stderr += String(decoding: d, as: UTF8.self) }
        }
        p.terminationHandler = { [weak self] pr in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                guard let self = self, self.proc === pr else { return }
                self.proc = nil
                if !self.gotResult {
                    let last = self.stderr.split(separator: "\n").last.map(String.init) ?? "claude exited with code \(pr.terminationStatus)"
                    self.events?(["type": "error", "message": AgentRunner.explain(last)])
                }
            }
        }
        do { try p.run() } catch { events?(["type": "error", "message": error.localizedDescription]); return }
        proc = p
        events?(["type": "start"])
        inP.fileHandleForWriting.write(Data(prompt.utf8))
        inP.fileHandleForWriting.closeFile()
    }

    /// One tiny turn with `--model alias`: tells whether this account can use it, and its real id.
    static func probe(_ bin: String, alias: String, done: @escaping (ModelStatus) -> Void) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        let dir = Store.shared.dir.appendingPathComponent("agent")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = dir.appendingPathComponent("empty-mcp.json")
        try? Data("{\"mcpServers\":{}}".utf8).write(to: cfg)
        p.arguments = ["-p", "--output-format", "stream-json", "--verbose", "--strict-mcp-config", "--mcp-config", cfg.path, "--tools", "",
                       "--setting-sources", "", "--no-session-persistence"] + (alias.isEmpty ? [] : ["--model", alias])
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment; env["PATH"] = Shell.path; env["CLAUDE_CODE_ENTRYPOINT"] = "tern"; p.environment = env
        let inP = Pipe(), outP = Pipe()
        p.standardInput = inP; p.standardOutput = outP; p.standardError = Pipe()
        var finished = false
        let finish: (ModelStatus) -> Void = { s in DispatchQueue.main.async { if !finished { finished = true; done(s) } } }
        DispatchQueue.global().async {
            do { try p.run() } catch { return finish(ModelStatus(id: alias, ok: false, error: error.localizedDescription)) }
            inP.fileHandleForWriting.write(Data("Reply with just: OK".utf8)); inP.fileHandleForWriting.closeFile()
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if p.isRunning { p.terminate() } }
            let data = outP.fileHandleForReading.readDataToEndOfFile()
            var id = alias, ok = false, err: String? = "No answer"
            for line in data.split(separator: 10) {
                guard let j = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
                if j["type"] as? String == "system", let m = j["model"] as? String { id = m }
                if j["type"] as? String == "result" {
                    if id == alias, let mu = j["modelUsage"] as? [String: Any], let m = AgentRunner.mainModel(Array(mu.keys)) { id = m }
                    ok = (j["is_error"] as? Bool) != true
                    err = ok ? nil : (j["result"] as? String).map { String($0.prefix(160)) } ?? "error"
                }
            }
            finish(ModelStatus(id: id, ok: ok, error: err))
        }
    }

    /// Claude Code also calls a small model in the background; the answer's model is the other one.
    static func mainModel(_ ids: [String]) -> String? { ids.sorted().first { !$0.contains("haiku") } ?? ids.first }

    static func explain(_ m: String) -> String {
        if m.range(of: "log ?in|auth|credential|401|OAuth", options: [.regularExpression, .caseInsensitive]) != nil {
            return "Claude Code needs you to sign in: open Terminal, run `claude`, and log in. (\(m))"
        }
        return "Claude Code: \(m)"
    }

    private func consume(_ d: Data) {
        buf.append(d)
        while let i = buf.firstIndex(of: 10) {
            let line = buf.subdata(in: buf.startIndex..<i)
            buf.removeSubrange(buf.startIndex...i)
            guard !line.isEmpty, let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(j)
        }
    }

    private func handle(_ j: [String: Any]) {
        switch j["type"] as? String ?? "" {
        case "system":
            if let s = j["session_id"] as? String { sessionId = s }
            switch j["subtype"] as? String ?? "" {
            case "init":
                if let m = j["model"] as? String, !m.isEmpty { model = m; events?(["type": "model", "model": m]) }
                if let c = j["slash_commands"] as? [String] { slashCommands = c; events?(["type": "commands", "list": c]) }
                if let sv = j["mcp_servers"] as? [[String: Any]] {
                    let bad = sv.filter { ($0["status"] as? String) == "failed" }.compactMap { $0["name"] as? String }
                    if !bad.isEmpty { events?(["type": "notice", "text": "MCP server not connected: " + bad.joined(separator: ", ") + " (see Settings → Agent)"]) }
                }
            case "status":
                if (j["status"] as? String) == "compacting" { events?(["type": "tool", "name": "compacting the conversation…", "input": ""]) }
            case "compact_boundary":
                if let m = j["compact_metadata"] as? [String: Any] { compacted = ((m["pre_tokens"] as? Int) ?? 0, (m["post_tokens"] as? Int) ?? 0) }
            default: break
            }
        case "stream_event":
            guard let ev = j["event"] as? [String: Any] else { return }
            let t = ev["type"] as? String ?? ""
            if t == "message_start" && sawText { events?(["type": "delta", "text": "\n\n"]) }
            if t == "content_block_delta", let delta = ev["delta"] as? [String: Any], delta["type"] as? String == "text_delta", let s = delta["text"] as? String {
                sawText = true
                events?(["type": "delta", "text": s])
            }
        case "assistant":
            guard let msg = j["message"] as? [String: Any], let content = msg["content"] as? [[String: Any]] else { return }
            // How full the context window is: what the latest request sent plus what it wrote.
            if let u = msg["usage"] as? [String: Any], (msg["model"] as? String) != "<synthetic>" {
                let ctx = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + ((u[$1] as? Int) ?? 0) }
                if ctx > 0 { contextTokens = ctx }
            }
            for c in content where c["type"] as? String == "tool_use" {
                let name = (c["name"] as? String ?? "").replacingOccurrences(of: "mcp__tern__", with: "")
                let input = c["input"] as? [String: Any] ?? [:]
                let brief = input.filter { $0.key != "tab" }.map { "\($0.key): \(String("\($0.value)".prefix(60)))" }.sorted().joined(separator: ", ")
                events?(["type": "tool", "name": name, "input": brief])
            }
        case "result":
            gotResult = true
            if let s = j["session_id"] as? String { sessionId = s }
            if (j["is_error"] as? Bool) == true {
                events?(["type": "error", "message": AgentRunner.explain((j["result"] as? String) ?? "error")])
            } else {
                if !sawText, let r = j["result"] as? String, !r.isEmpty { events?(["type": "delta", "text": r]) }
                if let (a, b) = compacted {
                    events?(["type": "delta", "text": "Compacted the conversation: \(AgentTools.short(a)) → \(AgentTools.short(b)) tokens."])
                    contextTokens = b
                } else if !sawText, (j["result"] as? String ?? "").isEmpty, let c = j["local_command"] as? String {
                    events?(["type": "delta", "text": "Done: /\(c)"])
                }
                var e: [String: Any] = ["type": "done"]
                if model == nil, let mu = j["modelUsage"] as? [String: Any] { model = AgentRunner.mainModel(Array(mu.keys)) }
                if let m = model { e["model"] = m; onModel?(m) }
                if let c = j["total_cost_usd"] as? Double { e["cost"] = c }
                // The context used after this turn (not the sum over every request in it, which counted the same cached
                // prompt again for each tool call), out of the model's context window.
                if j["local_command"] == nil || compacted != nil, contextTokens > 0 {
                    e["tokens"] = contextTokens
                    if let mu = j["modelUsage"] as? [String: Any], let m = model ?? AgentRunner.mainModel(Array(mu.keys)),
                       let w = (mu[m] as? [String: Any])?["contextWindow"] as? Int { e["window"] = w }
                    else if let w = lastWindow { e["window"] = w }
                    if let w = e["window"] as? Int { lastWindow = w }
                }
                events?(e)
            }
        default: break
        }
    }
}
