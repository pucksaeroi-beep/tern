import Foundation
import Network

// MARK: - Tool catalog

public enum ToolLevel: Int { case read = 0, control = 1, script = 2, input = 3 }   // input = "Mouse & keyboard" mode tools

public struct ToolSpec {
    public let name: String
    public let level: ToolLevel
    public let description: String
    public let properties: [String: Any]
    public let required: [String]
    public var schema: [String: Any] { ["type": "object", "properties": properties, "required": required, "additionalProperties": false] }
}

public struct MCPPolicy: Equatable {
    public var access: String      // off | read | control
    public var allowScript: Bool
    public var confirm: Bool
    public var client: String      // shown in the activity log ("Claude Code", "Agent")
    public var realInput: Bool     // "Mouse & keyboard" mode is on
    public init(access: String, allowScript: Bool, confirm: Bool, client: String, realInput: Bool = false) {
        self.access = access; self.allowScript = allowScript; self.confirm = confirm; self.client = client; self.realInput = realInput
    }

    public func allows(_ l: ToolLevel) -> Bool {
        switch l {
        case .read: return access == "read" || access == "control"
        case .control: return access == "control"
        case .script: return access == "control" && allowScript
        case .input: return access == "control" && realInput
        }
    }
}

public enum TernTools {
    static let tab: [String: Any] = ["type": "string", "description": "Tab id like t3 (from tabs_list). Default: the active tab."]
    static let ref: [String: Any] = ["type": "string", "description": "Element ref like e12 from page_snapshot or page_find"]
    static func str(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    static func int(_ d: String) -> [String: Any] { ["type": "integer", "description": d] }
    static func bool(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    static let px: [String: Any] = ["type": "number", "description": "Pixels in the latest screenshot of this tab (from its top-left corner)"]
    static let mods: [String: Any] = ["type": "array", "items": ["type": "string", "enum": ["Shift", "Control", "Alt", "Meta"]], "description": "Keys held down (Meta = ⌘)"]

    public static let all: [ToolSpec] = [
        ToolSpec(name: "tabs_list", level: .read, description: "List open tabs as `id* title — url` (* = active). Private windows are never listed.", properties: [:], required: []),
        ToolSpec(name: "page_read", level: .read, description: "Read a tab as compact Markdown (main article only by default), plus the text inside its frames (embedded Excel / Word documents, apps). Long pages are cut; call again with the returned offset for more.",
                 properties: ["tab": tab, "full": bool("Whole page instead of the main article (default false)"), "offset": int("Start character (default 0)"), "max_chars": int("Default 6000")], required: []),
        ToolSpec(name: "page_snapshot", level: .read, description: "Interactive elements and headings, one per line: `e12 button \"Sign in\"`. Use the e-refs with click / type. Cheaper than a screenshot.",
                 properties: ["tab": tab, "viewport_only": bool("Only what is on screen (default false)"), "max_items": int("Default 120")], required: []),
        ToolSpec(name: "page_find", level: .read, description: "Find text on the page; returns short snippets with the nearest element ref.",
                 properties: ["tab": tab, "text": str("Text to look for (case-insensitive)")], required: ["text"]),
        ToolSpec(name: "screenshot", level: .read, description: "JPEG screenshot of the visible part of a tab (or the full page), scaled down to save tokens. Zoom in with region or ref to see small things (puzzle tiles, small text) sharply. In Mouse & keyboard mode, x,y pixels of the latest visible screenshot (or zoom) are what mouse_click / mouse_drag take.",
                 properties: ["tab": tab, "full_page": bool("Whole scrolling page (default false)"), "max_width": int("Default 1000 px"), "grid": bool("Draw a labelled 100 px grid, to read off x,y for mouse_click"),
                              "region": ["type": "array", "items": ["type": "number"], "description": "Zoom: [x, y, width, height] in pixels of the latest screenshot; captured at full sharpness"],
                              "ref": ["type": "string", "description": "Zoom on one element (ref from page_snapshot)"]], required: []),
        ToolSpec(name: "history_search", level: .read, description: "Search browsing history; returns `title — url` lines.",
                 properties: ["query": str("Words in the title or URL"), "limit": int("Default 20")], required: ["query"]),
        ToolSpec(name: "favorites_list", level: .read, description: "The user's favorites (bookmarks) as an indented list.", properties: [:], required: []),
        ToolSpec(name: "tab_open", level: .control, description: "Open a URL (or search words) in a new tab and wait for it to load. Returns the new tab id.",
                 properties: ["url": str("URL or search text"), "background": bool("Do not switch to it (default false)")], required: ["url"]),
        ToolSpec(name: "tab_select", level: .control, description: "Switch to a tab.", properties: ["tab": tab], required: ["tab"]),
        ToolSpec(name: "tab_close", level: .control, description: "Close a tab.", properties: ["tab": tab], required: ["tab"]),
        ToolSpec(name: "navigate", level: .control, description: "Load a URL in a tab, or go back / forward / reload. Waits for the page to load.",
                 properties: ["tab": tab, "url": str("URL or search text"), "action": ["type": "string", "enum": ["back", "forward", "reload"]]], required: []),
        ToolSpec(name: "click", level: .control, description: "Click an element by ref, or the first link/button whose text matches.",
                 properties: ["tab": tab, "ref": ref, "text": str("Visible text of a link or button")], required: []),
        ToolSpec(name: "type", level: .control, description: "Type into a text field (replaces its value unless append is true).",
                 properties: ["tab": tab, "ref": ref, "text": str("Text to type"), "submit": bool("Press Enter afterwards"), "append": bool("Keep the current value")], required: ["ref", "text"]),
        ToolSpec(name: "select_option", level: .control, description: "Choose an option in a <select> by value or visible label.",
                 properties: ["tab": tab, "ref": ref, "value": str("Option value or label")], required: ["ref", "value"]),
        ToolSpec(name: "press_key", level: .control, description: "Press a key on the focused element or a ref (Enter, Escape, Tab, ArrowDown…). Combos like Shift+Tab or Meta+a work in Mouse & keyboard mode.",
                 properties: ["tab": tab, "key": str("Key name or combo"), "ref": ref], required: ["key"]),
        ToolSpec(name: "scroll", level: .control, description: "Scroll the page: to top / bottom, to an element, or by pixels.",
                 properties: ["tab": tab, "to": str("top, bottom or an element ref"), "dy": int("Pixels to scroll down (negative = up)")], required: []),
        ToolSpec(name: "mouse_click", level: .input, description: "Mouse & keyboard mode: a real mouse click at x,y of the latest screenshot — for things without a ref: images, game tiles, canvas, maps, content inside iframes. Take a screenshot first (grid: true helps). Returns what is under the pointer. points clicks many spots in one call (fast — for timed games); hold_ms presses and holds, and returns a screenshot taken while held (\"show while held\" buttons, long-press).",
                 properties: ["tab": tab, "x": px, "y": px, "clicks": int("2 = double-click (default 1)"), "button": ["type": "string", "enum": ["left", "right"]], "modifiers": mods,
                              "points": ["type": "array", "items": ["type": "array", "items": ["type": "number"]], "description": "Instead of x,y: [[x, y], …] to click one after another in one call"],
                              "hold_ms": int("Press, hold this long, screenshot, then release")], required: []),
        ToolSpec(name: "mouse_move", level: .input, description: "Mouse & keyboard mode: move the pointer to x,y of the latest screenshot (hover menus, tooltips).",
                 properties: ["tab": tab, "x": px, "y": px], required: ["x", "y"]),
        ToolSpec(name: "mouse_drag", level: .input, description: "Mouse & keyboard mode: press at x,y, move to to_x,to_y and release (sliders, drawing, puzzles, map panning, reordering).",
                 properties: ["tab": tab, "x": px, "y": px, "to_x": px, "to_y": px, "steps": int("Moves along the way (default 12)")], required: ["x", "y", "to_x", "to_y"]),
        ToolSpec(name: "mouse_scroll", level: .input, description: "Mouse & keyboard mode: turn the scroll wheel with the pointer at x,y (scrolls the box under the pointer: lists, maps, iframes).",
                 properties: ["tab": tab, "x": px, "y": px, "dy": int("Pixels down (negative = up), default 400"), "dx": int("Pixels right (negative = left)")], required: []),
        ToolSpec(name: "keyboard_type", level: .input, description: "Mouse & keyboard mode: type text with real key presses into whatever has focus (after a mouse_click on a field, a game, an editor). \n presses Enter.",
                 properties: ["tab": tab, "text": str("Text to type")], required: ["text"]),
        ToolSpec(name: "wait_for", level: .control, description: "Wait until everything given is true: text or a CSS selector is visible (or, with gone, no longer visible: spinners, \"Uploading…\"), the address contains url. Keeps waiting across page loads. With only ms, just waits. Better than repeated snapshots.",
                 properties: ["tab": tab, "text": str("Visible text"), "selector": str("CSS selector of a visible element"), "gone": bool("Wait until text / selector is gone instead"), "url": str("Part of the address, e.g. /dashboard"),
                              "ms": int("Longest wait in milliseconds (default 15000, max 45000); alone: how long to wait (default 1000)")], required: []),
        ToolSpec(name: "fill_form", level: .control, description: "Fill many fields in one call: text fields, <select>, checkboxes, radios, switches. Much faster than one type / select_option per field. Checks that each value was taken, and presses submit only when every field worked. Rich-text boxes and code editors: use type.",
                 properties: ["tab": tab, "fields": ["type": "array", "description": "The fields to fill, in order", "items": ["type": "object", "properties": ["ref": ref, "value": str("Text; option label or value; for checkbox / radio / switch: true or false")], "required": ["ref", "value"], "additionalProperties": false] as [String: Any]] as [String: Any],
                              "submit": str("Ref of the button to click afterwards")], required: ["fields"]),
        ToolSpec(name: "export_markdown", level: .control, description: "Save the tab as a .md file in the Downloads folder; returns the file path.",
                 properties: ["tab": tab, "full": bool("Whole page instead of the main article")], required: []),
        ToolSpec(name: "element_info", level: .read, description: "Details of one element ref: a stable CSS selector, tag, attributes and text. Use the selector when writing a script.",
                 properties: ["tab": tab, "ref": ref], required: ["ref"]),
        ToolSpec(name: "page_extract", level: .read, description: "Pull data out of a page as JSON with CSS selectors: lists, search results, prices. With rows, one object per matching element. Far cheaper than page_read for repeated items. Find selectors with element_info.",
                 properties: ["tab": tab, "rows": str("CSS selector of the repeated element, e.g. .product"), "fields": ["type": "object", "additionalProperties": ["type": "string"], "description": "name → CSS selector (inside the row when rows is given). \"a@href\" reads an attribute, \"@href\" one of the row itself, \"\" the row's own text. A name ending in [] collects every match, e.g. {\"title\": \"h3\", \"link\": \"a@href\", \"tags[]\": \".tag\"}"] as [String: Any],
                              "limit": int("Most rows (default 100, max 1000)")], required: ["fields"]),
        ToolSpec(name: "page_requests", level: .read, description: "What the page loaded (scripts, API calls, images) as `type ms size url`, newest last — to find slow requests or the API behind a page. WebKit does not tell whether a request failed. Values in the address are hidden.",
                 properties: ["tab": tab, "filter": str("Only addresses containing this"), "type": ["type": "string", "enum": ["api", "script", "css", "img", "other"]], "limit": int("Default 50")], required: []),
        ToolSpec(name: "script_list", level: .read, description: "The user's automation scripts (id, site, schedule, on/off, last result).", properties: [:], required: []),
        ToolSpec(name: "script_save", level: .control, description: "Save an automation script the user can switch on in Tern's Scripts list (it is saved OFF; the user turns it on). The code is an async function body run in the page's DOM (isolated world) with a helper `tern`: tern.$(css), tern.find(textOrCss), tern.click(textOrCss), tern.type(css, text), tern.waitFor(textOrCss, ms) → element|null, tern.sleep(ms), tern.fillLogin() (fills the password Tern saved for this site — never put passwords in code), tern.log(msg), tern.reload(). `return` a short status string. Give `id` to update an existing script.",
                 properties: ["id": str("Existing script id to replace (from script_list)"), "name": str("Short name, e.g. \"Stay signed in\""), "about": str("One sentence: what it does and why"),
                              "match": str("Site host it runs on, e.g. app.example.com, *.example.com"), "trigger": ["type": "string", "enum": ["interval", "load", "manual"], "description": "interval = every N minutes on open tabs of the site; load = each time a page of the site loads; manual = only when the user clicks Run"],
                              "every_minutes": int("For interval (default 15)"), "code": str("Async function body using `tern` helpers")], required: ["name", "match", "trigger", "code"]),
        ToolSpec(name: "upload_file", level: .control, description: "Put local file(s) into a file-upload field (video/image upload on TikTok, YouTube, Facebook…) without the macOS file dialog. Give the ref of the file input or of the upload button/drop area (page_snapshot), or no ref to use the page's first file input. Only media and document files (video, image, audio, pdf, srt/txt) that are not hidden; the page then sees them as if the user picked them.",
                 properties: ["tab": tab, "ref": ref, "paths": ["type": "array", "items": ["type": "string"], "description": "Absolute paths of the files"]], required: ["paths"]),
        ToolSpec(name: "handle_dialog", level: .control, description: "Answer an alert / confirm / prompt the page opened (tabs_list and other tools say when one is open; the page is paused until it is answered).",
                 properties: ["tab": tab, "accept": bool("OK (true, default) or Cancel (false)"), "text": str("For a prompt: the text to answer with")], required: []),
        ToolSpec(name: "run_js", level: .script, description: "Run JavaScript in the page (isolated world, DOM access) and return the JSON result. Only when the user turned it on.",
                 properties: ["tab": tab, "code": str("Function body; use `return`")], required: ["code"]),
    ]

    /// One line per field for the "Allow?" question, so the user sees what fill_form is about to enter.
    public static func fieldsSummary(_ args: [String: Any]) -> String {
        guard let f = args["fields"] as? [[String: Any]] else { return "" }
        return f.prefix(8).map { "\($0["ref"] ?? "?") = “\("\($0["value"] ?? "")".prefix(60))”" }.joined(separator: "\n") + (f.count > 8 ? "\n… and \(f.count - 8) more" : "")
    }

    public static func spec(_ name: String) -> ToolSpec? { all.first { $0.name == name } }

    /// Files upload_file may hand to a page: media/documents only, never hidden files or folders (keys, configs).
    public static let uploadExtensions: Set<String> = ["mp4", "mov", "m4v", "webm", "jpg", "jpeg", "png", "webp", "gif", "heic", "mp3", "wav", "m4a", "aac", "pdf", "srt", "vtt", "txt"]
    public static func uploadProblem(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return "\(path): give an absolute path" }
        let u = URL(fileURLWithPath: path).standardizedFileURL
        if u.pathComponents.contains(where: { $0.hasPrefix(".") }) { return "\(path): hidden files and folders can't be uploaded" }
        guard uploadExtensions.contains(u.pathExtension.lowercased()) else { return "\(path): only \(uploadExtensions.sorted().joined(separator: ", ")) files" }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir), !dir.boolValue else { return "\(path): no such file" }
        return nil
    }
}

// MARK: - Results

public struct ToolResult {
    public var content: [[String: Any]]
    public var isError: Bool
    public var target: String = ""
    public static func text(_ s: String, target: String = "") -> ToolResult { ToolResult(content: [["type": "text", "text": s]], isError: false, target: target) }
    public static func error(_ s: String) -> ToolResult { ToolResult(content: [["type": "text", "text": s]], isError: true) }
    public static func image(_ base64: String, mime: String, note: String) -> ToolResult {
        ToolResult(content: [["type": "image", "data": base64, "mimeType": mime], ["type": "text", "text": note]], isError: false)
    }
    public var text: String { content.compactMap { $0["text"] as? String }.joined(separator: "\n") }
}

public struct ActivityEntry {
    public var time: Date
    public var client: String
    public var tool: String
    public var target: String
    public var ok: Bool
    public var denied: Bool
    public var error: String
    public var ms: Int
}

public protocol MCPHost: AnyObject {
    var serverVersion: String { get }
    func callTool(_ name: String, args: [String: Any], done: @escaping (ToolResult) -> Void)
    /// done(nil) = allowed; done(reason) = refused, with the reason the AI is told.
    func confirmTool(_ name: String, args: [String: Any], client: String, done: @escaping (String?) -> Void)
    func logActivity(_ e: ActivityEntry)
}

// MARK: - JSON-RPC

public final class MCPDispatcher {
    public weak var host: MCPHost?
    public init(host: MCPHost) { self.host = host }

    static let instructions = """
    Tern is the user's web browser. Cheapest way to work: tabs_list → page_read (Markdown) to read, page_snapshot (e-refs) to act, then click / type with those refs. \
    Several fields: one fill_form. Lists of things: page_extract. Something still loading: wait_for (text, selector, gone, url), not repeated snapshots. \
    Use screenshot only when layout matters. Tab ids look like t3; refs like e12 (refs change after navigation — take a new snapshot). \
    When mouse_click is listed, Mouse & keyboard mode is on: click / type / press_key send real mouse and key events, and for things \
    without a ref (images, canvas, games, iframes) take a screenshot and use mouse_click at its x,y. \
    Small things: zoom with screenshot region / ref. Timers: decide from one look, then send every click in one mouse_click points call. \
    Spreadsheets in the page (Excel for the web, Google Sheets) draw cells on a canvas inside a frame and cut long text: to read a full value, mouse_click the cell, then page_read (it includes text inside frames, such as the formula bar) or screenshot the formula bar; in Mouse & keyboard mode mouse_scroll and press_key (arrows, Tab) work inside the grid, and typing a cell address (C12) in the Name Box jumps there.
    """

    public func handle(_ body: Data, policy: MCPPolicy, reply: @escaping (Int, Data?) -> Void) {
        guard let obj = try? JSONSerialization.jsonObject(with: body), let msg = obj as? [String: Any] else {
            return reply(400, MCPDispatcher.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]))
        }
        let id = msg["id"]
        let method = msg["method"] as? String ?? ""
        let params = msg["params"] as? [String: Any] ?? [:]
        if id == nil { return reply(202, nil) }  // notification
        func ok(_ result: Any) { reply(200, MCPDispatcher.encode(["jsonrpc": "2.0", "id": id!, "result": result])) }
        func fail(_ code: Int, _ m: String) { reply(200, MCPDispatcher.encode(["jsonrpc": "2.0", "id": id!, "error": ["code": code, "message": m]])) }

        switch method {
        case "initialize":
            ok(["protocolVersion": params["protocolVersion"] as? String ?? "2025-06-18", "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "tern", "version": host?.serverVersion ?? "1"], "instructions": MCPDispatcher.instructions])
        case "ping": ok([String: Any]())
        case "tools/list":
            ok(["tools": TernTools.all.filter { policy.allows($0.level) }.map { ["name": $0.name, "description": $0.description, "inputSchema": $0.schema] }])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let args = params["arguments"] as? [String: Any] ?? [:]
            call(name, args, policy) { r in
                var res: [String: Any] = ["content": r.content]
                if r.isError { res["isError"] = true }
                ok(res)
            }
        default: fail(-32601, "Method not found: \(method)")
        }
    }

    func call(_ name: String, _ args: [String: Any], _ policy: MCPPolicy, _ done: @escaping (ToolResult) -> Void) {
        let started = Date()
        let target = (args["url"] as? String) ?? (args["ref"] as? String) ?? (args["tab"] as? String) ?? (args["query"] as? String) ?? ""
        func log(_ r: ToolResult, denied: Bool = false) {
            host?.logActivity(ActivityEntry(time: started, client: policy.client, tool: name, target: r.target.isEmpty ? target : r.target, ok: !r.isError, denied: denied,
                                            error: r.isError ? String(r.text.prefix(200)) : "", ms: Int(Date().timeIntervalSince(started) * 1000)))
            done(r)
        }
        guard let spec = TernTools.spec(name) else { return log(.error("Unknown tool: \(name)")) }
        guard policy.allows(spec.level) else {
            let why = spec.level == .script ? "Running JavaScript is turned off in Tern → Settings → AI." :
                spec.level == .input && policy.access == "control" ? "Mouse & keyboard mode is off. Ask the user to turn it on with the mouse button in Tern's agent panel (or Settings → AI)." : policy.access == "read" ? "Tern gives AI read-only access. Turn on \"Read & control\" in Tern → Settings → AI to let it act." : "AI access is off in Tern."
            return log(.error(why), denied: true)
        }
        for r in spec.required where args[r] == nil { return log(.error("Missing argument: \(r)")) }
        let run: () -> Void = { [weak self] in
            guard let host = self?.host else { return log(.error("Tern is closing")) }
            host.callTool(name, args: args) { r in log(r) }
        }
        if policy.confirm && spec.level != .read, let host = host {
            host.confirmTool(name, args: args, client: policy.client) { no in if let why = no { log(.error(why), denied: true) } else { run() } }
        } else { run() }
    }

    public static func encode(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o, options: [])) ?? Data("{}".utf8) }
}

// MARK: - HTTP

public struct HTTPRequest {
    public var method: String
    public var path: String
    public var headers: [String: String]
    public var body: Data
}

public enum HTTP {
    /// nil = need more bytes. Throws on a malformed or oversized request.
    public static func parse(_ buf: Data, maxBody: Int = 4 << 20) throws -> HTTPRequest? {
        guard let end = buf.range(of: Data("\r\n\r\n".utf8)) else {
            if buf.count > 64 << 10 { throw NSError(domain: "http", code: 431) }
            return nil
        }
        guard let head = String(data: buf[buf.startIndex..<end.lowerBound], encoding: .utf8) else { throw NSError(domain: "http", code: 400) }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2 else { throw NSError(domain: "http", code: 400) }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let c = l.firstIndex(of: ":") { headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces) }
        }
        let len = Int(headers["content-length"] ?? "0") ?? 0
        if len > maxBody { throw NSError(domain: "http", code: 413) }
        let bodyStart = end.upperBound
        if buf.count - (bodyStart - buf.startIndex) < len { return nil }
        return HTTPRequest(method: String(first[0]), path: String(first[1]), headers: headers, body: buf.subdata(in: bodyStart..<(bodyStart + len)))
    }

    public static func response(_ status: Int, _ body: Data?, type: String = "application/json", extra: [String: String] = [:]) -> Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 413: "Payload Too Large", 500: "Internal Server Error"][status] ?? "OK"
        var h = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body?.count ?? 0)\r\nConnection: close\r\n"
        if body != nil { h += "Content-Type: \(type)\r\n" }
        for (k, v) in extra { h += "\(k): \(v)\r\n" }
        return Data((h + "\r\n").utf8) + (body ?? Data())
    }
}

/// A tiny HTTP/1.1 server on 127.0.0.1 that serves MCP (Streamable HTTP, JSON responses) on POST /mcp.
public final class MCPServer {
    public let dispatcher: MCPDispatcher
    /// Bearer token → policy, or nil to refuse.
    public var authorize: (String) -> MCPPolicy?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tern.mcp")
    public private(set) var port: UInt16 = 0
    public var isRunning: Bool { listener != nil }

    public init(dispatcher: MCPDispatcher, authorize: @escaping (String) -> MCPPolicy?) { self.dispatcher = dispatcher; self.authorize = authorize }

    public func start(port: UInt16, ready: @escaping (Error?) -> Void) {
        stop()
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params)
            var reported = false
            l.stateUpdateHandler = { [weak self] st in
                switch st {
                case .ready:
                    self?.port = l.port?.rawValue ?? port
                    if !reported { reported = true; DispatchQueue.main.async { ready(nil) } }
                case .failed(let e):
                    self?.listener = nil
                    if !reported { reported = true; DispatchQueue.main.async { ready(e) } }
                default: break
                }
            }
            l.newConnectionHandler = { [weak self] c in self?.serve(c) }
            listener = l
            l.start(queue: queue)
        } catch { ready(error) }
    }

    public func stop() { listener?.cancel(); listener = nil }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        var buf = Data()
        func send(_ d: Data) { c.send(content: d, completion: .contentProcessed { _ in c.cancel() }) }
        func read() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, err in
                guard let self = self else { return c.cancel() }
                if let d = data { buf.append(d) }
                do {
                    if let req = try HTTP.parse(buf) { self.respond(req, send) }
                    else if done || err != nil { c.cancel() }
                    else { read() }
                } catch let e as NSError { send(HTTP.response(e.code, nil)) }
            }
        }
        read()
    }

    private func respond(_ req: HTTPRequest, _ send: @escaping (Data) -> Void) {
        let host = (req.headers["host"] ?? "").lowercased()
        guard host.hasPrefix("127.0.0.1") || host.hasPrefix("localhost") else { return send(HTTP.response(403, nil)) }
        if let o = req.headers["origin"]?.lowercased(), !(o.hasPrefix("http://127.0.0.1") || o.hasPrefix("http://localhost")) { return send(HTTP.response(403, nil)) }
        let path = req.path.split(separator: "?").first.map(String.init) ?? req.path
        guard path == "/mcp" || path == "/mcp/" else { return send(HTTP.response(404, nil)) }
        guard req.method == "POST" else { return send(HTTP.response(405, nil, extra: ["Allow": "POST"])) }
        let auth = req.headers["authorization"] ?? ""
        let token = auth.lowercased().hasPrefix("bearer ") ? String(auth.dropFirst(7)).trimmingCharacters(in: .whitespaces) : ""
        DispatchQueue.main.async {
            guard !token.isEmpty, let policy = self.authorize(token) else { return send(HTTP.response(401, nil, extra: ["WWW-Authenticate": "Bearer"])) }
            self.dispatcher.handle(req.body, policy: policy) { status, body in send(HTTP.response(status, body)) }
        }
    }
}
