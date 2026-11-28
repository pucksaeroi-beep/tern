import AppKit
import WebKit

extension Notification.Name { static let ternScripts = Notification.Name("tern.scripts") }

/// Automation scripts: saved in scripts.json, written by the agent, switched on by the user.
/// Interval scripts run on every open (non-private) tab of their site; load scripts run when a page of the site finishes loading.
final class Scripts {
    static let shared = Scripts()
    private(set) var all: [UserScript] = []
    weak var app: AppDelegate?
    private var timer: Timer?
    private var url: URL { Store.shared.dir.appendingPathComponent("scripts.json") }

    private init() { all = Store.read([UserScript].self, url) ?? [] }

    func start(_ app: AppDelegate) {
        self.app = app
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func save() { Store.shared.write(all, "scripts.json"); NotificationCenter.default.post(name: .ternScripts, object: nil) }

    func get(_ id: String) -> UserScript? { all.first { $0.id == id } }

    @discardableResult
    func upsert(_ s: UserScript) -> UserScript {
        var s = s
        if let i = all.firstIndex(where: { $0.id == s.id }) {
            s.created = all[i].created; s.runs = all[i].runs
            s.enabled = all[i].enabled && all[i].code == s.code   // changed code must be switched on again
            all[i] = s
        } else { all.append(s) }
        save(); return s
    }

    func setEnabled(_ id: String, _ on: Bool) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].enabled = on
        if on { all[i].lastRun = nil }   // run soon after switching on
        save()
        if on { tick() }
    }

    func delete(_ id: String) { all.removeAll { $0.id == id }; save() }

    /// Tabs of a script's site (never private ones).
    func tabs(for s: UserScript) -> [Tab] {
        (app?.allTabs(includePrivate: false) ?? []).filter { s.matches(host: $0.url?.host ?? "") }
    }

    /// A tab with a switched-on script stays awake so the script can keep running.
    func keepsAwake(_ t: Tab) -> Bool {
        guard !t.isPrivate, let h = t.url?.host else { return false }
        return all.contains { $0.enabled && $0.trigger == "interval" && $0.matches(host: h) }
    }

    private func tick() {
        let now = Date()
        for s in all where s.isDue(now: now) {
            let ts = tabs(for: s)
            if ts.isEmpty { record(s.id, "waiting — no open tab of \(s.match)", ran: false); continue }
            for t in ts { run(s, in: t) }
        }
    }

    /// Called when a tab finishes loading a page.
    func pageLoaded(_ t: Tab) {
        guard !t.isPrivate, let h = t.url?.host else { return }
        for s in all where s.enabled && s.trigger == "load" && s.matches(host: h) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.run(s, in: t) }
        }
    }

    func runNow(_ id: String, done: ((String) -> Void)? = nil) {
        guard let s = get(id) else { done?("Script not found"); return }
        let ts = tabs(for: s)
        guard !ts.isEmpty else { let m = "Open a tab of \(s.match) first."; record(id, m, ran: false); done?(m); return }
        let front = app?.frontBrowser(includePrivate: false)?.current
        let t = ts.first { $0 === front } ?? ts[0]
        run(s, in: t, done: done)
    }

    private func run(_ s: UserScript, in t: Tab, done: ((String) -> Void)? = nil) {
        if let i = all.firstIndex(where: { $0.id == s.id }) { all[i].lastRun = Date() }
        let wv = t.ensureWebView()
        t.whenLoaded(timeout: 15) { _ in
            let body = "const tern = window.__tern ? window.__tern.kit() : null; if (!tern) throw new Error('Page is still loading');\n"
                + "const __r = await (async () => {\n\(s.code)\n})();\n"
                + "return [__r === undefined ? '' : String(__r), tern.logs.join(' · ')].filter(Boolean).join(' — ');"
            wv.callAsyncJavaScript(body, arguments: [:], in: nil, in: Web.shared.world) { [weak self] r in
                let msg: String
                switch r {
                case .success(let v): let s = "\(v ?? "")"; msg = s.isEmpty || s == "<null>" ? "ok" : String(s.prefix(300))
                case .failure(let e): msg = "error: " + Web.jsError(e).localizedDescription
                }
                self?.record(s.id, "\(t.host): \(msg)", ran: true)
                done?(msg)
            }
        }
    }

    private func record(_ id: String, _ msg: String, ran: Bool) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].lastResult = msg
        if ran { all[i].runs += 1; all[i].lastRun = Date() }
        save()
    }

    func payload() -> [[String: Any]] {
        all.map { s in
            var d: [String: Any] = ["id": s.id, "name": s.name, "about": s.about, "match": s.match, "trigger": s.trigger, "every": s.everyMinutes,
                                    "schedule": s.schedule, "enabled": s.enabled, "code": s.code, "runs": s.runs, "open": !tabs(for: s).isEmpty]
            if let l = s.lastRun { d["lastRun"] = l.timeIntervalSince1970 }
            if let r = s.lastResult { d["lastResult"] = r }
            return d
        }
    }

    func listText() -> String {
        if all.isEmpty { return "No scripts yet." }
        return all.map { "\($0.id) \($0.enabled ? "ON " : "off") \($0.name) — \($0.match), \($0.schedule)\($0.lastResult.map { " · last: \($0)" } ?? "")" }.joined(separator: "\n")
    }
}
