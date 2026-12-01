import Foundation

// MARK: - Chat history

/// One message in an agent conversation, as saved in history and exported to Markdown.
public struct ChatMessage: Codable, Equatable {
    public var role: String            // user | assistant | error
    public var text: String
    public var tools: [String] = []
    public var model: String? = nil
    public var tokens: Int? = nil
    public var cost: Double? = nil
    public var act: Bool? = nil        // sent with "Do it on this page"
    public var at = Date()
    public init(role: String, text: String) { self.role = role; self.text = text }
}

public struct ChatRecord: Codable, Equatable {
    public var id: String
    public var title: String
    public var url: String
    public var host: String
    public var created: Date
    public var updated: Date
    public var sessionId: String?
    public var messages: [ChatMessage]
    public var folders: [String]? = nil   // folders on this computer the agent may read (from paths in messages)
    public var terminalMark: String? = nil  // last line of the Claude Code transcript already brought back from Terminal

    public init(id: String = UUID().uuidString.lowercased(), url: String = "", host: String = "", now: Date = Date()) {
        self.id = id; self.title = ""; self.url = url; self.host = host; created = now; updated = now; messages = []
    }

    /// A short title from the first question.
    public static func title(from text: String) -> String {
        let one = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return one.count > 60 ? String(one.prefix(59)) + "…" : one
    }

    /// A one-line summary for the history list.
    public var summary: [String: Any] {
        ["id": id, "title": title.isEmpty ? "Untitled chat" : title, "host": host, "url": url,
         "updated": updated.timeIntervalSince1970, "count": messages.filter { $0.role == "user" }.count]
    }
}

public enum ChatExport {
    /// The conversation as a Markdown document: questions as quotes, answers as they were written.
    public static func markdown(_ c: ChatRecord, now: Date = Date()) -> String {
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd HH:mm"
        var s = "# \(c.title.isEmpty ? "Chat" : c.title)\n\n"
        var meta: [String] = []
        if !c.url.isEmpty { meta.append("Page: <\(c.url)>") }
        meta.append("Date: \(df.string(from: c.created))")
        let models = Array(Set(c.messages.compactMap { $0.model })).sorted()
        if !models.isEmpty { meta.append("Model: " + models.map(ModelName.pretty).joined(separator: ", ")) }
        s += meta.map { "- " + $0 }.joined(separator: "\n") + "\n"
        for m in c.messages {
            switch m.role {
            case "user":
                s += "\n## " + (m.act == true ? "➜ " : "") + ChatRecord.title(from: m.text) + "\n\n"
                if m.text.count > 60 || m.text.contains("\n") { s += m.text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n") + "\n\n" }
            case "assistant":
                if !m.tools.isEmpty { s += "<sub>Used: " + m.tools.map { "`\($0)`" }.joined(separator: " · ") + "</sub>\n\n" }
                s += m.text.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            default:
                s += "\n> ⚠️ " + m.text + "\n"
            }
        }
        return s
    }

    public static func fileName(_ c: ChatRecord) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")
        var t = (c.title.isEmpty ? "Chat" : c.title).components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        if t.hasSuffix("…") { t = String(t.dropLast()) }
        return "Chat — " + String(t.prefix(60)).trimmingCharacters(in: .whitespaces) + ".md"
    }
}

// MARK: - Models

public enum ModelName {
    /// Aliases Claude Code understands, in menu order ("" = the user's Claude Code default).
    public static let aliases: [(alias: String, label: String)] = [("", "Default"), ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku")]

    /// "claude-opus-5-5" → "Opus 5.5", "claude-sonnet-4-5-20250929" → "Sonnet 4.5".
    public static func pretty(_ id: String) -> String {
        var parts = id.lowercased().split(separator: "-").map(String.init)
        if parts.first == "claude" { parts.removeFirst() }
        guard let i = parts.firstIndex(where: { Int($0) == nil && !$0.isEmpty }) else { return id }
        let family = parts[i].prefix(1).uppercased() + parts[i].dropFirst()
        let nums = parts[(i + 1)...].filter { Int($0) != nil && $0.count <= 2 }
        return nums.isEmpty ? family : family + " " + nums.joined(separator: ".")
    }
}

/// The result of checking one model alias with a tiny prompt.
public struct ModelStatus: Codable, Equatable {
    public var id: String          // the real model id, e.g. claude-opus-5-5
    public var ok: Bool
    public var error: String?
    public var checked: Date
    public init(id: String, ok: Bool, error: String? = nil, checked: Date = Date()) { self.id = id; self.ok = ok; self.error = error; self.checked = checked }
}

// MARK: - Prompts

public enum AgentPrompt {
    /// "Do it on this page": turn a short instruction into a task the agent carries out in the tab.
    public static func act(_ text: String, tab: String, hands: Bool = false) -> String {
        let mouse = !hands ? "" : """

        Mouse & keyboard mode is on: click / type / press_key use real mouse and key events. For things page_snapshot has no ref for, \
        or when a click or typing has no effect (games, image grids, canvas, maps, rich editors, iframes), take a screenshot (grid: true) \
        and use mouse_click / mouse_drag / mouse_scroll at its x,y, and keyboard_type for keys. Check with another screenshot.
        Small pictures: zoom in with screenshot region: [x, y, w, h] (or ref) before deciding. If there is a countdown, be quick: look once, \
        then click all the spots in one mouse_click points: [[x, y], …] call and submit right away. Buttons that only work while held \
        (e.g. "show answer"): mouse_click hold_ms, which returns what the page showed while held. After each round, read the result \
        and learn from it before the next one.

        """
        return """
        <task mode="browser">
        Do this in the browser, using tab \(tab) (the page I'm on) — don't answer from memory. \
        Use the site itself: its search box, filters, menus and links (page_snapshot → click / type → page_read). \
        Open new tabs only if this site can't do it. When you have the answer, stop and report it concisely, \
        with links to what you found and a table if there are several items.
        \(mouse)
        \(text)
        </task>
        """
    }

    /// The key site notes are saved under: "www.Example.com" → "example.com".
    public static func siteKey(_ host: String) -> String {
        let h = host.lowercased().trimmingCharacters(in: .whitespaces)
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    /// The user's own instructions, added to the agent's system prompt.
    public static func userRules(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        return "\n\nThe user's own instructions — follow them unless they ask for something unsafe:\n<user_instructions>\n\(String(t.prefix(8000)))\n</user_instructions>"
    }

    /// The user's notes for the site of the current tab, sent with each message there.
    public static func siteNotes(_ notes: [String: String], host: String) -> String {
        let k = siteKey(host)
        guard !k.isEmpty, let t = notes[k]?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return "" }
        return "<site_notes host=\"\(k)\" hint=\"The user wrote these notes for this site: its rules, tricks and what worked before. Use them.\">\n\(String(t.prefix(8000)))\n</site_notes>"
    }

    /// Elements the user pointed at with the picker.
    public static func picked(_ els: [[String: Any]]) -> String {
        guard !els.isEmpty else { return "" }
        let lines = els.map { e -> String in
            var s = "<element"
            for k in ["ref", "role", "selector"] { if let v = e[k] as? String, !v.isEmpty { s += " \(k)=\"\(v.replacingOccurrences(of: "\"", with: "'"))\"" } }
            s += ">"
            if let t = e["text"] as? String, !t.isEmpty { s += t }
            if let h = e["html"] as? String, !h.isEmpty { s += "\n  " + h }
            return s + "</element>"
        }
        return "<pointed hint=\"The user pointed at these elements on the page. Their ref works with click / type until the page changes; selector works in scripts.\">\n" + lines.joined(separator: "\n") + "\n</pointed>"
    }
}

// MARK: - Automation scripts

/// A small script the agent wrote for a site, which the user turns on and Tern runs on a schedule or on each page load.
public struct UserScript: Codable, Equatable {
    public var id: String
    public var name: String
    public var about: String
    public var match: String           // host, "*.example.com", or "*" for every site
    public var trigger: String         // interval | load | manual
    public var everyMinutes: Double
    public var code: String
    public var enabled: Bool
    public var created: Date
    public var lastRun: Date?
    public var lastResult: String?
    public var runs: Int

    public init(id: String = "s" + String(UUID().uuidString.prefix(8)).lowercased(), name: String, about: String = "", match: String, trigger: String, everyMinutes: Double = 15, code: String, now: Date = Date()) {
        self.id = id; self.name = name; self.about = about; self.match = UserScript.normalize(match)
        self.trigger = ["interval", "load", "manual"].contains(trigger) ? trigger : "manual"
        self.everyMinutes = max(1, everyMinutes); self.code = code; enabled = false; created = now; runs = 0
    }

    /// "https://www.Example.com/x" → "example.com"; keeps "*." and "*".
    public static func normalize(_ m: String) -> String {
        var s = m.trimmingCharacters(in: .whitespaces).lowercased()
        if s.isEmpty { return "*" }
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        if let i = s.firstIndex(where: { $0 == "/" || $0 == ":" }) { s = String(s[..<i]) }
        if s.hasPrefix("www.") { s = String(s.dropFirst(4)) }
        return s
    }

    public func matches(host: String) -> Bool {
        let h = host.lowercased().hasPrefix("www.") ? String(host.lowercased().dropFirst(4)) : host.lowercased()
        if h.isEmpty { return false }
        if match == "*" { return true }
        if match.hasPrefix("*.") { let base = String(match.dropFirst(2)); return h == base || h.hasSuffix("." + base) }
        return h == match || h.hasSuffix("." + match)
    }

    public func isDue(now: Date) -> Bool {
        guard enabled, trigger == "interval" else { return false }
        guard let l = lastRun else { return true }
        return now.timeIntervalSince(l) >= everyMinutes * 60 - 5
    }

    public var schedule: String {
        switch trigger {
        case "interval": return everyMinutes == 1 ? "every minute" : "every \(Int(everyMinutes)) min"
        case "load": return "on each page load"
        default: return "when you run it"
        }
    }
}


// MARK: - Agent tools, folders, MCP servers and slash commands

public enum AgentTools {
    /// "/compact", "/context", "/usage", "/mcp"… go to Claude Code as they are (no page, notes or wrapper in front).
    public static func isSlashCommand(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("/"), t.count > 1 else { return false }
        let word = t.dropFirst().prefix { !$0.isWhitespace }
        return !word.isEmpty && !word.contains("/") && word.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == ":" }
    }

    /// Folders named in a message (absolute or ~/ paths, quoted or not). A file's folder counts too.
    /// `kind` says what is on disk: "dir", "file" or nil. "/" and the home folder itself are ignored.
    public static func folders(in text: String, home: String, kind: (String) -> String?) -> [String] {
        var out: [String] = []
        let pattern = #"(?:"([~/][^"\n]+)"|'([~/][^'\n]+)'|`([~/][^`\n]+)`|(?:^|[\s(\[])((?:~|/)[^\s"'`<>()\[\]]+))"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]) else { return [] }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let r = (1...4).map({ m.range(at: $0) }).first(where: { $0.location != NSNotFound }) else { continue }
            var p = ns.substring(with: r).trimmingCharacters(in: .whitespaces)
            while let c = p.last, ".,;:!?".contains(c) { p.removeLast() }
            if p.hasPrefix("~") { p = home + p.dropFirst() }
            guard p.hasPrefix("/") else { continue }
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            var dir: String
            switch kind(p) {
            case "dir": dir = p
            case "file": dir = (p as NSString).deletingLastPathComponent
            default: continue
            }
            if dir == "/" || dir == home || dir.isEmpty { continue }
            if !out.contains(dir) { out.append(dir) }
        }
        return out
    }

    /// A Claude Code permission rule that lets Read open one file (`//` marks an absolute path).
    public static func readRule(_ file: String) -> String { "Read(/" + file + ")" }

    /// Claude Code's built-in tools for the agent: none, or read / edit / terminal on the folders it was given.
    /// `sharedFiles` are single files the user shared: readable on their own, without opening the folder around them.
    public static func cliArgs(files: String, folders: [String], sharedFiles: [String] = [], allow: [String] = []) -> [String] {
        var tools: [String] = [], allowed = allow
        let mode = folders.isEmpty && sharedFiles.isEmpty && files == "off" ? "off" : (files == "off" ? "read" : files)
        switch mode {
        case "read": tools = ["Read", "Glob", "Grep"]
        case "write": tools = ["Read", "Glob", "Grep", "Edit", "Write"]
        case "full": tools = ["Read", "Glob", "Grep", "Edit", "Write", "Bash"]; allowed.append("Bash")
        default: break
        }
        var a = ["--tools", tools.joined(separator: ",")]
        for f in folders { a += ["--add-dir", f] }
        allowed += sharedFiles.map(readRule)
        if !allowed.isEmpty { a += ["--allowedTools", allowed.joined(separator: ",")] }
        if mode == "write" || mode == "full" { a += ["--permission-mode", "acceptEdits"] }
        return a
    }

    /// The user-scope MCP servers in Claude Code's ~/.claude.json (what `claude mcp add --scope user` writes),
    /// plus the ones for the folders given (local / project scope).
    public static func claudeServers(_ json: Data, folders: [String] = []) -> [String: [String: Any]] {
        guard let j = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return [:] }
        var out = (j["mcpServers"] as? [String: [String: Any]]) ?? [:]
        let projects = j["projects"] as? [String: [String: Any]] ?? [:]
        for f in folders { for (k, v) in (projects[f]?["mcpServers"] as? [String: [String: Any]]) ?? [:] where out[k] == nil { out[k] = v } }
        return out
    }

    /// Server names safe as MCP tool prefixes (mcp__<name>__tool).
    public static func safeName(_ n: String) -> String { String(n.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" ? $0 : "_" }) }

    /// "32k / 1M" style token counts.
    public static func short(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: n % 1_000_000 == 0 ? "%.0fM" : "%.1fM", Double(n) / 1e6)
            : n >= 1000 ? String(format: n >= 100_000 ? "%.0fk" : "%.1fk", Double(n) / 1000) : "\(n)"
    }

    /// A shell line that continues a chat's Claude Code session in Terminal.
    public static func resumeCommand(dir: String, session: String, mcpConfig: String?, folders: [String], sharedFiles: [String] = []) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var c = "cd \(q(dir)) && claude --resume \(q(session))"
        if let m = mcpConfig { c += " --mcp-config \(q(m))" }
        for f in folders { c += " --add-dir \(q(f))" }
        if !sharedFiles.isEmpty { c += " --allowedTools " + sharedFiles.map { q(readRule($0)) }.joined(separator: " ") }
        return c
    }
}

/// Turns typed in Terminal (after "Continue in Terminal") read back from the Claude Code transcript,
/// so the panel shows the whole chat. Turns from the panel itself (entrypoint "tern") are skipped.
public enum TerminalTurns {
    /// Where Claude Code keeps the transcript of `session` started in `dir`.
    public static func transcript(home: String, dir: String, session: String) -> String {
        let enc = String(dir.map { $0.isLetter || $0.isNumber ? $0 : "-" })
        return home + "/.claude/projects/" + enc + "/" + session + ".jsonl"
    }

    /// New turns after the line `mark` (all lines when nil or not found), and the new mark.
    public static func parse(_ jsonl: String, after mark: String?) -> (messages: [ChatMessage], mark: String?) {
        var lines: [[String: Any]] = []
        for l in jsonl.split(separator: "\n") {
            if let j = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any], j["uuid"] is String { lines.append(j) }
        }
        if let m = mark, let i = lines.lastIndex(where: { $0["uuid"] as? String == m }) { lines = Array(lines[(i + 1)...]) }
        var out: [ChatMessage] = []
        var last = mark
        for j in lines {
            last = j["uuid"] as? String ?? last
            let type = j["type"] as? String ?? ""
            guard type == "user" || type == "assistant", (j["entrypoint"] as? String) != "tern",
                  (j["isMeta"] as? Bool) != true, (j["isSidechain"] as? Bool) != true,
                  let msg = j["message"] as? [String: Any] else { continue }
            if type == "user" {
                var text = ""
                if let s = msg["content"] as? String { text = s }
                else if let bs = msg["content"] as? [[String: Any]] {
                    if bs.contains(where: { $0["type"] as? String == "tool_result" }) { continue }
                    text = bs.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
                }
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty || text.hasPrefix("<command-") || text.hasPrefix("<local-command") || text.hasPrefix("[Request interrupted") { continue }
                out.append(ChatMessage(role: "user", text: text))
            } else {
                guard (msg["model"] as? String) != "<synthetic>", let bs = msg["content"] as? [[String: Any]] else { continue }
                if out.last?.role != "assistant" { var a = ChatMessage(role: "assistant", text: ""); a.model = msg["model"] as? String; out.append(a) }
                for b in bs {
                    switch b["type"] as? String ?? "" {
                    case "text":
                        let t = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !t.isEmpty { out[out.count - 1].text += (out[out.count - 1].text.isEmpty ? "" : "\n\n") + t }
                    case "tool_use":
                        out[out.count - 1].tools.append((b["name"] as? String ?? "").replacingOccurrences(of: "mcp__tern__", with: ""))
                    default: break
                    }
                }
            }
        }
        return (out.filter { $0.role == "user" || !$0.text.isEmpty || !$0.tools.isEmpty }, last)
    }
}
