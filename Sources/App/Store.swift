import AppKit
import SQLite3
import Security

extension Notification.Name {
    static let ternSettings = Notification.Name("tern.settings")
    static let ternFavorites = Notification.Name("tern.favorites")
    static let ternVault = Notification.Name("tern.vault")
    static let ternActivity = Notification.Name("tern.activity")
    static let ternDownloads = Notification.Name("tern.downloads")
    static let ternFavicon = Notification.Name("tern.favicon")
}

let appVersion = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"

/// Settings, favorites and the session, as JSON files in ~/Library/Application Support/Tern (or $TERN_USER_DATA).
final class Store {
    static let shared = Store()
    let dir: URL
    let custom: Bool   // TERN_USER_DATA is set (tests, demo, screenshots): never touch the real Keychain
    let demo = ProcessInfo.processInfo.environment["TERN_DEMO"] == "1"

    var settings: Settings { didSet { if settings != oldValue { write(settings, "settings.json"); NotificationCenter.default.post(name: .ternSettings, object: nil) } } }
    var favorites: [Favorite] { didSet { write(favorites, "favorites.json"); NotificationCenter.default.post(name: .ternFavorites, object: nil) } }

    private init() {
        if let p = ProcessInfo.processInfo.environment["TERN_USER_DATA"], !p.isEmpty {
            dir = URL(fileURLWithPath: (p as NSString).expandingTildeInPath); custom = true
        } else {
            dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Tern"); custom = false
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        settings = Store.read(Settings.self, dir.appendingPathComponent("settings.json")) ?? Settings()
        favorites = Store.read([Favorite].self, dir.appendingPathComponent("favorites.json")) ?? []
        if !FileManager.default.fileExists(atPath: dir.appendingPathComponent("settings.json").path) { write(settings, "settings.json") }
    }

    static func read<T: Decodable>(_ t: T.Type, _ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .secondsSince1970
        return try? dec.decode(t, from: d)
    }

    func write<T: Encodable>(_ v: T, _ name: String) {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]; enc.dateEncodingStrategy = .secondsSince1970
        if let d = try? enc.encode(v) { try? d.write(to: dir.appendingPathComponent(name), options: .atomic) }
    }

    func loadSession() -> [SavedWindow] { Store.read([SavedWindow].self, dir.appendingPathComponent("session.json")) ?? [] }
    func saveSession(_ w: [SavedWindow]) { write(w, "session.json") }

    func folder(_ path: String) -> URL {
        let u = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    var downloads: URL { folder(settings.downloadsDir) }
    var recordings: URL { folder(settings.recordingsDir) }
    var engine: SearchEngine { SearchEngine.byId(settings.searchEngine) }

    /// A file name that does not exist yet in `dir`.
    func unique(_ name: String, in dir: URL) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var u = dir.appendingPathComponent(name), i = 2
        while FileManager.default.fileExists(atPath: u.path) { u = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)"); i += 1 }
        return u
    }
}

// MARK: - History (SQLite)

/// One serial queue owns the database: visits are written in the background, and typing in the address bar never waits for a search.
final class History {
    static let shared = History()
    private let queue = DispatchQueue(label: "tern.history", qos: .userInitiated)
    private var db: OpaquePointer?
    struct Item { let url: String; let title: String; let visits: Int; let last: Date }

    private init() {
        let path = Store.shared.dir.appendingPathComponent("history.sqlite").path
        if sqlite3_open(path, &db) != SQLITE_OK { db = nil; return }
        exec("PRAGMA journal_mode=WAL")
        exec("PRAGMA synchronous=NORMAL")   // with WAL this can't corrupt the file, and a visit no longer waits for the disk
        exec("CREATE TABLE IF NOT EXISTS visits (url TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', visits INTEGER NOT NULL DEFAULT 1, last REAL NOT NULL)")
        exec("CREATE INDEX IF NOT EXISTS visits_last ON visits(last)")
        exec("CREATE INDEX IF NOT EXISTS visits_count ON visits(visits)")
    }

    private func exec(_ sql: String) { sqlite3_exec(db, sql, nil, nil, nil) }
    private let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func run(_ sql: String, _ bind: [Any], _ row: ((OpaquePointer) -> Void)? = nil) {
        guard let db = db else { return }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let s = st else { return }
        defer { sqlite3_finalize(s) }
        for (i, v) in bind.enumerated() {
            if let t = v as? String { sqlite3_bind_text(s, Int32(i + 1), t, -1, TRANSIENT) }
            else if let d = v as? Double { sqlite3_bind_double(s, Int32(i + 1), d) }
            else if let n = v as? Int { sqlite3_bind_int64(s, Int32(i + 1), Int64(n)) }
        }
        while sqlite3_step(s) == SQLITE_ROW { row?(s) }
    }

    private func read(_ sql: String, _ bind: [Any]) -> [Item] {
        var out: [Item] = []
        run(sql, bind) { s in
            out.append(Item(url: String(cString: sqlite3_column_text(s, 0)), title: String(cString: sqlite3_column_text(s, 1)),
                            visits: Int(sqlite3_column_int64(s, 2)), last: Date(timeIntervalSince1970: sqlite3_column_double(s, 3))))
        }
        return out
    }
    private func items(_ sql: String, _ bind: [Any]) -> [Item] { queue.sync { read(sql, bind) } }

    static func recordable(_ u: URL?) -> Bool { guard let s = u?.scheme else { return false }; return s == "http" || s == "https" }

    func visit(_ url: URL, title: String) {
        guard History.recordable(url) else { return }
        let v: [Any] = [url.absoluteString, title, Date().timeIntervalSince1970]
        queue.async { self.run("INSERT INTO visits(url,title,visits,last) VALUES(?,?,1,?) ON CONFLICT(url) DO UPDATE SET visits=visits+1, last=excluded.last, title=CASE WHEN excluded.title<>'' THEN excluded.title ELSE title END", v) }
    }
    func setTitle(_ url: URL, _ title: String) {
        guard History.recordable(url), !title.isEmpty else { return }
        queue.async { self.run("UPDATE visits SET title=? WHERE url=?", [title, url.absoluteString]) }
    }

    private static let recentSQL = "SELECT url,title,visits,last FROM visits WHERE last < ? ORDER BY last DESC LIMIT ?"
    private func find(_ q: String, _ limit: Int) -> [Item] {
        let words = q.lowercased().split(separator: " ").prefix(5)
        if words.isEmpty { return read(History.recentSQL, [1e12, limit]) }
        // LIKE ignores case for a–z by itself; lower() on every row only made it slower.
        let cond = words.map { _ in "(url LIKE ? OR title LIKE ?)" }.joined(separator: " AND ")
        var bind: [Any] = []
        for w in words { bind.append("%\(w)%"); bind.append("%\(w)%") }
        bind.append(limit)
        return read("SELECT url,title,visits,last FROM visits WHERE \(cond) ORDER BY (visits * 1.0) / (1 + (strftime('%s','now') - last) / 86400.0) DESC LIMIT ?", bind)
    }
    func search(_ q: String, limit: Int = 20) -> [Item] { queue.sync { find(q, limit) } }

    private let lock = NSLock()
    private var newest = 0
    private func ask() -> Int { lock.lock(); defer { lock.unlock() }; newest += 1; return newest }
    private func isNewest(_ id: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return newest == id }
    /// For typing: answers on the main thread, and only the newest question gets an answer.
    func search(_ q: String, limit: Int, then done: @escaping ([Item]) -> Void) {
        let id = ask()
        queue.async {
            guard self.isNewest(id) else { return }   // the next key was already pressed
            let r = self.find(q, limit)
            DispatchQueue.main.async { if self.isNewest(id) { done(r) } }
        }
    }
    func cancelSearch() { _ = ask() }
    func recent(limit: Int = 50, before: Double = 1e12) -> [Item] { items(History.recentSQL, [before, limit]) }
    func top(limit: Int = 8) -> [Item] { items("SELECT url,title,visits,last FROM visits WHERE last > ? ORDER BY visits DESC LIMIT ?", [Date().timeIntervalSince1970 - 30 * 86400, limit]) }
    func delete(_ url: String) { queue.sync { run("DELETE FROM visits WHERE url=?", [url]) } }
    func clear() { queue.sync { exec("DELETE FROM visits"); exec("VACUUM") } }
    /// Waits for the visits still being written (before quitting).
    func flush() { queue.sync {} }
}

// MARK: - Vault (passwords + authenticator), encrypted with a key kept in the macOS Keychain

final class Vault {
    static let shared = Vault()
    private(set) var data = VaultData()
    private var key: Data?
    private let file = Store.shared.dir.appendingPathComponent("vault.bin")
    var error: String?
    /// The saved vault is open (or there is none yet). Until then nothing is written, so a vault that could not be read is never overwritten.
    private(set) var ready = false
    private var pending: [(inout VaultData) -> Void] = []
    private let queue = DispatchQueue(label: "tern.vault")
    private var waitingForUnlock: NSObjectProtocol?

    private var fetching = false
    private var waiters: [() -> Void] = []

    /// The key comes from the Keychain off the main thread, and at launch only if macOS gives it without a prompt.
    /// Tern is self-signed, so after every update macOS asks again ("Tern wants to access key…"); that question now waits until
    /// passwords are actually used (unlock()), and never comes while the Mac is locked — it used to freeze the whole app, Automation included.
    private init() {
        if Store.shared.custom {
            guard let k = fileKey() else { return }
            open(with: k)
        } else {
            fetchKey(interactive: false)
        }
    }

    /// Something needs the passwords (autofill, the key menu, the Passwords or Codes window, saving one): load them, asking the Keychain
    /// if it must — after the Mac is unlocked, if it is locked now. `then` runs once they are open.
    func unlock(_ then: (() -> Void)? = nil) {
        if ready { then?(); return }
        if let t = then { waiters.append(t) }
        guard !fetching, waitingForUnlock == nil, !Store.shared.custom else { return }
        if Vault.screenLocked() { waitForUnlock() } else { fetchKey(interactive: true) }
    }

    private func fetchKey(interactive: Bool) {
        let exists = FileManager.default.fileExists(atPath: file.path)
        fetching = true
        queue.async {
            let r = Vault.readKey(interactive: interactive)
            DispatchQueue.main.async {
                self.fetching = false
                switch r {
                case .found(let k): self.open(with: k)
                case .notFound where !exists: if let k = Vault.addKey() { self.open(with: k) } else { self.error = "Keychain refused to store the vault key." }
                case .notFound: self.error = "The vault key is missing from the Keychain (Tern Vault Key), so saved passwords can't be opened."
                case .notAllowed:
                    self.error = "Passwords are locked — Tern asks the Keychain for them when you use them."
                    if !interactive, !self.waiters.isEmpty || !self.pending.isEmpty { self.unlock() }
                case .failed(let st): self.error = "Keychain refused the vault key (status \(st))."
                }
            }
        }
    }

    private func waitForUnlock() {
        guard waitingForUnlock == nil else { return }
        waitingForUnlock = DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self = self, let o = self.waitingForUnlock else { return }
            DistributedNotificationCenter.default().removeObserver(o); self.waitingForUnlock = nil
            self.fetchKey(interactive: true)
        }
    }

    private enum KeyRead { case found(Data), notFound, notAllowed, failed(OSStatus) }

    private static func readKey(interactive: Bool) -> KeyRead {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Tern Vault Key", kSecAttrAccount as String: "vault",
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        // kSecUseAuthenticationUIFail doesn't stop the legacy keychain's "allow access" prompt; this does (only this queue touches the Keychain).
        if !interactive { SecKeychainSetUserInteractionAllowed(false) }
        defer { if !interactive { SecKeychainSetUserInteractionAllowed(true) } }
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecSuccess, let d = out as? Data, d.count == 32 { return .found(d) }
        if st == errSecItemNotFound { return .notFound }
        if !interactive || st == errSecInteractionNotAllowed { return .notAllowed }
        return .failed(st)
    }

    private static func addKey() -> Data? {
        let k = VaultCrypto.newKey()
        let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Tern Vault Key", kSecAttrAccount as String: "vault",
                                  kSecAttrLabel as String: "Tern Vault Key", kSecValueData as String: k]
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess ? k : nil
    }

    static func screenLocked() -> Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    private func fileKey() -> Data? {
        let f = Store.shared.dir.appendingPathComponent("vault.key")
        if let d = try? Data(contentsOf: f), d.count == 32 { return d }
        let k = VaultCrypto.newKey(); try? k.write(to: f); return k
    }

    private func open(with k: Data) {
        key = k
        if FileManager.default.fileExists(atPath: file.path) {
            guard let d = try? Data(contentsOf: file) else { error = "Could not read the vault file."; return }
            do { data = try VaultCrypto.open(d, key: k) } catch { self.error = "Could not open the vault: \(error.localizedDescription)"; return }
        } else { data = VaultData() }
        error = nil
        ready = true
        let w = waiters; waiters = []
        defer { w.forEach { $0() } }
        let changes = pending; pending = []
        if !changes.isEmpty { update { v in changes.forEach { $0(&v) } } } else { NotificationCenter.default.post(name: .ternVault, object: nil) }
    }

    func update(_ f: @escaping (inout VaultData) -> Void) {
        f(&data)
        guard ready, let k = key else { pending.append(f); NotificationCenter.default.post(name: .ternVault, object: nil); unlock(); return }
        guard let sealed = try? VaultCrypto.seal(data, key: k) else { return }
        try? sealed.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        NotificationCenter.default.post(name: .ternVault, object: nil)
    }
}

// MARK: - Favicons (memory + disk cache by host)

final class Favicons {
    static let shared = Favicons()
    private var mem: [String: NSImage] = [:]
    /// Sites without an icon on disk, so a redraw doesn't look again.
    private var missing: Set<String> = []
    private var loading: Set<String> = []
    /// The last download per site: pages send their icon on every load, and it is almost always the one Tern has.
    private var latest: [String: Data] = [:]
    private let dir = Store.shared.dir.appendingPathComponent("favicons")
    private let work = DispatchQueue(label: "tern.favicons", qos: .utility)
    private init() { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

    static func key(_ url: URL?) -> String? { url?.host.map { HostMatch.normalize($0) } }

    func icon(for url: URL?) -> NSImage? {
        guard let k = Favicons.key(url) else { return nil }
        if let i = mem[k] { return i }
        if missing.contains(k) { return nil }
        if let i = NSImage(contentsOf: file(k)) { mem[k] = i; return i }
        missing.insert(k)
        if let u = url, let s = u.scheme, s.hasPrefix("http"), !triedLately(k) { fetch(URL(string: "\(s)://\(u.host!)/favicon.ico")!, for: k) }
        return nil
    }

    /// The saved icon as PNG, for Tern's own pages.
    func png(host: String) -> Data? { try? Data(contentsOf: file(HostMatch.normalize(host))) }

    private func file(_ k: String) -> URL { dir.appendingPathComponent(k + ".png") }
    /// A site that had no icon isn't asked again for a week (every launch used to ask all of them).
    private func mark(_ k: String) -> URL { dir.appendingPathComponent(k + ".none") }
    private func triedLately(_ k: String) -> Bool {
        guard let d = (try? FileManager.default.attributesOfItem(atPath: mark(k).path))?[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(d) < 7 * 86400
    }

    func fetch(_ icon: URL, for pageURL: URL?) { if let k = Favicons.key(pageURL) { fetch(icon, for: k, force: true) } }

    /// Its own session: sites the user chose to trust anyway (company certificates) serve their icon here too.
    private lazy var session = URLSession(configuration: .default, delegate: TrustedExceptions(), delegateQueue: nil)

    private func fetch(_ icon: URL, for k: String, force: Bool = false) {
        if loading.contains(k) && !force { return }
        loading.insert(k)
        // Off the main thread, and not while Tern is still starting: opening the network costs 20 ms.
        work.asyncAfter(deadline: .now() + (force ? 0 : 1.5)) {
            self.session.dataTask(with: icon) { [weak self] d, r, e in
                guard let self = self else { return }
                let code = (r as? HTTPURLResponse)?.statusCode ?? 0
                guard let d = d, e == nil, code < 400 else { if code >= 400 { try? Data().write(to: self.mark(k)) }; return }
                DispatchQueue.main.async { self.save(d, key: k) { ok in if !ok { try? Data().write(to: self.mark(k)) } } }
            }.resume()
        }
    }

    /// An icon the page fetched itself (data: URL from the content script); if it isn't a picture, Tern tries `icon` on its own.
    func store(_ d: Data, for pageURL: URL?, orFetch icon: URL) {
        guard let k = Favicons.key(pageURL) else { return }
        save(d, key: k) { ok in if !ok { self.fetch(icon, for: pageURL) } }
    }

    static func decodeDataURL(_ s: String) -> Data? {
        guard s.hasPrefix("data:"), let comma = s.firstIndex(of: ",") else { return nil }
        let meta = s[s.startIndex..<comma], body = String(s[s.index(after: comma)...])
        return meta.hasSuffix(";base64") ? Data(base64Encoded: body) : body.removingPercentEncoding.map { Data($0.utf8) }
    }

    /// Decodes, scales and writes off the main thread, and tells the UI only when the icon is new or different.
    private func save(_ d: Data, key k: String, done: @escaping (Bool) -> Void) {
        if latest[k] == d, mem[k] != nil { return done(true) }
        latest[k] = d
        let f = file(k)
        work.async {
            let png = Favicons.scaled(d)
            let same = png != nil && (try? Data(contentsOf: f)) == png
            if let p = png, !same { try? p.write(to: f, options: .atomic) }
            let img = png.flatMap { NSImage(data: $0) }
            DispatchQueue.main.async {
                guard let i = img else { self.latest[k] = nil; return done(false) }
                if !same || self.mem[k] == nil {
                    self.mem[k] = i; self.missing.remove(k)
                    NotificationCenter.default.post(name: .ternFavicon, object: k)
                }
                done(true)
            }
        }
    }

    /// Any picture macOS reads (ICO, PNG, SVG…) → a 32pt PNG at 2x.
    private static func scaled(_ d: Data) -> Data? {
        guard let img = NSImage(data: d), img.isValid, img.size.width > 0,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 64, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 32, height: 32)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let c = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = c
        c.imageInterpolation = .high
        img.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        return rep.representation(using: .png, properties: [:])
    }

    private static var tiles: [String: NSImage] = [:]
    /// A letter tile for sites without an icon.
    static func placeholder(_ title: String, size: CGFloat = 16) -> NSImage {
        let id = "\(size)|\(title)"
        if let i = tiles[id] { return i }
        if tiles.count > 600 { tiles = [:] }
        let img = NSImage(size: NSSize(width: size, height: size))
        tiles[id] = img
        img.lockFocus()
        let hue = CGFloat(OTPQuick.hue(title))
        NSColor(hue: hue, saturation: 0.45, brightness: 0.75, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: size, height: size), xRadius: size * 0.25, yRadius: size * 0.25).fill()
        let ch = String(title.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: size * 0.62, weight: .semibold), .foregroundColor: NSColor.white]
        let s = (ch.isEmpty ? "•" : ch) as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: (size - sz.width) / 2, y: (size - sz.height) / 2), withAttributes: attrs)
        img.unlockFocus()
        return img
    }
}

// MARK: - Login shell PATH (so the `claude` CLI resolves like in Terminal)

enum Shell {
    static var path = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
    static func loadPath() {
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
            p.arguments = ["-ilc", "printf '__P__%s__P__' \"$PATH\""]
            let out = Pipe(); p.standardOutput = out; p.standardError = Pipe(); p.standardInput = FileHandle.nullDevice
            do { try p.run() } catch { return }
            let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
            let d = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit(); killer.cancel()
            let s = String(decoding: d, as: UTF8.self)
            if let a = s.range(of: "__P__"), let b = s.range(of: "__P__", range: a.upperBound..<s.endIndex) {
                let v = String(s[a.upperBound..<b.lowerBound])
                DispatchQueue.main.async { if !v.isEmpty { path = v } }
            }
        }
    }

    static func claudeBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var cands = path.split(separator: ":").map { "\($0)/claude" }
        cands += ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return cands.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

// MARK: - Small UI helpers

private var symbols: [String: NSImage] = [:]
/// A symbol image, the same object every time, so setting it again on a button that already shows it costs nothing. Copy before changing it.
func sym(_ name: String, _ size: CGFloat = 14, _ weight: NSFont.Weight = .regular) -> NSImage? {
    let k = "\(name)|\(size)|\(weight.rawValue)"
    if let i = symbols[k] { return i }
    let i = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    symbols[k] = i
    return i
}

func iconButton(_ symbol: String, _ tip: String, _ target: AnyObject?, _ action: Selector, size: CGFloat = 14) -> NSButton {
    styled(HoverButton(image: sym(symbol, size) ?? NSImage(), target: target, action: action), tip)
}
func styled<B: HoverButton>(_ b: B, _ tip: String) -> B {
    b.isBordered = false
    b.bezelStyle = .regularSquare
    b.imagePosition = .imageOnly
    b.toolTip = tip
    b.contentTintColor = .secondaryLabelColor
    b.setAccessibilityLabel(tip)
    return b
}

func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
    let l = NSTextField(labelWithString: s)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.cell?.truncatesLastVisibleLine = true
    return l
}

/// A borderless button that shows a rounded hover background.
class HoverButton: NSButton {
    var hover = false { didSet { needsDisplay = true } }
    var active = false { didSet { needsDisplay = true } }
    private var area: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self)
        addTrackingArea(area!)
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    /// Toolbar buttons sit in the title bar: press and drag moves the window, a plain click still clicks.
    var dragsWindow = false
    override func mouseDown(with e: NSEvent) {
        guard dragsWindow, isEnabled, let w = window else { return super.mouseDown(with: e) }
        let start = NSEvent.mouseLocation, origin = w.frame.origin
        var moving = false
        highlight(true)
        while let ev = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let p = NSEvent.mouseLocation
            if ev.type == .leftMouseUp {
                highlight(false)
                if !moving && bounds.contains(convert(ev.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            if !moving && WindowDrag.isDrag(from: start, to: p) { moving = true; highlight(false) }
            if moving { w.setFrameOrigin(NSPoint(x: origin.x + p.x - start.x, y: origin.y + p.y - start.y)) }
        }
    }
    override func draw(_ r: NSRect) {
        if (hover && isEnabled) || active {
            (active ? NSColor.controlAccentColor.withAlphaComponent(0.18) : NSColor.labelColor.withAlphaComponent(0.08)).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6).fill()
        }
        super.draw(r)
    }
}

extension NSView {
    func fill(_ c: NSColor) { wantsLayer = true; layer?.backgroundColor = c.cgColor }
}

extension NSImage {
    var cg: CGImage? { cgImage(forProposedRect: nil, context: nil, hints: nil) }
    func png() -> Data? { guard let c = cg else { return nil }; return NSBitmapImageRep(cgImage: c).representation(using: .png, properties: [:]) }
}

func alert(_ title: String, _ info: String = "", buttons: [String] = ["OK"], style: NSAlert.Style = .informational, window: NSWindow? = nil, done: ((Int) -> Void)? = nil) {
    let a = NSAlert()
    a.messageText = title; a.informativeText = info; a.alertStyle = style
    for b in buttons { a.addButton(withTitle: b) }
    if let w = window { a.beginSheetModal(for: w) { r in done?(r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) } }
    else { let r = a.runModal(); done?(r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue) }
}

/// URLSession delegate that accepts a certificate macOS doesn't trust only when the user already chose
/// "Visit anyway" for that exact certificate on that host (see CertExceptions).
final class TrustedExceptions: NSObject, URLSessionDelegate {
    func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard c.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = c.protectionSpace.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
        if SecTrustEvaluateWithError(trust, nil) { return completionHandler(.performDefaultHandling, nil) }
        if let fp = Tab.leafFingerprint(trust), CertExceptions.shared.allows(host: c.protectionSpace.host, fingerprint: fp) {
            return completionHandler(.useCredential, URLCredential(trust: trust))
        }
        completionHandler(.performDefaultHandling, nil)
    }
}
