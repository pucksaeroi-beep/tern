import Foundation
import CryptoKit

// MARK: - Settings

public struct MCPSettings: Codable, Equatable {
    public var enabled = false
    public var port = 7434
    public var token = MCPSettings.newToken()
    public var access = "control"       // off | read | control
    public var allowScript = false      // run_js tool
    public var confirmActions = false   // ask before every click / type / navigate

    public init() {}
    public static func newToken() -> String {
        var b = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, b.count, &b)
        return b.map { String(format: "%02x", $0) }.joined()
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        port = (try? c.decode(Int.self, forKey: .port)) ?? 7434
        token = (try? c.decode(String.self, forKey: .token)) ?? MCPSettings.newToken()
        access = (try? c.decode(String.self, forKey: .access)) ?? "control"
        allowScript = (try? c.decode(Bool.self, forKey: .allowScript)) ?? false
        confirmActions = (try? c.decode(Bool.self, forKey: .confirmActions)) ?? false
    }
}

public struct Settings: Codable, Equatable {
    public var searchEngine = "google"
    public var searchSuggestions = true
    public var restoreSession = true
    public var autoCloseHours = 8.0      // close tabs not looked at for this long (0 = never)
    public var sleepMinutes = 30.0       // unload background tabs to free memory (0 = never)
    public var savePasswords = true
    public var autofill = true
    public var showFavoritesBar = true
    public var sidebarCollapsed = false
    public var sidebarHoverExpand = true // a collapsed tab strip opens over the page while the pointer is on it
    public var sidebarWidth = 240.0
    public var theme = "system"          // system | light | dark
    public var downloadsDir = "~/Downloads"
    public var recordingsDir = "~/Movies/Tern"
    public var recordFps = 30
    public var recordShowClicks = true
    public var recordMic = false
    public var agentModel = ""           // "" = Claude Code default
    public var agentAttachPage = true
    public var agentCanAct = true        // the agent may click / type on pages
    public var realInput = false         // "Mouse & keyboard" mode: AI tools send real mouse / key events and can click at screenshot positions
    public var agentWidth = 400.0        // the agent panel is dragged wider or narrower by its left edge
    public var agentModels: [String: ModelStatus] = [:]   // alias → last check / real model id
    public var agentInstructions = ""    // the user's own rules for the agent, on every site
    public var siteInstructions: [String: String] = [:]   // host (no www.) → the user's notes for that site
    public var mcp = MCPSettings()
    public var agentFiles = "off"        // off | read | write | full — Claude Code's own file / terminal tools for the agent
    public var agentClaudeMCP = false    // also give the agent the MCP servers set up in Claude Code (~/.claude.json)
    public var agentMCPOff: [String] = []  // server names switched off
    public var blockAds = true           // ads and trackers from other companies
    public var blockOff: [String] = []   // sites (no www.) where nothing is blocked

    public init() {}
    public init(from d: Decoder) throws {
        self.init()
        let c = try d.container(keyedBy: CodingKeys.self)
        func g<T: Decodable>(_ k: CodingKeys, _ v: inout T) { if let x = try? c.decode(T.self, forKey: k) { v = x } }
        g(.searchEngine, &searchEngine); g(.searchSuggestions, &searchSuggestions); g(.restoreSession, &restoreSession)
        g(.autoCloseHours, &autoCloseHours); g(.sleepMinutes, &sleepMinutes); g(.savePasswords, &savePasswords)
        g(.autofill, &autofill); g(.showFavoritesBar, &showFavoritesBar); g(.sidebarCollapsed, &sidebarCollapsed)
        g(.sidebarHoverExpand, &sidebarHoverExpand)
        g(.sidebarWidth, &sidebarWidth); g(.theme, &theme); g(.downloadsDir, &downloadsDir); g(.recordingsDir, &recordingsDir)
        g(.recordFps, &recordFps); g(.recordShowClicks, &recordShowClicks); g(.recordMic, &recordMic)
        g(.agentModel, &agentModel); g(.agentAttachPage, &agentAttachPage); g(.agentCanAct, &agentCanAct); g(.mcp, &mcp)
        g(.agentWidth, &agentWidth); g(.agentModels, &agentModels); g(.realInput, &realInput)
        g(.agentInstructions, &agentInstructions); g(.siteInstructions, &siteInstructions)
        g(.agentFiles, &agentFiles); g(.agentClaudeMCP, &agentClaudeMCP); g(.agentMCPOff, &agentMCPOff)
        g(.blockAds, &blockAds); g(.blockOff, &blockOff)
    }
}

// MARK: - Tabs

public struct TabActivity {
    public var lastViewed: Date
    public var selected: Bool
    public var pinned: Bool
    public var loaded: Bool
    public var busy: Bool          // playing media or being recorded
    public init(lastViewed: Date, selected: Bool, pinned: Bool, loaded: Bool, busy: Bool) {
        self.lastViewed = lastViewed; self.selected = selected; self.pinned = pinned; self.loaded = loaded; self.busy = busy
    }
}

public enum TabAction: Equatable { case keep, sleep, close }

/// What to do with a background tab: unload it (sleep) to save memory, or close it after hours unseen.
public enum TabPolicy {
    public static func decide(_ t: TabActivity, now: Date, sleepAfter: TimeInterval, closeAfter: TimeInterval) -> TabAction {
        if t.selected || t.busy { return .keep }
        let idle = now.timeIntervalSince(t.lastViewed)
        if closeAfter > 0, !t.pinned, idle >= closeAfter { return .close }
        if sleepAfter > 0, t.loaded, idle >= sleepAfter { return .sleep }
        return .keep
    }
}

public struct SavedTab: Codable, Equatable {
    public var url: String
    public var title: String
    public var pinned: Bool
    public var lastViewed: Date
    public init(url: String, title: String, pinned: Bool, lastViewed: Date) { self.url = url; self.title = title; self.pinned = pinned; self.lastViewed = lastViewed }
}

/// Two tabs shown side by side, by their place in SavedWindow.tabs.
public struct SavedSplit: Codable, Equatable {
    public var left: Int, right: Int, ratio: Double
    public init(left: Int, right: Int, ratio: Double) { self.left = left; self.right = right; self.ratio = ratio }
}

public struct SavedWindow: Codable, Equatable {
    public var tabs: [SavedTab]
    public var selected: Int
    public var frame: String?
    public var splits: [SavedSplit]?
    public init(tabs: [SavedTab], selected: Int, frame: String?, splits: [SavedSplit]? = nil) { self.tabs = tabs; self.selected = selected; self.frame = frame; self.splits = splits }
}

// MARK: - Favorites

public struct Favorite: Codable, Equatable {
    public var id: String
    public var title: String
    public var url: String?
    public var children: [Favorite]?
    public var isFolder: Bool { children != nil }

    public init(id: String = UUID().uuidString, title: String, url: String? = nil, children: [Favorite]? = nil) {
        self.id = id; self.title = title; self.url = url; self.children = children
    }
}

public enum Favorites {
    /// Reads Microsoft Edge / Chrome `Bookmarks` JSON: the favorites bar items, then "Other favorites" as a folder.
    public static func importChromium(_ data: Data) -> [Favorite] {
        guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let roots = j["roots"] as? [String: Any] else { return [] }
        func conv(_ n: [String: Any]) -> Favorite? {
            let name = n["name"] as? String ?? ""
            if (n["type"] as? String) == "url", let u = n["url"] as? String { return Favorite(title: name, url: u) }
            if let kids = n["children"] as? [[String: Any]] { return Favorite(title: name, children: kids.compactMap(conv)) }
            return nil
        }
        var out: [Favorite] = []
        if let bar = roots["bookmark_bar"] as? [String: Any], let kids = bar["children"] as? [[String: Any]] { out += kids.compactMap(conv) }
        for key in ["other", "synced"] {
            if let o = roots[key] as? [String: Any], let kids = o["children"] as? [[String: Any]], !kids.isEmpty {
                out.append(Favorite(title: (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (key == "other" ? "Other favorites" : "Mobile favorites"), children: kids.compactMap(conv)))
            }
        }
        return out
    }

    public static func flatten(_ list: [Favorite]) -> [Favorite] {
        list.flatMap { $0.isFolder ? flatten($0.children ?? []) : [$0] }
    }

    @discardableResult
    public static func remove(_ id: String, from list: inout [Favorite]) -> Favorite? {
        if let i = list.firstIndex(where: { $0.id == id }) { return list.remove(at: i) }
        for i in list.indices where list[i].children != nil {
            if let r = remove(id, from: &list[i].children!) { return r }
        }
        return nil
    }

    public static func update(_ id: String, in list: inout [Favorite], _ f: (inout Favorite) -> Void) {
        for i in list.indices {
            if list[i].id == id { f(&list[i]); return }
            if list[i].children != nil { update(id, in: &list[i].children!, f) }
        }
    }

    public static func find(url: String, in list: [Favorite]) -> Favorite? {
        flatten(list).first { $0.url == url }
    }

    public static func node(_ id: String, in list: [Favorite]) -> Favorite? {
        for f in list { if f.id == id { return f }; if let c = f.children, let r = node(id, in: c) { return r } }
        return nil
    }

    /// Every folder, depth-first, for folder pickers (depth 0 = on the favorites bar).
    public static func folders(_ list: [Favorite], depth: Int = 0) -> [(id: String, title: String, depth: Int)] {
        list.flatMap { f -> [(id: String, title: String, depth: Int)] in
            guard let c = f.children else { return [] }
            return [(f.id, f.title, depth)] + folders(c, depth: depth + 1)
        }
    }

    /// The folder holding `id` (nil = the favorites bar itself) and its index there; nil if `id` isn't found.
    public static func location(of id: String, in list: [Favorite], parent: String? = nil) -> (parent: String?, index: Int)? {
        if let i = list.firstIndex(where: { $0.id == id }) { return (parent, i) }
        for f in list { if let c = f.children, let r = location(of: id, in: c, parent: f.id) { return r } }
        return nil
    }

    /// Puts `f` into folder `parent` (nil = the bar) at `index` (nil or past the end = last). False if the folder doesn't exist.
    @discardableResult
    public static func insert(_ f: Favorite, into parent: String?, at index: Int? = nil, in list: inout [Favorite]) -> Bool {
        guard let p = parent else { list.insert(f, at: min(max(index ?? list.count, 0), list.count)); return true }
        for i in list.indices where list[i].children != nil {
            if list[i].id == p { let n = list[i].children!.count; list[i].children!.insert(f, at: min(max(index ?? n, 0), n)); return true }
            if insert(f, into: p, at: index, in: &list[i].children!) { return true }
        }
        return false
    }

    /// Moves `id` into folder `parent` (nil = the bar) so it lands before what is at `index` now (nil = last),
    /// the way a drop line between two items reads. Refuses to put a folder inside itself.
    @discardableResult
    public static func move(_ id: String, to parent: String?, at index: Int? = nil, in list: inout [Favorite]) -> Bool {
        guard let from = location(of: id, in: list), let item = node(id, in: list) else { return false }
        if let p = parent {
            if p == id || node(p, in: item.children ?? []) != nil { return false }
            if node(p, in: list)?.isFolder != true { return false }
        }
        var idx = index
        if from.parent == parent, let i = idx, from.index < i { idx = i - 1 }
        var copy = list
        remove(id, from: &copy)
        guard insert(item, into: parent, at: idx, in: &copy) else { return false }
        if copy != list { list = copy }
        return true
    }
}

// MARK: - Vault (passwords + authenticator)

public struct Login: Codable, Equatable {
    public var id: String
    public var host: String
    public var username: String
    public var password: String
    public var created: Date
    public var updated: Date
    public init(id: String = UUID().uuidString, host: String, username: String, password: String, created: Date = Date(), updated: Date = Date()) {
        self.id = id; self.host = HostMatch.normalize(host); self.username = username; self.password = password; self.created = created; self.updated = updated
    }
}

public struct VaultData: Codable, Equatable {
    public var logins: [Login] = []
    public var never: [String] = []      // hosts where the user said "never save"
    public var otps: [OTPEntry] = []
    public init() {}

    public func logins(for host: String) -> [Login] { logins.filter { HostMatch.matches(page: host, saved: $0.host) } }

    public enum SaveDecision: Equatable { case new, update(String), same, never }
    public func decide(host: String, username: String, password: String) -> SaveDecision {
        let h = HostMatch.normalize(host)
        if never.contains(h) { return .never }
        if let l = logins.first(where: { HostMatch.normalize($0.host) == h && $0.username == username }) {
            return l.password == password ? .same : .update(l.id)
        }
        return .new
    }

    public mutating func save(host: String, username: String, password: String, now: Date = Date()) {
        switch decide(host: host, username: username, password: password) {
        case .update(let id):
            if let i = logins.firstIndex(where: { $0.id == id }) { logins[i].password = password; logins[i].updated = now }
        case .new: logins.append(Login(host: host, username: username, password: password, created: now, updated: now))
        default: break
        }
    }

    /// Imports a password CSV from Edge, Chrome, Firefox or Safari. Safari's OTPAuth column fills the authenticator.
    public mutating func importCSV(_ text: String) -> (logins: Int, otps: Int) {
        let rows = CSV.parse(text)
        guard let head = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return (0, 0) }
        func col(_ names: [String]) -> Int? { head.firstIndex { names.contains($0) } }
        guard let cu = col(["url", "origin", "website", "login_uri"]), let cp = col(["password", "login_password"]) else { return (0, 0) }
        let cn = col(["username", "login", "user", "login_username", "email"])
        let co = col(["otpauth", "otp", "login_totp"])
        var nl = 0, no = 0
        for r in rows.dropFirst() where r.count > max(cu, cp) {
            let host = HostMatch.normalize(r[cu]), pw = r[cp]
            if host.isEmpty || pw.isEmpty { continue }
            let user = cn.flatMap { $0 < r.count ? r[$0] : nil } ?? ""
            if decide(host: host, username: user, password: pw) != .same { save(host: host, username: user, password: pw); nl += 1 }
            if let co = co, co < r.count, let e = OTPEntry.parse(uri: r[co]), !otps.contains(where: { $0.secret == e.secret }) { otps.append(e); no += 1 }
        }
        return (nl, no)
    }

    public func exportCSV() -> String {
        var s = "name,url,username,password\n"
        for l in logins { s += [l.host, "https://" + l.host + "/", l.username, l.password].map(CSV.quote).joined(separator: ",") + "\n" }
        return s
    }
}

public enum VaultCrypto {
    static let magic = Data("TERNV1".utf8)
    public static func seal(_ v: VaultData, key: Data) throws -> Data {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .secondsSince1970
        let box = try AES.GCM.seal(try enc.encode(v), using: SymmetricKey(data: key))
        return magic + box.combined!
    }
    public static func open(_ d: Data, key: Data) throws -> VaultData {
        guard d.starts(with: magic) else { throw NSError(domain: "Tern", code: 1, userInfo: [NSLocalizedDescriptionKey: "Not a Tern vault"]) }
        let box = try AES.GCM.SealedBox(combined: d.dropFirst(magic.count))
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try dec.decode(VaultData.self, from: try AES.GCM.open(box, using: SymmetricKey(data: key)))
    }
    public static func newKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
}

// MARK: - CSV

public enum CSV {
    public static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", inQ = false
        var it = Array(text.unicodeScalars).makeIterator()
        var pending: Unicode.Scalar? = nil
        func next() -> Unicode.Scalar? { if let p = pending { pending = nil; return p }; return it.next() }
        while let c = next() {
            if inQ {
                if c == "\"" {
                    if let n = next() { if n == "\"" { field.unicodeScalars.append("\"") } else { inQ = false; pending = n } } else { inQ = false }
                } else { field.unicodeScalars.append(c) }
            } else if c == "\"" { inQ = true }
            else if c == "," { row.append(field); field = "" }
            else if c == "\n" || c == "\r" {
                if c == "\r", let n = next(), n != "\n" { pending = n }
                row.append(field); field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            } else { field.unicodeScalars.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        if let f = rows.first?.first, f.hasPrefix("\u{FEFF}") { rows[0][0] = String(f.dropFirst()) }
        return rows
    }
    public static func quote(_ s: String) -> String {
        s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }
}
