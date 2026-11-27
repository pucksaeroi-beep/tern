import AppKit
import WebKit

/// The right-hand panel: chat with the current page through the Claude Code CLI, which can also act on the page via Tern's MCP tools.
final class AgentPanel: NSView, WKScriptMessageHandler, WKNavigationDelegate {
    weak var browser: BrowserWindowController?
    let width: CGFloat = 380
    private var web: WKWebView!
    private let runner = AgentRunner()
    private var ready = false
    private var queued: [[String: Any]] = []
    private var attach = Store.shared.settings.agentAttachPage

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
        web.load(URLRequest(url: URL(string: "tern://agent/")!))
        runner.events = { [weak self] e in self?.emit(e) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() { super.layout(); web.frame = bounds.insetBy(dx: 0, dy: 0) }
    override func draw(_ r: NSRect) {
        NSColor.windowBackgroundColor.setFill(); bounds.fill()
        NSColor.separatorColor.setFill(); NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    func focusInput() { emit(["type": "focus"]) }

    /// Shows a scripted conversation (README screenshots) without calling Claude.
    func demo(_ q: String, answer: String, tools: [String]) {
        emit(["type": "user", "text": q])
        emit(["type": "start"])
        for t in tools { emit(["type": "tool", "name": t, "input": ""]) }
        emit(["type": "delta", "text": answer])
        emit(["type": "done", "tokens": 3120])
    }
    func stop() { runner.stop() }

    func tabChanged() {
        guard let t = browser?.current else { return }
        emit(["type": "context", "title": t.displayTitle, "url": t.url?.absoluteString ?? "", "attach": attach, "host": t.host])
    }

    private func emit(_ e: [String: Any]) {
        guard ready else { queued.append(e); return }
        let json = String(decoding: MCPDispatcher.encode(e), as: UTF8.self)
        web.evaluateJavaScript("window.agent && agent.event(\(json))", completionHandler: nil)
    }

    func userContentController(_ u: WKUserContentController, didReceive m: WKScriptMessage) {
        guard let b = m.body as? [String: Any] else { return }
        switch b["type"] as? String ?? "" {
        case "ready":
            ready = true
            emit(["type": "status", "claude": Shell.claudeBinary() ?? "", "model": Store.shared.settings.agentModel, "canAct": Store.shared.settings.agentCanAct])
            queued.forEach(emit); queued = []
            tabChanged()
        case "send": send(b["text"] as? String ?? "")
        case "stop": runner.stop()
        case "new": runner.reset(); tabChanged()
        case "attach": attach = b["on"] as? Bool ?? true; Store.shared.settings.agentAttachPage = attach
        case "model": Store.shared.settings.agentModel = b["value"] as? String ?? ""
        case "close": browser?.toggleAgent()
        case "open": if let s = b["url"] as? String, let u = URL(string: s) { browser?.openTab(u, background: false, after: browser?.current) }
        case "copy": NSPasteboard.general.clearContents(); NSPasteboard.general.setString(b["text"] as? String ?? "", forType: .string)
        default: break
        }
    }

    // Links in answers open as browser tabs.
    func webView(_ w: WKWebView, decidePolicyFor a: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if a.navigationType == .linkActivated, let u = a.request.url, u.scheme != "tern" {
            browser?.openTab(u, background: false, after: browser?.current)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    /// Sends a message as if typed (also used by scripted runs).
    func ask(_ text: String) { emit(["type": "user", "text": text]); send(text) }

    private func send(_ text: String) {
        guard let app = browser?.app else { return }
        let t = browser?.current
        let go: (String?) -> Void = { [weak self] page in
            guard let self = self else { return }
            app.ensureMCP { err in
                if let e = err { return self.emit(["type": "error", "message": "Tern's tool server could not start: \(e)"]) }
                self.runner.run(text, page: page, tab: t, port: app.mcpPort, token: app.agentToken)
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

/// Runs one `claude -p` turn per message, resuming the same Claude Code session for follow-ups.
final class AgentRunner {
    var events: (([String: Any]) -> Void)?
    var sessionId: String?
    var lastAttached: String?
    private var proc: Process?
    private var buf = Data()
    private var gotResult = false
    private var stderr = ""
    private var sawText = false

    func reset() { stop(); sessionId = nil; lastAttached = nil }

    func stop() {
        if let p = proc, p.isRunning { p.terminate(); events?(["type": "done", "stopped": true]) }
        proc = nil
    }

    static let system = """
    You are the assistant built into Tern, the user's web browser, shown in a side panel next to the page they are viewing. \
    When the page changes, its content (as Markdown) is given inside <page> tags, and any text the user selected inside <selection>. \
    Answer about that page. Be concise; use Markdown (short paragraphs, lists, tables when useful). Reply in the language the user writes in. \
    You can use the `tern` tools: page_read (more of a long page via offset), page_snapshot (interactive elements with e-refs), click / type / select_option / press_key / scroll / navigate / tab_open, screenshot (only when layout matters). \
    Act on the page only when the user asks you to do something. Never type passwords or payment details; ask the user to do that.
    """

    func run(_ text: String, page: String?, tab: Tab?, port: Int, token: String) {
        stop()
        guard let bin = Shell.claudeBinary() else {
            events?(["type": "error", "message": "Claude Code (the `claude` command) is not installed. Install it from claude.com/claude-code, run `claude` once in Terminal to sign in, then try again."])
            return
        }
        let dir = Store.shared.dir.appendingPathComponent("agent")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = dir.appendingPathComponent("mcp.json")
        let mcp: [String: Any] = ["mcpServers": ["tern": ["type": "http", "url": "http://127.0.0.1:\(port)/mcp", "headers": ["Authorization": "Bearer \(token)"]]]]
        try? MCPDispatcher.encode(mcp).write(to: cfg, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: cfg.path)

        var args = ["-p", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
                    "--strict-mcp-config", "--mcp-config", cfg.path, "--allowedTools", "mcp__tern", "--tools", "",
                    "--setting-sources", "", "--append-system-prompt", AgentRunner.system]
        let model = Store.shared.settings.agentModel
        if !model.isEmpty { args += ["--model", model] }
        if let s = sessionId { args += ["--resume", s] }

        var prompt = ""
        if let p = page { prompt += p + "\n\n" }
        if let t = tab { prompt += "(Current tab: \(t.id) · \(t.displayTitle) · \(t.url?.absoluteString ?? ""))\n\n" }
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
        buf = Data(); gotResult = false; stderr = ""; sawText = false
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
                if !sawText, let r = j["result"] as? String { events?(["type": "delta", "text": r]) }
                var e: [String: Any] = ["type": "done"]
                if let c = j["total_cost_usd"] as? Double { e["cost"] = c }
                if let u = j["usage"] as? [String: Any] {
                    var n = 0
                    for k in ["input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"] { n += (u[k] as? Int) ?? 0 }
                    e["tokens"] = n
                }
                events?(e)
            }
        default: break
        }
    }
}
