import AppKit

/// MCP servers the agent panel can use besides Tern's own tools: the ones set up in Claude Code (~/.claude.json,
/// when "Use my Claude Code MCP servers" is on) and Tern's own list in <profile>/agent/servers.json
/// (same format as Claude Code / Claude Desktop: {"mcpServers": {"name": {"command": …} or {"type": "http", "url": …}}}).
enum AgentServers {
    struct Entry { let name: String; let config: [String: Any]; let source: String; var on: Bool
        var kind: String { (config["type"] as? String) ?? (config["command"] != nil ? "stdio" : "?") }
    }

    static var file: URL { Store.shared.dir.appendingPathComponent("agent/servers.json") }
    static var claudeJSON: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude.json") }

    static func own() -> [String: [String: Any]] {
        guard let d = try? Data(contentsOf: file), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return (j["mcpServers"] as? [String: [String: Any]]) ?? [:]
    }

    static func all(folders: [String] = []) -> [Entry] {
        let off = Set(Store.shared.settings.agentMCPOff)
        var out: [Entry] = []
        for (k, v) in own().sorted(by: { $0.key < $1.key }) { out.append(Entry(name: AgentTools.safeName(k), config: v, source: "Tern", on: !off.contains(AgentTools.safeName(k)))) }
        if Store.shared.settings.agentClaudeMCP, let d = try? Data(contentsOf: claudeJSON) {
            for (k, v) in AgentTools.claudeServers(d, folders: folders).sorted(by: { $0.key < $1.key }) where !out.contains(where: { $0.name == AgentTools.safeName(k) }) {
                out.append(Entry(name: AgentTools.safeName(k), config: v, source: "Claude Code", on: !off.contains(AgentTools.safeName(k))))
            }
        }
        return out.filter { $0.name != "tern" }
    }

    static func enabled(folders: [String]) -> [(String, [String: Any])] { all(folders: folders).filter { $0.on }.map { ($0.name, $0.config) } }

    static func save(_ servers: [String: [String: Any]]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let d = try? JSONSerialization.data(withJSONObject: ["mcpServers": servers], options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: file, options: .atomic) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Opens servers.json in the default text editor (made with an example first).
    static func edit() {
        if !FileManager.default.fileExists(atPath: file.path) {
            save([:])
            let example = """
            {
              "mcpServers": {
              }
            }

            """
            try? example.write(to: file, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }

    /// Adds Pelican's MCP server (port and token from Pelican's settings). Returns a message for the user.
    static func addPelican() -> String {
        let cfg = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Pelican/config.json")
        guard let d = try? Data(contentsOf: cfg), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let m = j["mcp"] as? [String: Any] else {
            return "Pelican isn't set up on this Mac (no Pelican settings found)."
        }
        let port = (m["port"] as? Int) ?? 7429
        var conf: [String: Any] = ["type": "http", "url": "http://127.0.0.1:\(port)/mcp"]
        if let t = m["token"] as? String, !t.isEmpty { conf["headers"] = ["Authorization": "Bearer \(t)"] }
        var s = own(); s["pelican"] = conf; save(s)
        var off = Store.shared.settings.agentMCPOff; off.removeAll { $0 == "pelican" }; Store.shared.settings.agentMCPOff = off
        return (m["enabled"] as? Bool) == true ? "Added Pelican. The agent sees only the databases you allow in Pelican → AI access (⇧⌘M)."
            : "Added Pelican. Turn on its MCP server in Pelican → AI access (⇧⌘M) and choose what the AI may see."
    }
}
