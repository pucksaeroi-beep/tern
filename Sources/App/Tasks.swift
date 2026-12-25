import AppKit
import WebKit

/// Memory and processor use of each tab's web process, read from the kernel (no permissions needed for one's own processes).
enum Usage {
    struct Sample { var memory: UInt64 = 0, cpu: UInt64 = 0 }
    private static let toNanos: Double = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return Double(t.numer) / Double(t.denom) }()

    static func sample(_ pid: pid_t) -> Sample? {
        guard pid > 0 else { return nil }
        var i = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &i) { p in p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        guard r == 0 else { return nil }
        return Sample(memory: i.ri_phys_footprint, cpu: UInt64(Double(i.ri_user_time + i.ri_system_time) * toNanos))
    }
}

/// ⌥⌘T: what every tab costs, with buttons to put it to sleep.
final class TaskManager: NSWindowController, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    unowned let app: AppDelegate
    private struct Row { var title: String, icon: NSImage?, pid: pid_t, memory: UInt64? = nil, cpu: Double? = nil, tab: Tab? = nil, shared = false }
    private var rows: [Row] = []
    private var last: [pid_t: (cpu: UInt64, at: Double)] = [:]
    private let table = NSTableView(), total = label("", size: 12, color: .secondaryLabelColor)
    private let sleepBtn = NSButton(title: "Sleep Tab", target: nil, action: nil), closeBtn = NSButton(title: "Close Tab", target: nil, action: nil)
    private let free = NSButton(title: "Free Memory Now", target: nil, action: nil)
    private var timer: Timer?

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 420), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Task Manager"; w.isReleasedWhenClosed = false; w.minSize = NSSize(width: 480, height: 260)
        super.init(window: w)
        w.delegate = self
        let v = NSView(frame: w.contentLayoutRect); w.contentView = v
        for (id, t, width) in [("tab", "Tab", 360.0), ("mem", "Memory", 90), ("cpu", "CPU", 70)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id)); c.title = t; c.width = CGFloat(width)
            c.resizingMask = id == "tab" ? .autoresizingMask : []
            if id != "tab" { c.headerCell.alignment = .right }
            table.addTableColumn(c)
        }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.rowHeight = 28; table.style = .plain; table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(reveal)
        let sc = NSScrollView(frame: NSRect(x: 0, y: 48, width: v.bounds.width, height: v.bounds.height - 48))
        sc.documentView = table; sc.hasVerticalScroller = true; sc.autoresizingMask = [.width, .height]
        for (b, a) in [(sleepBtn, #selector(sleepTab)), (closeBtn, #selector(closeTab)), (free, #selector(freeNow))] { b.target = self; b.action = a; b.bezelStyle = .rounded; b.sizeToFit() }
        free.toolTip = "Puts every background tab to sleep. They reload when you open them."
        var x = v.bounds.width - 12
        for b in [free, sleepBtn, closeBtn] { x -= b.frame.width; b.setFrameOrigin(NSPoint(x: x, y: 9)); b.autoresizingMask = .minXMargin; x -= 6 }
        total.frame = NSRect(x: 16, y: 16, width: max(60, x - 20), height: 16); total.autoresizingMask = .width
        [sc, total, sleepBtn, closeBtn, free].forEach(v.addSubview)
        w.center()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() {
        last = [:]; refresh()
        showWindow(nil); window?.makeKeyAndOrderFront(nil)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
    }
    func windowWillClose(_ n: Notification) { timer?.invalidate(); timer = nil }

    private func measure(_ pid: pid_t) -> (UInt64, Double?)? {
        guard let s = Usage.sample(pid) else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        defer { last[pid] = (s.cpu, now) }
        // The same process twice in one pass (tabs that share one) must not reset the clock.
        guard let l = last[pid], now - l.at > 0.5, s.cpu >= l.cpu else { return (s.memory, nil) }
        return (s.memory, Double(s.cpu - l.cpu) / 1e9 / (now - l.at) * 100)
    }

    func refresh() {
        let keep = selected?.tab
        var out: [Row] = [], sum: UInt64 = 0, seen: [pid_t: Int] = [:], asleep = 0
        for t in app.allTabs(includePrivate: true) {
            guard let w = t.webView else { asleep += 1; continue }
            let pid = Private.pid(w, "_webProcessIdentifier")
            var r = Row(title: t.displayTitle, icon: t.favicon ?? (t.url?.scheme == "tern" ? NSApp.applicationIconImage : Favicons.placeholder(t.displayTitle)), pid: pid, tab: t)
            if seen[pid] != nil { r.shared = true } else if let (m, c) = measure(pid) { r.memory = m; r.cpu = c; sum += m; seen[pid] = 1 }
            out.append(r)
        }
        out.sort { ($0.memory ?? 0) > ($1.memory ?? 0) }
        let sel = NSSelectorFromString("_networkProcessIdentifier")
        var parts: [(String, pid_t)] = [("Tern itself", getpid()), ("Graphics & video", Private.pid(Web.shared.pool, "_gpuProcessIdentifier"))]
        if WKWebsiteDataStore.default().responds(to: sel) { parts.append(("Network", Private.pid(WKWebsiteDataStore.default(), "_networkProcessIdentifier"))) }
        for (n, p) in parts { if let (m, c) = measure(p) { sum += m; out.append(Row(title: n, icon: n == "Tern itself" ? NSApp.applicationIconImage : sym(n == "Network" ? "network" : "display", 13), pid: p, memory: m, cpu: c)) } }
        rows = out
        table.reloadData()
        if let k = keep, let i = rows.firstIndex(where: { $0.tab === k }) { table.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        total.stringValue = "\(MemoryText.of(sum)) in all" + (asleep > 0 ? " · \(asleep) asleep" : "")
        updateButtons()
    }

    private var selected: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }
    private func updateButtons() {
        let t = selected?.tab
        closeBtn.isEnabled = t != nil
        sleepBtn.isEnabled = t.map { !($0.owner?.isShown($0) ?? true) && !$0.recording && $0.owner?.isPopup == false } ?? false
    }

    @objc private func reveal() { if let t = selected?.tab { app.reveal(t) } }
    @objc private func sleepTab() { if let t = selected?.tab, t.owner?.isShown(t) == false { t.sleep(); t.owner?.tabChanged(t); refresh() } }
    @objc private func closeTab() { if let t = selected?.tab { t.owner?.close(t); refresh() } }
    @objc func freeNow() {
        let n = app.sleepBackgroundTabs()
        Web.shared.dropWarmTab()
        refresh()
        total.stringValue = n == 0 ? "No background tab to put to sleep" : "\(n) tab\(n == 1 ? "" : "s") put to sleep"
    }

    func tableViewSelectionDidChange(_ n: Notification) { updateButtons() }
    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let id = c?.identifier.rawValue, let w = c?.width else { return nil }
        let r = rows[row], v = NSTableCellView()
        if id == "tab" {
            let i = NSImageView(); i.image = r.icon; i.imageScaling = .scaleProportionallyUpOrDown; i.contentTintColor = .secondaryLabelColor
            i.frame = NSRect(x: 10, y: 6, width: 16, height: 16)
            let l = label(r.title, size: 13, color: r.tab == nil ? .secondaryLabelColor : .labelColor)
            l.frame = NSRect(x: 34, y: 5, width: w - 38, height: 18); l.autoresizingMask = .width
            v.addSubview(i); v.addSubview(l)
        } else {
            let s = id == "mem" ? (r.shared ? "shared" : r.memory.map(MemoryText.of) ?? "–") : (r.shared ? "" : r.cpu.map { String(format: "%.1f%%", $0) } ?? "–")
            let l = label(s, size: 12, color: r.shared ? .tertiaryLabelColor : .labelColor)
            l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            l.alignment = .right; l.frame = NSRect(x: 0, y: 6, width: w - 6, height: 16)
            if r.shared { l.toolTip = "Runs in the same process as another tab of this site; counted there" }
            v.addSubview(l)
        }
        return v
    }
}
