import Foundation

// A tiny test runner (the Command Line Tools have no XCTest). Run with `make test`.
var failures = 0, passed = 0
func check(_ cond: @autoclosure () -> Bool, _ msg: String, file: String = #file, line: Int = #line) {
    if cond() { passed += 1 } else { failures += 1; print("  ✗ \(msg)  (\((file as NSString).lastPathComponent):\(line))") }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ msg: String = "", file: String = #file, line: Int = #line) {
    check(a == b, "\(msg) expected \(b), got \(a)", file: file, line: line)
}
func test(_ name: String, _ body: () -> Void) { print("• \(name)"); body() }
func wait(_ secs: Double = 5, until: () -> Bool) {
    let end = Date().addingTimeInterval(secs)
    while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

test("base32 round trip") {
    eq(Base32.encode(Data("Hello!".utf8)), "JBSWY3DPEE")
    eq(Base32.decode("JBSW Y3DP EE======").map { String(data: $0, encoding: .utf8)! }, "Hello!")
    check(Base32.decode("0189") == nil, "invalid chars rejected")
}

test("TOTP matches RFC 6238 vectors") {
    let k1 = Data("12345678901234567890".utf8)
    let k256 = Data("12345678901234567890123456789012".utf8)
    let k512 = Data("1234567890123456789012345678901234567890123456789012345678901234".utf8)
    for (t, s1, s256, s512) in [(59.0, "94287082", "46119246", "90693936"), (1111111109, "07081804", "68084774", "25091201"), (20000000000, "65353130", "77737706", "47863826")] {
        let c = UInt64(t / 30)
        eq(TOTP.hotp(key: k1, counter: c, digits: 8, algorithm: "SHA1"), s1, "sha1 @\(t)")
        eq(TOTP.hotp(key: k256, counter: c, digits: 8, algorithm: "SHA256"), s256, "sha256 @\(t)")
        eq(TOTP.hotp(key: k512, counter: c, digits: 8, algorithm: "SHA512"), s512, "sha512 @\(t)")
    }
    let e = OTPEntry(issuer: "x", account: "y", secret: Base32.encode(k1), digits: 8)
    eq(TOTP.code(e, at: Date(timeIntervalSince1970: 59)), "94287082")
    eq(TOTP.remaining(e, at: Date(timeIntervalSince1970: 59)), 1)
}

test("otpauth URIs") {
    let e = OTPEntry.parse(uri: "otpauth://totp/GitHub:octo%40example.com?secret=JBSWY3DPEHPK3PXP&issuer=GitHub&period=30")!
    eq(e.issuer, "GitHub"); eq(e.account, "octo@example.com"); eq(e.digits, 6); eq(e.secret, "JBSWY3DPEHPK3PXP")
    let f = OTPEntry.parse(uri: "otpauth://totp/Acme:me?secret=jbsw y3dp ehpk 3pxp&digits=8&algorithm=sha256")!
    eq(f.issuer, "Acme"); eq(f.digits, 8); eq(f.algorithm, "SHA256")
    check(OTPEntry.parse(uri: "otpauth://hotp/x?secret=JBSWY3DP") == nil, "hotp not supported")
    check(OTPEntry.parse(uri: "https://example.com") == nil, "not otpauth")
    let back = OTPEntry.parse(uri: e.uri)!
    eq(back.account, e.account); eq(back.issuer, e.issuer)
}

test("address bar input") {
    let g = SearchEngine.byId("google")
    eq(AddressInput.resolve("example.com", engine: g)?.absoluteString, "https://example.com")
    eq(AddressInput.resolve("https://a.b/c?d=1", engine: g)?.absoluteString, "https://a.b/c?d=1")
    eq(AddressInput.resolve("localhost:5173/x", engine: g)?.absoluteString, "http://localhost:5173/x")
    eq(AddressInput.resolve("192.168.1.10", engine: g)?.absoluteString, "http://192.168.1.10")
    eq(AddressInput.resolve("swift arrays", engine: g)?.absoluteString, "https://www.google.com/search?q=swift%20arrays")
    eq(AddressInput.resolve("c++ & rust", engine: g)?.absoluteString, "https://www.google.com/search?q=c%2B%2B%20%26%20rust")
    eq(AddressInput.resolve("hello", engine: g)?.absoluteString, "https://www.google.com/search?q=hello")
    eq(AddressInput.resolve("v1.2", engine: g)?.absoluteString, "https://www.google.com/search?q=v1.2")
    eq(AddressInput.resolve("ภาษาไทย", engine: g)?.host, "www.google.com")
    eq(AddressInput.resolve("tern://newtab", engine: g)?.absoluteString, "tern://newtab")
    eq(AddressInput.resolve("sub.example.co.th/path", engine: g)?.absoluteString, "https://sub.example.co.th/path")
    eq(AddressInput.display(URL(string: "tern://newtab")), "")
}

test("title-bar buttons: click vs drag, collapsed tab peek text") {
    check(!WindowDrag.isDrag(from: NSPoint(x: 10, y: 10), to: NSPoint(x: 12, y: 13)), "a small wobble is still a click")
    check(WindowDrag.isDrag(from: NSPoint(x: 10, y: 10), to: NSPoint(x: 16, y: 10)), "moving 6pt drags the window")
    eq(TabPeekText.site(URL(string: "https://www.github.com/trending"), asleep: false), "github.com")
    eq(TabPeekText.site(URL(string: "https://news.ycombinator.com/"), asleep: true), "news.ycombinator.com · sleeping")
    eq(TabPeekText.site(URL(string: "tern://guide"), asleep: false), "Tern")
    eq(TabPeekText.site(nil, asleep: false), "New tab")
}

test("chrome layout: thin margins, hover-expanded tabs float over the page") {
    eq(ChromeLayout.reserved(collapsed: true, width: 240), ChromeLayout.railWidth)
    eq(ChromeLayout.reserved(collapsed: false, width: 240), 240)
    eq(ChromeLayout.shown(collapsed: true, peeking: true, width: 240), 240)
    eq(ChromeLayout.shown(collapsed: true, peeking: false, width: 240), ChromeLayout.railWidth)
    eq(ChromeLayout.tabListHeight(rows: 3, rowHeight: 39, available: 600), 119)
    eq(ChromeLayout.tabListHeight(rows: 40, rowHeight: 39, available: 600), 600)
    check(ChromeLayout.cardMargin <= 4, "page card margin stays thin")
    check(Settings().sidebarHoverExpand, "hover to expand is on by default")
    let old = try! JSONDecoder().decode(Settings.self, from: Data(#"{"sidebarCollapsed":true}"#.utf8))
    check(old.sidebarCollapsed && old.sidebarHoverExpand, "older settings files get hover-expand on")
}

test("tab list: finds the one row that was added or removed") {
    eq(TabRows.inserted([1, 2, 3], [1, 2, 9, 3]) ?? -1, 2)
    eq(TabRows.inserted([1, 2], [1, 2, 3]) ?? -1, 2)
    eq(TabRows.inserted([1, 2], [0, 1, 2]) ?? -1, 0)
    eq(TabRows.inserted([Int](), [7]) ?? -1, 0)
    check(TabRows.inserted([1, 2, 3], [1, 2, 3]) == nil, "nothing added")
    check(TabRows.inserted([1, 2, 3], [2, 1, 3, 4]) == nil, "added and reordered: rebuild")
    check(TabRows.inserted([1, 2], [1, 2, 3, 4]) == nil, "two added: rebuild")
    eq(ChromeLayout.rowInset * 2 + 32, ChromeLayout.railWidth)
}

test("blocker: rules are valid, third-party only, and keep sign-ins and ad consoles working") {
    let rules = try! JSONSerialization.jsonObject(with: Data(BlockRules.json.utf8)) as! [[String: Any]]
    eq(rules.count, BlockRules.hosts.count + 4)
    eq(Set(BlockRules.hosts).count, BlockRules.hosts.count)
    func blocks(_ url: String) -> Bool {
        rules.contains { r in
            guard (r["action"] as! [String: Any])["type"] as? String == "block" else { return false }
            let f = (r["trigger"] as! [String: Any])["url-filter"] as! String
            return url.range(of: f, options: .regularExpression) != nil
        }
    }
    for u in ["https://www.google-analytics.com/analytics.js", "https://securepubads.g.doubleclick.net/tag/js/gpt.js", "https://connect.facebook.net/en_US/fbevents.js",
              "https://www.facebook.com/tr?id=1", "http://criteo.com:8080/x"] { check(blocks(u), "blocks \(u)") }
    for u in ["https://connect.facebook.net/en_US/sdk.js", "https://www.facebook.com/plugins/like.php", "https://www.facebook.com/trending", "https://accounts.google.com/gsi/client",
              "https://www.google.com/recaptcha/api.js", "https://maps.googleapis.com/maps/api/js", "https://imasdk.googleapis.com/js/sdkloader/ima3.js",
              "https://js.stripe.com/v3/", "https://notcriteo.com/", "https://example.com/?u=https://criteo.com/"] { check(!blocks(u), "leaves \(u)") }
    for r in rules { if (r["action"] as! [String: Any])["type"] as? String == "block" { eq((r["trigger"] as! [String: Any])["load-type"] as! [String], ["third-party"]) } }
    check(BlockRules.untouched.contains("admob.google.com") && BlockRules.untouched.contains("youtube.com"), "ad consoles and YouTube are left alone")
    check(Settings().blockAds, "on by default")
    let old = try! JSONDecoder().decode(Settings.self, from: Data(#"{"theme":"dark"}"#.utf8))
    check(old.blockAds && old.blockOff.isEmpty, "older settings files get the blocker")
}

test("quick switcher: matching") {
    check(Fuzzy.score("git", "GitHub") != nil && Fuzzy.score("ghb", "GitHub") != nil, "prefix and letters in order")
    check(Fuzzy.score("git", "GitHub")! > Fuzzy.score("git", "Legit news")!, "a word's start beats its middle")
    check(Fuzzy.score("hub", "Legit hub")! > Fuzzy.score("lgh", "Legit hub")!, "whole pieces beat scattered letters")
    check(Fuzzy.score("xyz", "GitHub") == nil, "no match")
    check(Fuzzy.score("new win", "New Private Window") != nil && Fuzzy.score("new tab", "New Private Window") == nil, "every word has to match")
    check(Fuzzy.score("ข่าว", "อ่านข่าววันนี้") != nil, "Thai")
    check(Fuzzy.score("git readme", title: "README", detail: "https://github.com/x") != nil, "words spread over title and address")
    check(Fuzzy.score("swift", title: "Swift.org", detail: "x")! > Fuzzy.score("swift", title: "Docs", detail: "https://swift.org")!, "title first")
    eq(Fuzzy.score("", "x") ?? -1, 0)
}

test("split view: widths and saved pairs") {
    let w = SplitLayout.widths(total: 1008, ratio: 0.5); eq(w.left, 500); eq(w.right, 500)
    eq(SplitLayout.widths(total: 1008, ratio: 0.01).left, 200)
    eq(SplitLayout.widths(total: 1008, ratio: 0.99).right, 200)
    let n = SplitLayout.widths(total: 208, ratio: 0.9); eq(n.left, 100); eq(n.right, 100)
    check(abs(SplitLayout.ratio(x: 504, total: 1008) - 0.5) < 0.001, "the middle is one half")
    let old = try! JSONDecoder().decode(SavedWindow.self, from: Data(#"{"tabs":[],"selected":0}"#.utf8))
    check(old.splits == nil, "older sessions have no pairs")
    eq(MemoryText.of(150 * 1_048_576), "150 MB"); eq(MemoryText.of(2048 * 1_048_576), "2.0 GB")
}

test("quick authenticator: code grouping and order") {
    eq(OTPQuick.pretty("257819"), "257 819")
    eq(OTPQuick.pretty("12345678"), "1234 5678")
    eq(OTPQuick.pretty("------"), "--- ---")
    let a = OTPEntry(issuer: "AWS", account: "x", secret: "JBSWY3DPEHPK3PXP")
    let g = OTPEntry(issuer: "GitHub", account: "y", secret: "JBSWY3DPEHPK3PXP")
    let m = OTPEntry(issuer: "Microsoft", account: "z", secret: "JBSWY3DPEHPK3PXP")
    eq(OTPQuick.ordered([m, g, a], host: nil).map { $0.issuer }, ["AWS", "GitHub", "Microsoft"])
    eq(OTPQuick.ordered([m, g, a], host: "github.com").map { $0.issuer }, ["GitHub", "AWS", "Microsoft"])
    eq(OTPQuick.hue("GitHub"), OTPQuick.hue("github"), "stable hue")
}

test("host matching") {
    eq(HostMatch.normalize("https://www.GitHub.com/login"), "github.com")
    check(HostMatch.matches(page: "gist.github.com", saved: "github.com"), "subdomain fills")
    check(!HostMatch.matches(page: "evilgithub.com", saved: "github.com"), "suffix without dot does not")
    check(HostMatch.issuer("GitHub", matches: "github.com"), "issuer")
    check(HostMatch.issuer("Google", matches: "accounts.google.com"), "issuer sub")
    check(!HostMatch.issuer("AWS", matches: "github.com"), "issuer mismatch")
}

test("tab policy: sleep and auto-close") {
    let now = Date()
    func t(_ idle: Double, sel: Bool = false, pin: Bool = false, loaded: Bool = true, busy: Bool = false) -> TabActivity {
        TabActivity(lastViewed: now.addingTimeInterval(-idle), selected: sel, pinned: pin, loaded: loaded, busy: busy)
    }
    let s = 30.0 * 60, c = 8.0 * 3600
    eq(TabPolicy.decide(t(60), now: now, sleepAfter: s, closeAfter: c), .keep)
    eq(TabPolicy.decide(t(31 * 60), now: now, sleepAfter: s, closeAfter: c), .sleep)
    eq(TabPolicy.decide(t(31 * 60, loaded: false), now: now, sleepAfter: s, closeAfter: c), .keep)
    eq(TabPolicy.decide(t(9 * 3600), now: now, sleepAfter: s, closeAfter: c), .close)
    eq(TabPolicy.decide(t(9 * 3600, pin: true), now: now, sleepAfter: s, closeAfter: c), .sleep)
    eq(TabPolicy.decide(t(9 * 3600, sel: true), now: now, sleepAfter: s, closeAfter: c), .keep)
    eq(TabPolicy.decide(t(9 * 3600, busy: true), now: now, sleepAfter: s, closeAfter: c), .keep)
    eq(TabPolicy.decide(t(9 * 3600), now: now, sleepAfter: 0, closeAfter: 0), .keep)
}

test("vault: save decisions, encryption, CSV import") {
    var v = VaultData()
    eq(v.decide(host: "www.example.com", username: "a", password: "1"), .new)
    v.save(host: "https://www.example.com/login", username: "a", password: "1")
    eq(v.logins.count, 1); eq(v.logins[0].host, "example.com")
    eq(v.decide(host: "example.com", username: "a", password: "1"), .same)
    if case .update = v.decide(host: "example.com", username: "a", password: "2") {} else { check(false, "update expected") }
    v.save(host: "example.com", username: "a", password: "2")
    eq(v.logins.count, 1); eq(v.logins[0].password, "2")
    eq(v.logins(for: "app.example.com").count, 1)
    v.never.append("nosave.com")
    eq(v.decide(host: "nosave.com", username: "x", password: "y"), .never)

    let key = VaultCrypto.newKey()
    let sealed = try! VaultCrypto.seal(v, key: key)
    check(!String(decoding: sealed, as: UTF8.self).contains("example.com"), "ciphertext hides data")
    let opened = try! VaultCrypto.open(sealed, key: key)
    eq(opened.logins.map { $0.id + $0.host + $0.username + $0.password }, v.logins.map { $0.id + $0.host + $0.username + $0.password })
    eq(opened.never, v.never)
    check(abs(opened.logins[0].updated.timeIntervalSince(v.logins[0].updated)) < 0.001, "dates survive")
    check((try? VaultCrypto.open(sealed, key: VaultCrypto.newKey())) == nil, "wrong key fails")

    var w = VaultData()
    let csv = "\u{FEFF}name,url,username,password,note\r\nShop,https://shop.test/login,\"me, myself\",\"p\"\"w\",\nGit,https://git.test/,dev,secret,\n"
    let r = w.importCSV(csv)
    eq(r.logins, 2); eq(w.logins[0].username, "me, myself"); eq(w.logins[0].password, "p\"w")
    let safari = "Title,URL,Username,Password,Notes,OTPAuth\nX,https://x.test,u,p,,otpauth://totp/X:u?secret=JBSWY3DPEHPK3PXP&issuer=X\n"
    eq(w.importCSV(safari).otps, 1)
    eq(CSV.parse(w.exportCSV()).count, w.logins.count + 1)
}

test("favorites: Edge import and edits") {
    let json = """
    {"roots":{"bookmark_bar":{"children":[{"type":"url","name":"Mail","url":"https://mail.test/"},{"type":"folder","name":"Dev","children":[{"type":"url","name":"Docs","url":"https://docs.test/"}]}]},
     "other":{"name":"Other favorites","children":[{"type":"url","name":"News","url":"https://news.test/"}]},"synced":{"children":[]}}}
    """
    var f = Favorites.importChromium(Data(json.utf8))
    eq(f.count, 3); eq(f[1].title, "Dev"); eq(f[1].children?.count, 1); eq(f[2].title, "Other favorites")
    eq(Favorites.flatten(f).count, 3)
    let docs = Favorites.find(url: "https://docs.test/", in: f)!
    Favorites.update(docs.id, in: &f) { $0.title = "API docs" }
    eq(Favorites.find(url: "https://docs.test/", in: f)?.title, "API docs")
    Favorites.remove(docs.id, from: &f)
    eq(Favorites.flatten(f).count, 2)
}

test("favorites: folders, insert and drag-to-reorder moves") {
    let sub = Favorite(id: "sub", title: "Sub", children: [Favorite(id: "s1", title: "S1", url: "https://s1.test/")])
    var f = [Favorite(id: "a", title: "A", url: "https://a.test/"),
             Favorite(id: "dev", title: "Dev", children: [Favorite(id: "d1", title: "D1", url: "https://d1.test/"), sub]),
             Favorite(id: "b", title: "B", url: "https://b.test/"),
             Favorite(id: "work", title: "Work", children: [])]
    let ids = { (l: [Favorite]) in l.map { $0.id } }
    eq(Favorites.folders(f).map { "\($0.depth):\($0.id)" }, ["0:dev", "1:sub", "0:work"])
    check(Favorites.location(of: "s1", in: f)! == ("sub", 0), "location in nested folder")
    check(Favorites.location(of: "b", in: f)! == (nil, 2), "location on the bar")
    // reorder on the bar: drop line before index 0 / after the last item
    check(Favorites.move("b", to: nil, at: 0, in: &f), "move b first"); eq(ids(f), ["b", "a", "dev", "work"])
    check(Favorites.move("b", to: nil, at: 4, in: &f), "move b last"); eq(ids(f), ["a", "dev", "work", "b"])
    check(Favorites.move("a", to: nil, at: 2, in: &f), "drop a between dev and work"); eq(ids(f), ["dev", "a", "work", "b"])
    // folders reorder too
    check(Favorites.move("work", to: nil, at: 0, in: &f), "move folder"); eq(ids(f), ["work", "dev", "a", "b"])
    // into a folder, and out of a nested one
    check(Favorites.move("a", to: "work", in: &f), "into folder"); eq(ids(f), ["work", "dev", "b"]); eq(ids(f[0].children!), ["a"])
    check(Favorites.move("s1", to: nil, at: 1, in: &f), "out of nested folder"); eq(ids(f), ["work", "s1", "dev", "b"])
    eq(Favorites.node("sub", in: f)?.children?.count, 0)
    // a folder can't go inside itself or its own sub-folder; a page isn't a folder
    let before = f
    check(!Favorites.move("dev", to: "dev", in: &f), "folder into itself refused")
    check(!Favorites.move("dev", to: "sub", in: &f), "folder into its child refused")
    check(!Favorites.move("work", to: "b", in: &f), "into a page refused")
    check(!Favorites.move("nope", to: nil, in: &f), "unknown id refused")
    check(f == before, "refused moves leave the list alone")
    check(Favorites.insert(Favorite(id: "n", title: "N", url: "https://n.test/"), into: "sub", in: &f), "insert into nested folder")
    eq(Favorites.node("sub", in: f)?.children?.map { $0.id }, ["n"])
    check(!Favorites.insert(Favorite(title: "x"), into: "missing", in: &f), "missing folder")
}

test("settings decode old files with defaults") {
    let s = try! JSONDecoder().decode(Settings.self, from: Data(#"{"searchEngine":"bing","mcp":{"enabled":true}}"#.utf8))
    eq(s.searchEngine, "bing"); eq(s.autoCloseHours, 8); eq(s.mcp.enabled, true); eq(s.mcp.port, 7434); check(s.mcp.token.count == 48, "token made")
}

test("HTTP parsing") {
    let raw = "POST /mcp HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 4\r\n\r\nab"
    check((try? HTTP.parse(Data(raw.utf8))) as? HTTPRequest == nil, "waits for the body")
    let r = try! HTTP.parse(Data((raw + "cd").utf8))!
    eq(r.method, "POST"); eq(r.path, "/mcp"); eq(String(data: r.body, encoding: .utf8)!, "abcd"); eq(r.headers["host"]!, "127.0.0.1")
}

final class FakeHost: MCPHost {
    var serverVersion = "test"
    var calls: [String] = []
    var log: [ActivityEntry] = []
    var confirmAnswer = true
    var asked = 0
    func callTool(_ name: String, args: [String: Any], done: @escaping (ToolResult) -> Void) {
        calls.append(name)
        done(.text("t1* Example — https://example.com"))
    }
    func confirmTool(_ name: String, args: [String: Any], client: String, done: @escaping (String?) -> Void) { asked += 1; done(confirmAnswer ? nil : "The user declined this action.") }
    func logActivity(_ e: ActivityEntry) { log.append(e) }
}

test("MCP over HTTP: auth, tool levels, confirmation") {
    let host = FakeHost()
    var policy = MCPPolicy(access: "read", allowScript: false, confirm: false, client: "test")
    let server = MCPServer(dispatcher: MCPDispatcher(host: host)) { $0 == "secret" ? policy : nil }
    var started = false
    server.start(port: 0) { e in check(e == nil, "server starts"); started = true }
    wait { started }
    let port = server.port
    func rpc(_ method: String, _ params: [String: Any], token: String = "secret") -> (Int, [String: Any]?) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = MCPDispatcher.encode(["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        var out: (Int, [String: Any]?)? = nil
        URLSession.shared.dataTask(with: req) { d, r, _ in
            let code = (r as? HTTPURLResponse)?.statusCode ?? 0
            out = (code, d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        }.resume()
        wait { out != nil }
        return out ?? (0, nil)
    }
    eq(rpc("tools/list", [:], token: "nope").0, 401)
    let ini = rpc("initialize", ["protocolVersion": "2025-06-18"])
    eq(((ini.1?["result"] as? [String: Any])?["serverInfo"] as? [String: Any])?["name"] as? String, "tern")
    var names = (((rpc("tools/list", [:]).1?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    check(names.contains("page_read") && names.contains("page_snapshot"), "read tools listed")
    check(!names.contains("click") && !names.contains("run_js"), "no control tools when read-only")
    let denied = rpc("tools/call", ["name": "click", "arguments": ["ref": "e1"]]).1?["result"] as? [String: Any]
    eq(denied?["isError"] as? Bool, true)
    eq(host.calls, [])
    let okr = rpc("tools/call", ["name": "tabs_list", "arguments": [:]]).1?["result"] as? [String: Any]
    check(((okr?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("example.com") == true, "tool result text")

    policy = MCPPolicy(access: "control", allowScript: false, confirm: true, client: "test")
    names = (((rpc("tools/list", [:]).1?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    check(names.contains("click") && !names.contains("run_js"), "control tools, no script")
    check(!names.contains("mouse_click"), "mouse tools hidden until Mouse & keyboard mode is on")
    let off = rpc("tools/call", ["name": "mouse_click", "arguments": ["x": 10, "y": 10]]).1?["result"] as? [String: Any]
    check(((off?["content"] as? [[String: Any]])?.first?["text"] as? String)?.contains("Mouse & keyboard mode is off") == true, "mouse tool explains how to turn the mode on")
    policy.realInput = true
    names = (((rpc("tools/list", [:]).1?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
    check(["mouse_click", "mouse_drag", "mouse_scroll", "mouse_move", "keyboard_type"].allSatisfy(names.contains), "mouse & keyboard tools listed when on")
    let tools = ((rpc("tools/list", [:]).1?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
    func props(_ n: String) -> [String: Any] { ((tools.first { $0["name"] as? String == n }?["inputSchema"] as? [String: Any])?["properties"] as? [String: Any]) ?? [:] }
    check(props("mouse_click")["points"] != nil && props("mouse_click")["hold_ms"] != nil, "mouse_click takes many points and press-and-hold")
    check(props("screenshot")["region"] != nil && props("screenshot")["ref"] != nil, "screenshot can zoom on a region or element")
    check((tools.first { $0["name"] as? String == "mouse_click" }?["inputSchema"] as? [String: Any])?["required"] as? [String] == [], "mouse_click needs x,y or points, not both")
    policy.realInput = false
    host.confirmAnswer = false
    let declined = rpc("tools/call", ["name": "click", "arguments": ["ref": "e1"]]).1?["result"] as? [String: Any]
    eq(declined?["isError"] as? Bool, true); eq(host.asked, 1); eq(host.calls, ["tabs_list"])
    host.confirmAnswer = true
    _ = rpc("tools/call", ["name": "click", "arguments": ["ref": "e1"]])
    eq(host.calls, ["tabs_list", "click"])
    _ = rpc("tools/call", ["name": "page_read", "arguments": [:]])
    eq(host.asked, 2, "reads never ask")
    let missing = rpc("tools/call", ["name": "type", "arguments": ["ref": "e1"]]).1?["result"] as? [String: Any]
    eq(missing?["isError"] as? Bool, true)
    check(host.log.contains { $0.denied && $0.tool == "click" }, "denials are logged")
    server.stop()
}

test("agent chat export, model names, prompts") {
    var c = ChatRecord(url: "https://openrouter.ai/models", host: "openrouter.ai", now: Date(timeIntervalSince1970: 1_800_000_000))
    c.title = ChatRecord.title(from: "หา model embeddings")
    var u = ChatMessage(role: "user", text: "หา model embeddings"); u.act = true
    var a = ChatMessage(role: "assistant", text: "| Model | Price |\n|---|---|\n| x | $1 |\n"); a.model = "claude-opus-5-5"; a.tools = ["page_snapshot", "type"]
    c.messages = [u, a]
    let md = ChatExport.markdown(c)
    check(md.hasPrefix("# หา model embeddings\n"), "title heading")
    check(md.contains("Page: <https://openrouter.ai/models>") && md.contains("Model: Opus 5.5"), "meta lines")
    check(md.contains("## ➜ หา model embeddings") && md.contains("| x | $1 |"), "question and table kept")
    check(md.contains("`page_snapshot` · `type`"), "tools listed")
    eq(ChatExport.fileName(c), "Chat — หา model embeddings.md")
    var slash = ChatRecord(); slash.title = "a/b: c?"
    eq(ChatExport.fileName(slash), "Chat — a b  c.md")
    eq(ChatRecord.title(from: String(repeating: "x", count: 80)).count, 60)
    eq(ModelName.pretty("claude-opus-5-5"), "Opus 5.5")
    eq(ModelName.pretty("claude-sonnet-4-5-20250929"), "Sonnet 4.5")
    eq(ModelName.pretty("claude-haiku-5-5"), "Haiku 5.5")
    eq(ModelName.pretty("bogus"), "Bogus")
    check(AgentPrompt.act("find embeddings", tab: "t3").contains("tab t3") && AgentPrompt.act("x", tab: "t3").contains("<task mode=\"browser\">"), "act prompt")
    check(AgentPrompt.act("x", tab: "t1", hands: true).contains("mouse_click") && !AgentPrompt.act("x", tab: "t1").contains("mouse_click"), "act prompt mentions mouse tools only in Mouse & keyboard mode")
    check(AgentPrompt.act("x", tab: "t1", hands: true).contains("points") && AgentPrompt.act("x", tab: "t1", hands: true).contains("hold_ms"), "act prompt explains timed rounds and press-and-hold")
    eq(AgentPrompt.siteKey("WWW.Example.com"), "example.com")
    eq(AgentPrompt.userRules("  \n "), "")
    check(AgentPrompt.userRules("Reply in Thai").contains("<user_instructions>\nReply in Thai"), "user rules go into the system prompt")
    let sn = AgentPrompt.siteNotes(["example.com": "Hold Show Answer"], host: "www.example.com")
    check(sn.contains("host=\"example.com\"") && sn.contains("Hold Show Answer"), "site notes match the host without www")
    eq(AgentPrompt.siteNotes(["example.com": "x"], host: "other.com"), "")
    eq(AgentPrompt.siteNotes(["example.com": "   "], host: "example.com"), "")
    var st = Settings(); st.agentInstructions = "a"; st.siteInstructions = ["x.com": "b"]
    let back = try! JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(st))
    eq(back.agentInstructions, "a"); eq(back.siteInstructions, ["x.com": "b"])
    let p = AgentPrompt.picked([["ref": "e4", "role": "button", "selector": "#login", "text": "Sign in", "html": "<button id=\"login\">"]])
    check(p.contains("ref=\"e4\"") && p.contains("selector=\"#login\"") && p.contains(">Sign in"), "picked element prompt")
    eq(AgentPrompt.picked([]), "")
    let rt = try! JSONDecoder().decode(ChatRecord.self, from: JSONEncoder().encode(c))
    eq(rt, c, "chat round-trips")
}

test("automation scripts: matching and schedule") {
    eq(UserScript.normalize("https://www.App.Example.com/login?x=1"), "app.example.com")
    eq(UserScript.normalize(""), "*")
    eq(UserScript.normalize("*.example.com"), "*.example.com")
    var s = UserScript(name: "Stay signed in", match: "example.com", trigger: "interval", everyMinutes: 15, code: "return 1", now: Date(timeIntervalSince1970: 0))
    check(s.matches(host: "example.com") && s.matches(host: "www.example.com") && s.matches(host: "app.example.com"), "host and subdomains")
    check(!s.matches(host: "notexample.com") && !s.matches(host: ""), "no lookalikes")
    let w = UserScript(name: "w", match: "*.example.com", trigger: "load", code: "")
    check(w.matches(host: "a.example.com") && w.matches(host: "example.com") && !w.matches(host: "example.org"), "wildcard")
    check(UserScript(name: "all", match: "*", trigger: "x", code: "").trigger == "manual", "unknown trigger → manual")
    check(!s.enabled, "saved off")
    check(!s.isDue(now: Date()), "off scripts never run")
    s.enabled = true
    check(s.isDue(now: Date()), "never ran → due")
    s.lastRun = Date(timeIntervalSince1970: 1000)
    check(!s.isDue(now: Date(timeIntervalSince1970: 1000 + 600)), "10 min later not due")
    check(s.isDue(now: Date(timeIntervalSince1970: 1000 + 900)), "15 min later due")
    eq(s.schedule, "every 15 min")
    eq(UserScript(name: "m", match: "x", trigger: "interval", everyMinutes: 0, code: "").everyMinutes, 1)
    check(TernTools.spec("script_save")?.level == .control && TernTools.spec("script_list")?.level == .read && TernTools.spec("element_info")?.level == .read, "script tools levels")
}

test("certificate exceptions are tied to one certificate") {
    let d = UserDefaults(suiteName: "tern.tests.certs")!
    d.removePersistentDomain(forName: "tern.tests.certs")
    let c = CertExceptions(defaults: d)
    let fp = CertExceptions.fingerprint(Data("cert-a".utf8)), other = CertExceptions.fingerprint(Data("cert-b".utf8))
    eq(fp.count, 64, "sha-256 hex")
    check(!c.allows(host: "git.example.test", fingerprint: fp), "nothing allowed at first")
    c.allow(host: "Git.Example.test", fingerprint: fp)
    check(c.allows(host: "git.example.test", fingerprint: fp), "allowed after Visit anyway (host case ignored)")
    check(!c.allows(host: "git.example.test", fingerprint: other), "a different certificate on the same host is still blocked")
    check(!c.allows(host: "other.example.test", fingerprint: fp), "other hosts are not affected")
    eq(c.hosts, ["git.example.test"])
    check(CertExceptions.isCertError(NSError(domain: NSURLErrorDomain, code: NSURLErrorServerCertificateUntrusted)), "untrusted is a cert error")
    check(!CertExceptions.isCertError(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed)), "a TLS failure without a certificate is not")
    check(CertExceptions.isCertError(NSError(domain: NSURLErrorDomain, code: NSURLErrorSecureConnectionFailed, userInfo: [NSURLErrorFailingURLPeerTrustErrorKey: "trust"])), "-1200 with the server's trust is (how WebKit reports it)")
    c.clear(); check(c.hosts.isEmpty, "clear")
    d.removePersistentDomain(forName: "tern.tests.certs")
}


test("agent: slash commands, folders in messages, CLI tool args, MCP servers") {
    for c in ["/compact", " /context ", "/usage", "/mcp reconnect", "/review-pr 12"] { check(AgentTools.isSlashCommand(c), "slash \(c)") }
    for c in ["/Users/me/code", "hello /compact", "/", "//x", "what is /etc/hosts?"] { check(!AgentTools.isSlashCommand(c), "not slash \(c)") }
    let disk = ["/Users/me/code/app": "dir", "/Users/me/code/app/src/main.swift": "file", "/Users/me/My Project": "dir", "/Users/me": "dir"]
    let k = { (p: String) in disk[p] }
    eq(AgentTools.folders(in: "look at /Users/me/code/app, please", home: "/Users/me", kind: k), ["/Users/me/code/app"])
    eq(AgentTools.folders(in: "explain ~/code/app/src/main.swift.", home: "/Users/me", kind: k), ["/Users/me/code/app/src"])
    eq(AgentTools.folders(in: "folder \"/Users/me/My Project\" and `~/code/app/`", home: "/Users/me", kind: k), ["/Users/me/My Project", "/Users/me/code/app"])
    eq(AgentTools.folders(in: "my home ~ or / or /nope/x or https://x.test/a/b", home: "/Users/me", kind: k), [])
    eq(AgentTools.cliArgs(files: "off", folders: []), ["--tools", ""])
    eq(AgentTools.cliArgs(files: "off", folders: ["/p"]), ["--tools", "Read,Glob,Grep", "--add-dir", "/p"])
    eq(AgentTools.cliArgs(files: "write", folders: []), ["--tools", "Read,Glob,Grep,Edit,Write", "--permission-mode", "acceptEdits"])
    eq(AgentTools.cliArgs(files: "full", folders: ["/p"], allow: ["mcp__tern", "mcp__fs"]), ["--tools", "Read,Glob,Grep,Edit,Write,Bash", "--add-dir", "/p", "--allowedTools", "mcp__tern,mcp__fs,Bash", "--permission-mode", "acceptEdits"])
    eq(AgentTools.cliArgs(files: "off", folders: [], allow: ["mcp__tern"]), ["--tools", "", "--allowedTools", "mcp__tern"])
    eq(AgentTools.cliArgs(files: "off", folders: [], sharedFiles: ["/d/IAM.xlsx"], allow: ["mcp__tern"]), ["--tools", "Read,Glob,Grep", "--allowedTools", "mcp__tern,Read(//d/IAM.xlsx)"])
    check(AgentTools.resumeCommand(dir: "/a", session: "s", mcpConfig: nil, folders: [], sharedFiles: ["/d/x.txt"]).hasSuffix(" --allowedTools 'Read(//d/x.txt)'"), "resume keeps shared files readable")
    let cj = #"{"mcpServers":{"fs":{"command":"npx","args":["x"]},"pelican":{"type":"http","url":"http://127.0.0.1:7429/mcp"}},"projects":{"/p":{"mcpServers":{"local1":{"command":"a"},"fs":{"command":"other"}}}}}"#
    let sv = AgentTools.claudeServers(Data(cj.utf8), folders: ["/p", "/q"])
    eq(sv.keys.sorted(), ["fs", "local1", "pelican"]); eq(sv["fs"]?["command"] as? String, "npx")
    eq(AgentTools.claudeServers(Data("nope".utf8)).count, 0)
    eq(AgentTools.safeName("my server.v2"), "my_server_v2")
    eq(AgentTools.short(950), "950"); eq(AgentTools.short(32_400), "32.4k"); eq(AgentTools.short(1_000_000), "1M"); eq(AgentTools.short(200_000), "200k")
    eq(AgentTools.resumeCommand(dir: "/a b", session: "s1", mcpConfig: "/c.json", folders: ["/it's"]),
       "cd '/a b' && claude --resume 's1' --mcp-config '/c.json' --add-dir '/it'\\''s'")
    let old = try! JSONDecoder().decode(ChatRecord.self, from: Data(#"{"id":"x","title":"t","url":"","host":"","created":0,"updated":0,"messages":[]}"#.utf8))
    check(old.folders == nil, "old chats decode")
}

test("Terminal turns come back to the panel") {
    let l = [
        #"{"type":"user","uuid":"u1","entrypoint":"tern","message":{"role":"user","content":"page… <task>hi</task>"}}"#,
        #"{"type":"assistant","uuid":"a1","entrypoint":"tern","message":{"model":"m","content":[{"type":"text","text":"Hello"}]}}"#,
        #"{"type":"user","uuid":"u2","entrypoint":"cli","isMeta":true,"message":{"content":"Caveat"}}"#,
        #"{"type":"user","uuid":"u3","entrypoint":"cli","message":{"content":"<command-name>/model</command-name>"}}"#,
        #"{"type":"user","uuid":"u4","entrypoint":"cli","message":{"content":"what is your name"}}"#,
        #"{"type":"assistant","uuid":"a2","entrypoint":"cli","message":{"model":"claude-x","content":[{"type":"thinking","thinking":""}]}}"#,
        #"{"type":"assistant","uuid":"a3","entrypoint":"cli","message":{"model":"claude-x","content":[{"type":"tool_use","name":"mcp__tern__page_read","input":{}}]}}"#,
        #"{"type":"user","uuid":"u5","entrypoint":"cli","message":{"content":[{"type":"tool_result","content":"x"}]}}"#,
        #"{"type":"assistant","uuid":"a4","entrypoint":"cli","message":{"model":"claude-x","content":[{"type":"text","text":"I am Claude"}]}}"#,
        #"{"type":"last-prompt","uuid":"x9"}"#,
    ].joined(separator: "\n")
    let r = TerminalTurns.parse(l, after: "a1")
    eq(r.messages.map { $0.role }, ["user", "assistant"])
    eq(r.messages.first?.text, "what is your name"); eq(r.messages.last?.text, "I am Claude")
    eq(r.messages.last?.tools ?? [], ["page_read"]); eq(r.messages.last?.model, "claude-x"); eq(r.mark, "x9")
    check(TerminalTurns.parse(l, after: "x9").messages.isEmpty, "nothing new after the mark")
    eq(TerminalTurns.transcript(home: "/h", dir: "/Users/a/Library/Application Support/Tern/agent", session: "s"),
       "/h/.claude/projects/-Users-a-Library-Application-Support-Tern-agent/s.jsonl")
}

// upload_file only hands media/documents to pages
check(TernTools.uploadProblem("/etc/hosts") != nil, "upload: no extension refused")
check(TernTools.uploadProblem(NSHomeDirectory() + "/.ssh/id_rsa.pdf")?.contains("hidden") == true, "upload: hidden folder refused")
check(TernTools.uploadProblem("relative.mp4") != nil, "upload: relative refused")
check(TernTools.uploadProblem("/no/such/file.mp4")?.contains("no such") == true, "upload: missing file")
check(TernTools.spec("handle_dialog")?.level == .control, "handle_dialog is a control tool")
check(TernTools.spec("fill_form")?.level == .control && TernTools.spec("page_extract")?.level == .read && TernTools.spec("page_requests")?.level == .read, "form, extract, requests levels")
check(TernTools.all.allSatisfy { JSONSerialization.isValidJSONObject($0.schema) }, "tool schemas are JSON")
check(TernTools.fieldsSummary(["fields": [["ref": "e1", "value": "Ann"], ["ref": "e2", "value": "true"]]]) == "e1 = “Ann”\ne2 = “true”", "fill_form question shows the values")

// downloads
eq(DownloadText.bytes(512), "512 bytes"); eq(DownloadText.bytes(48_200), "48 KB"); eq(DownloadText.bytes(4_100_000), "4.1 MB"); eq(DownloadText.bytes(80_000_000), "80 MB"); eq(DownloadText.bytes(999_900), "1.0 MB"); eq(DownloadText.bytes(2_340_000_000), "2.34 GB")
eq(DownloadText.running(got: 0, total: 0, speed: 0), "Starting…")
eq(DownloadText.running(got: 12_000_000, total: 80_000_000, speed: 4_000_000), "12 MB of 80 MB · 4.0 MB/s · 17 s left")
eq(DownloadText.running(got: 12_000_000, total: -1, speed: 4_000_000), "12 MB · 4.0 MB/s")
eq(DownloadText.left(61), "2 min left"); eq(DownloadText.left(7200), "2.0 h left")
check(DownloadText.fraction([(5, 0)]) == nil, "no size known"); check(DownloadText.fraction([(25, 100), (75, 100), (9, 0)]) == 0.5, "sizes added up")
check(DownloadText.problem(status: 404, disposition: nil) != nil, "404 is not a file"); check(DownloadText.problem(status: 200, disposition: nil) == nil, "200 is fine")
check(DownloadText.problem(status: 500, disposition: "attachment; filename=a") == nil, "attachment is a file whatever the status")
check(DownloadText.isAttachment(" Attachment; filename=x"), "attachment"); check(!DownloadText.isAttachment("inline"), "inline"); check(!DownloadText.isAttachment(nil), "no header")
let kept = DownloadText.restored([SavedDownload(name: "a", state: .running), SavedDownload(name: "b", state: .done)])
eq(kept.map { $0.state }, [.failed, .done])
print("\n\(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
