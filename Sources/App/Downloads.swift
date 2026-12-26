import AppKit
import UniformTypeIdentifiers
import WebKit

final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()

    final class Item {
        var d: SavedDownload
        let isPrivate: Bool
        /// Only while it runs.
        var download: WKDownload?
        var request: URLRequest?
        var got: Int64 = 0, total: Int64 = 0, speed = 0.0
        fileprivate var last: (bytes: Int64, at: Double)?
        init(_ d: SavedDownload, isPrivate: Bool) { self.d = d; self.isPrivate = isPrivate }
        var running: Bool { d.state == .running }
        var file: URL? { d.path.map { URL(fileURLWithPath: $0) } }
        var exists: Bool { d.path.map(FileManager.default.fileExists(atPath:)) ?? false }
        /// Files a page made itself (blob:, data:) can only come from that page again.
        var canRetry: Bool { retryRequest != nil }
        var retryRequest: URLRequest? {
            if let r = request, ["http", "https"].contains(r.url?.scheme ?? "") { return r }
            guard let u = d.url.flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme ?? "") else { return nil }
            return URLRequest(url: u)
        }
    }

    private var items: [Item]
    private var map: [ObjectIdentifier: Item] = [:]
    private var timer: Timer?
    /// A page to restart a download from when no tab can do it.
    private var helper: WKWebView?
    private let file = "downloads.json"

    private override init() {
        items = DownloadText.restored(Store.read([SavedDownload].self, Store.shared.dir.appendingPathComponent(file)) ?? []).map { Item($0, isPrivate: false) }
        super.init()
    }

    /// Private windows only see their own downloads, and the other way round.
    func items(isPrivate: Bool) -> [Item] { items.filter { $0.isPrivate == isPrivate } }
    func running(isPrivate: Bool? = nil) -> [Item] { items.filter { $0.running && (isPrivate == nil || $0.isPrivate == isPrivate) } }

    // MARK: life of a download

    func track(_ d: WKDownload, from tab: Tab?) {
        track(d, isPrivate: tab?.isPrivate ?? false, window: tab?.owner)
        if let t = tab { t.owner?.closeIfOnlyDownload(t) }
    }

    private func track(_ d: WKDownload, isPrivate: Bool, window: BrowserWindowController?) {
        d.delegate = self
        let r = d.originalRequest, u = r?.url
        let web = ["http", "https"].contains(u?.scheme ?? "")
        let name = web || u?.isFileURL == true ? u?.lastPathComponent ?? "" : ""
        let it = Item(SavedDownload(name: name.isEmpty || name == "/" ? "Download" : name, url: web && (r?.httpMethod ?? "GET") == "GET" ? u?.absoluteString : nil), isPrivate: isPrivate)
        it.download = d; it.request = r
        map[ObjectIdentifier(d)] = it
        insert(it)
        tick()
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() } }
        announce(it, window)
    }

    private func insert(_ it: Item) {
        items.insert(it, at: 0)
        while items.count > DownloadText.keep, let i = items.lastIndex(where: { !$0.running }) { items.remove(at: i) }
        changed()
    }

    private func changed() {
        Store.shared.write(items.filter { !$0.isPrivate }.map { $0.d }, file)
        NotificationCenter.default.post(name: .ternDownloads, object: nil)
    }

    /// Reads the byte counts of what is running; windows redraw from that.
    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        for it in items where it.running {
            guard let p = it.download?.progress else { continue }
            it.got = max(it.got, p.completedUnitCount); it.total = max(0, p.totalUnitCount)
            if let l = it.last {
                guard now - l.at >= 0.9 else { continue }
                let s = Double(it.got - l.bytes) / (now - l.at)
                it.speed = it.speed == 0 ? s : it.speed * 0.6 + s * 0.4
            }
            it.last = (it.got, now)
        }
        if running().isEmpty { timer?.invalidate(); timer = nil }
        NotificationCenter.default.post(name: .ternDownloads, object: nil)
    }

    private func announce(_ it: Item, _ window: BrowserWindowController?) {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        let w = window.flatMap { $0.isPopup ? nil : $0 } ?? ([app.frontBrowser(includePrivate: true)].compactMap { $0 } + app.browsers).first { $0.isPrivate == it.isPrivate && !$0.isPopup }
        w?.downloadsPanel.announce()
    }

    /// Takes the finished download out of `map`; nil when it was canceled meanwhile.
    private func end(_ d: WKDownload, _ s: SavedDownload.State, _ note: String? = nil) -> Item? {
        guard let it = map.removeValue(forKey: ObjectIdentifier(d)) else { return nil }
        it.got = max(it.got, d.progress.completedUnitCount)
        end(it, s, note)
        return it
    }
    private func end(_ it: Item, _ s: SavedDownload.State, _ note: String? = nil) {
        it.download = nil; it.speed = 0
        it.d.state = s; it.d.note = note
        if s == .done {
            let size = it.file.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? NSNumber }?.int64Value
            it.d.size = size ?? it.got
        } else if let f = it.file {
            // Half a file under its final name looks like a good one.
            try? FileManager.default.removeItem(at: f)
            it.d.path = nil
        }
        changed()
    }

    func download(_ d: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard let it = map[ObjectIdentifier(d)] else { return completionHandler(nil) }
        if let h = response as? HTTPURLResponse, let p = DownloadText.problem(status: h.statusCode, disposition: h.value(forHTTPHeaderField: "Content-Disposition")) {
            _ = end(d, .failed, p)
            return completionHandler(nil)
        }
        let u = freeName(suggestedFilename)
        it.d.name = u.lastPathComponent; it.d.path = u.path
        changed()
        completionHandler(u)
    }

    /// Two downloads of the same name at once: the first file may not be on disk yet.
    private func freeName(_ name: String) -> URL {
        let dir = Store.shared.downloads, clean = name.isEmpty ? "download" : name
        let taken = Set(items.filter { $0.running }.compactMap { $0.d.path })
        var u = Store.shared.unique(clean, in: dir), i = 2
        let base = (clean as NSString).deletingPathExtension, ext = (clean as NSString).pathExtension
        while taken.contains(u.path) || FileManager.default.fileExists(atPath: u.path) {
            u = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(i))" : "\(base) (\(i)).\(ext)"); i += 1
        }
        return u
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let it = end(d, .done) else { return }
        finished(it)
    }
    private func finished(_ it: Item) {
        // Makes the Downloads stack in the Dock bounce.
        if let p = it.d.path { DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: p) }
    }

    func download(_ d: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        _ = end(d, .failed, Downloads.folderProblem() ?? error.localizedDescription)
    }

    /// The same choices as for pages: a certificate the user accepted for this site is also good for its files.
    func download(_ d: WKDownload, didReceive ch: URLAuthenticationChallenge, completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard ch.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = ch.protectionSpace.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
        let host = ch.protectionSpace.host.lowercased()
        DispatchQueue.global(qos: .userInitiated).async {
            let fp = SecTrustEvaluateWithError(trust, nil) ? nil : Tab.leafFingerprint(trust)
            DispatchQueue.main.async {
                if let fp = fp, CertExceptions.shared.allows(host: host, fingerprint: fp) { completionHandler(.useCredential, URLCredential(trust: trust)) }
                else { completionHandler(.performDefaultHandling, nil) }
            }
        }
    }

    /// Why nothing can be saved in the downloads folder (no permission, disk not connected), or nil.
    static func folderProblem() -> String? {
        let dir = Store.shared.downloads, probe = dir.appendingPathComponent(".tern-\(UUID().uuidString)")
        do { try Data().write(to: probe); try? FileManager.default.removeItem(at: probe); return nil }
        catch { return "Tern can't save in \((dir.path as NSString).abbreviatingWithTildeInPath). Allow it in System Settings → Privacy & Security → Files and Folders" }
    }

    /// A file WebKit already has in memory (the save button on a PDF).
    func save(_ data: Data, name: String, url: URL?, from tab: Tab?) {
        let u = freeName(name)
        let web = ["http", "https"].contains(url?.scheme ?? "")
        let it = Item(SavedDownload(name: u.lastPathComponent, path: u.path, url: web ? url?.absoluteString : nil, size: Int64(data.count), state: .done), isPrivate: tab?.isPrivate ?? false)
        do { try data.write(to: u, options: .withoutOverwriting) }
        catch { it.d.state = .failed; it.d.path = nil; it.d.note = Downloads.folderProblem() ?? error.localizedDescription }
        insert(it)
        if it.d.state == .done { finished(it) }
        announce(it, tab?.owner)
    }

    // MARK: what the list can do

    func cancel(_ it: Item) {
        guard it.running, let d = it.download else { return }
        map.removeValue(forKey: ObjectIdentifier(d))
        // WebKit may still be writing; the half file goes once it has stopped.
        let f = it.file
        d.cancel { _ in if let f = f { try? FileManager.default.removeItem(at: f) } }
        end(it, .canceled)
    }

    func retry(_ it: Item, in w: BrowserWindowController?) {
        guard let r = it.retryRequest else { return }
        var wv = w?.current?.webView
        if wv == nil { helper = WKWebView(frame: .zero, configuration: Web.shared.configuration(isPrivate: it.isPrivate)); wv = helper }
        items.removeAll { $0 === it }
        wv?.startDownload(using: r) { [weak self, weak w] d in self?.track(d, isPrivate: it.isPrivate, window: w) }
        changed()
    }

    func remove(_ it: Item) { guard !it.running else { return }; items.removeAll { $0 === it }; changed() }
    func clearFinished(isPrivate: Bool) { items.removeAll { !$0.running && $0.isPrivate == isPrivate }; changed() }
    func dropPrivate() { items.removeAll { $0.isPrivate && !$0.running }; changed() }
    /// Tern quits: what isn't finished is taken off the disk and shows up as stopped next time.
    func stopAll() {
        for it in running() { it.download?.cancel { _ in }; if let f = it.file { try? FileManager.default.removeItem(at: f) }; it.d.path = nil }
        changed()
    }

    static func reveal(_ it: Item) {
        guard let f = it.file, it.exists else { NSWorkspace.shared.open(Store.shared.downloads); return }
        NSWorkspace.shared.activateFileViewerSelecting([f])
    }
}

// MARK: - toolbar button

/// The toolbar's downloads button: a ring fills up while something downloads, and it stays colored until the list was opened.
final class DownloadsButton: HoverButton {
    enum Look: Equatable { case idle, running(Double?), done, failed }
    var look = Look.idle { didSet { if look != oldValue { update() } } }
    private var spin: Timer?
    private var angle: CGFloat = 0

    private func update() {
        var turning = false
        switch look {
        case .idle: image = sym("arrow.down.circle", 15); contentTintColor = .secondaryLabelColor
        case .running(let f): image = sym("arrow.down", 9, .bold); contentTintColor = .controlAccentColor; turning = f == nil
        case .done: image = sym("arrow.down.circle.fill", 15); contentTintColor = .controlAccentColor
        case .failed: image = sym("exclamationmark.circle.fill", 15); contentTintColor = .systemRed
        }
        if turning, spin == nil { spin = Timer.scheduledTimer(withTimeInterval: 1 / 20, repeats: true) { [weak self] _ in self?.angle -= 14; self?.needsDisplay = true } }
        if !turning { spin?.invalidate(); spin = nil }
        needsDisplay = true
    }

    override func draw(_ r: NSRect) {
        super.draw(r)
        guard case .running(let f) = look else { return }
        let c = NSPoint(x: bounds.midX, y: bounds.midY)
        func arc(_ from: CGFloat, _ to: CGFloat, _ color: NSColor) {
            let p = NSBezierPath()
            // The button's own drawing is flipped, so clockwise on screen is counter-clockwise here.
            p.appendArc(withCenter: c, radius: 8.5, startAngle: from, endAngle: to, clockwise: !isFlipped)
            p.lineWidth = 2; p.lineCapStyle = .round
            color.setStroke(); p.stroke()
        }
        arc(0, 359.9 * (isFlipped ? 1 : -1), NSColor.labelColor.withAlphaComponent(0.15))
        let top: CGFloat = isFlipped ? -90 : 90, way: CGFloat = isFlipped ? 1 : -1
        if let f = f { if f > 0.005 { arc(top, top + way * CGFloat(min(f, 0.999)) * 360, .controlAccentColor) } }
        else { arc(top - way * angle, top - way * angle + way * 90, .controlAccentColor) }
    }
}

// MARK: - the list

/// Opens from the toolbar button, and by itself when a download starts.
final class DownloadsPanel: NSViewController, NSPopoverDelegate {
    static let width: CGFloat = 380
    private weak var browser: BrowserWindowController?
    let popover = NSPopover()
    private let scroll = NSScrollView(), doc = FlippedView()
    private let head = label("Downloads", size: 14, weight: .semibold)
    private let hint = label("Click a file to show it in Finder", size: 11, color: .secondaryLabelColor)
    private let empty = label("Nothing downloaded yet", size: 12.5, color: .secondaryLabelColor)
    private let clear = NSButton(title: "Clear List", target: nil, action: nil), folder = NSButton(title: "Open Folder", target: nil, action: nil)
    private(set) var rows: [DownloadRow] = []
    /// Opened by itself: closes again a few seconds after the last download ended, unless the pointer is on it.
    private var auto = false
    private var closing: DispatchWorkItem?
    private var closedAt = 0.0
    /// Something ended since the list was last open.
    private var news: DownloadsButton.Look = .idle
    private var known: [String: SavedDownload.State] = [:]

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.contentViewController = self
        popover.delegate = self
        for it in items { known[it.d.id] = it.d.state }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var items: [Downloads.Item] { Downloads.shared.items(isPrivate: browser?.isPrivate ?? false) }

    override func loadView() {
        let W = DownloadsPanel.width
        let v = NSView(frame: NSRect(x: 0, y: 0, width: W, height: 200))
        for (b, a) in [(clear, #selector(clearList)), (folder, #selector(openFolder))] { b.target = self; b.action = a; b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11); b.sizeToFit() }
        clear.toolTip = "Empties this list. The files stay where they are."
        scroll.documentView = doc; scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers = true
        [head, hint, clear, folder, scroll, empty].forEach(v.addSubview)
        view = v
        reload()
    }

    func toggle(from b: NSView) {
        if popover.isShown { popover.performClose(nil); return }
        // The click that closed the popover is the same one that arrives here.
        guard ProcessInfo.processInfo.systemUptime - closedAt > 0.25 else { return }
        auto = false
        open(from: b)
    }
    private func open(from b: NSView) {
        news = .idle
        reload()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
        refresh()
    }

    func announce() {
        guard let b = browser?.toolbar.downloads, browser?.window?.isVisible == true, browser?.window?.isMiniaturized == false else { return }
        browser?.showDownloadsButton()
        if !popover.isShown { auto = true; open(from: b) } else { refresh() }
        closeSoon()
    }

    private func closeSoon() {
        closing?.cancel()
        guard auto, popover.isShown else { return }
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, self.auto, self.popover.isShown else { return }
            let over = self.view.window.map { $0.frame.contains(NSEvent.mouseLocation) } ?? false
            if over || self.items.contains(where: { $0.running }) { return self.closeSoon() }
            self.popover.performClose(nil)
        }
        closing = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: w)
    }
    func popoverDidClose(_ n: Notification) { closedAt = ProcessInfo.processInfo.systemUptime; closing?.cancel(); auto = false; refresh() }

    /// Called for every change and four times a second while something runs.
    func refresh() {
        let l = items, open = popover.isShown
        for it in l where known[it.d.id] != it.d.state {
            if !open, it.d.state == .done, news != .failed { news = .done }
            if !open, it.d.state == .failed, known[it.d.id] != nil { news = .failed }
            known[it.d.id] = it.d.state
        }
        let run = l.filter { $0.running }
        let b = browser?.toolbar.downloads
        b?.look = run.isEmpty ? (l.isEmpty ? .idle : news) : .running(DownloadText.fraction(run.map { ($0.got, $0.total) }))
        b?.toolTip = run.isEmpty ? "Downloads (⌥⌘L)" : run.count == 1 ? "\(run[0].d.name): \(DownloadText.running(got: run[0].got, total: run[0].total, speed: run[0].speed))" : "\(run.count) downloads running"
        guard open, isViewLoaded else { return }
        if rows.map({ $0.item.d.id }) != l.map({ $0.d.id }) { reload() } else { rows.forEach { $0.update() } }
        clear.isHidden = !l.contains { !$0.running }
    }

    func reload() {
        guard isViewLoaded else { return }
        let l = items, W = DownloadsPanel.width, rowH = DownloadRow.height
        var old: [String: DownloadRow] = [:]
        rows.forEach { old[$0.item.d.id] = $0 }
        rows = l.map { old.removeValue(forKey: $0.d.id) ?? DownloadRow($0, panel: self) }
        old.values.forEach { $0.removeFromSuperview() }
        let listH = CGFloat(l.count) * rowH
        doc.frame = NSRect(x: 0, y: 0, width: W, height: listH)
        for (i, r) in rows.enumerated() {
            if r.superview == nil { doc.addSubview(r) }
            r.frame = NSRect(x: 8, y: CGFloat(i) * rowH, width: W - 16, height: rowH)
            r.update()
        }
        let shown = l.isEmpty ? 56 : min(listH, rowH * 6.5), H = 58 + shown + 8
        popover.contentSize = NSSize(width: W, height: H)
        view.setFrameSize(NSSize(width: W, height: H))
        head.frame = NSRect(x: 16, y: H - 32, width: 150, height: 19)
        hint.frame = NSRect(x: 16, y: H - 48, width: 200, height: 15); hint.isHidden = l.isEmpty
        folder.setFrameOrigin(NSPoint(x: W - 14 - folder.frame.width, y: H - 41))
        clear.setFrameOrigin(NSPoint(x: folder.frame.minX - 6 - clear.frame.width, y: H - 41)); clear.isHidden = !l.contains { !$0.running }
        scroll.frame = NSRect(x: 0, y: 8, width: W, height: shown); scroll.isHidden = l.isEmpty
        empty.isHidden = !l.isEmpty; empty.sizeToFit(); empty.setFrameOrigin(NSPoint(x: (W - empty.frame.width) / 2, y: 32))
    }

    @objc private func clearList() { Downloads.shared.clearFinished(isPrivate: browser?.isPrivate ?? false) }
    @objc private func openFolder() { NSWorkspace.shared.open(Store.shared.downloads); popover.performClose(nil) }

    func act(_ it: Downloads.Item) { if it.d.state == .done { Downloads.reveal(it); popover.performClose(nil) } }
    func open(_ it: Downloads.Item) { if let f = it.file, it.exists { NSWorkspace.shared.open(f); popover.performClose(nil) } }
    func retry(_ it: Downloads.Item) { Downloads.shared.retry(it, in: browser) }
}

/// NSProgressIndicator lags behind when it is updated this often.
final class DownloadBar: NSView {
    /// nil: the size isn't known, so a piece runs along.
    var value: Double? = 0 { didSet { if value != oldValue { needsDisplay = true }; run() } }
    override var isHidden: Bool { didSet { run() } }
    override func viewDidMoveToWindow() { run() }
    private var timer: Timer?
    private func run() {
        let on = value == nil && !isHidden && window != nil
        if on, timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 1 / 30, repeats: true) { [weak self] _ in self?.needsDisplay = true } }
        if !on { timer?.invalidate(); timer = nil }
    }
    override func draw(_ r: NSRect) {
        let b = bounds, all = NSBezierPath(roundedRect: b, xRadius: 2, yRadius: 2)
        NSColor.labelColor.withAlphaComponent(0.14).setFill(); all.fill()
        all.addClip()
        NSColor.controlAccentColor.setFill()
        var f = b
        if let v = value { f.size.width = v > 0 ? max(4, b.width * CGFloat(min(1, v))) : 0 }
        else {
            f.size.width = b.width * 0.3
            f.origin.x = CGFloat((ProcessInfo.processInfo.systemUptime / 1.4).truncatingRemainder(dividingBy: 1)) * (b.width + f.width) - f.width
        }
        NSBezierPath(roundedRect: f, xRadius: 2, yRadius: 2).fill()
    }
}

/// One file: click it to see it in Finder. Buttons on the right: open or show, cancel, try again.
final class DownloadRow: NSView {
    static let height: CGFloat = 54
    let item: Downloads.Item
    private weak var panel: DownloadsPanel?
    private let icon = NSImageView(), name: NSTextField, info = label("", size: 11, color: .secondaryLabelColor)
    private let bar = DownloadBar()
    private let first: NSButton, second: NSButton
    private var hover = false { didSet { needsDisplay = true } }
    private var iconFor = ""

    init(_ it: Downloads.Item, panel: DownloadsPanel) {
        item = it; self.panel = panel
        name = label(it.d.name, size: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        first = iconButton("folder", "Show in Finder", nil, #selector(tapFirst), size: 14)
        second = iconButton("arrow.up.forward.app", "Open", nil, #selector(tapSecond), size: 13)
        super.init(frame: .zero)
        first.target = self; second.target = self
        icon.imageScaling = .scaleProportionallyUpOrDown
        info.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        [icon, name, info, bar, first, second].forEach(addSubview)
        setAccessibilityElement(true); setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    private static let time: DateFormatter = { let f = DateFormatter(); f.dateStyle = .short; f.timeStyle = .short; f.doesRelativeDateFormatting = true; return f }()
    var line: String { info.stringValue }

    func update() {
        let d = item.d, here = d.state == .done && item.exists
        if name.stringValue != d.name { name.stringValue = d.name }
        let k = "\(d.name)|\(here)"
        if iconFor != k {
            iconFor = k
            icon.image = here ? NSWorkspace.shared.icon(forFile: d.path!) : NSWorkspace.shared.icon(for: UTType(filenameExtension: (d.name as NSString).pathExtension) ?? .data)
        }
        icon.alphaValue = here || item.running ? 1 : 0.45
        name.textColor = here || item.running ? .labelColor : .secondaryLabelColor
        info.textColor = d.state == .failed ? .systemRed : .secondaryLabelColor
        let host = d.url.flatMap { URL(string: $0)?.host }.map { " · " + HostMatch.normalize($0) } ?? ""
        switch d.state {
        case .running: info.stringValue = DownloadText.running(got: item.got, total: item.total, speed: item.speed)
        case .done: info.stringValue = here ? DownloadText.bytes(d.size) + host + " · " + DownloadRow.time.string(from: d.date) : "Moved or deleted"
        case .failed: info.stringValue = d.note ?? "Failed"
        case .canceled: info.stringValue = "Canceled" + host
        }
        info.toolTip = d.state == .failed ? d.note : nil
        toolTip = here ? "Show in Finder" : nil
        setAccessibilityLabel("\(d.name), \(info.stringValue)")
        bar.isHidden = !item.running
        bar.value = item.total > 0 ? Double(item.got) / Double(item.total) : nil
        func set(_ b: NSButton, _ s: String?, _ tip: String) { b.isHidden = s == nil; if let s = s, b.toolTip != tip || b.image == nil { b.image = sym(s, 14); b.toolTip = tip; b.setAccessibilityLabel(tip) } }
        set(first, here ? "folder" : item.running ? "xmark" : item.canRetry && d.state != .done ? "arrow.clockwise" : "xmark", here ? "Show in Finder" : item.running ? "Cancel" : item.canRetry && d.state != .done ? "Try Again" : "Remove from List")
        set(second, here ? "arrow.up.forward.app" : nil, "Open")
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        icon.frame = NSRect(x: 8, y: (h - 32) / 2, width: 32, height: 32)
        first.frame = NSRect(x: w - 34, y: (h - 28) / 2, width: 28, height: 28)
        second.frame = NSRect(x: w - 64, y: (h - 28) / 2, width: 28, height: 28)
        let tw = (second.isHidden ? first.frame.minX : second.frame.minX) - 50 - 6
        let run = item.running
        name.frame = NSRect(x: 50, y: run ? 30 : 27, width: tw, height: 17)
        bar.frame = NSRect(x: 52, y: 23, width: tw - 4, height: 4)
        info.frame = NSRect(x: 50, y: run ? 5 : 11, width: tw, height: 15)
    }

    override func draw(_ r: NSRect) {
        guard hover, item.d.state == .done else { return }
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 8, yRadius: 8).fill()
    }
    override func mouseEntered(with e: NSEvent) { hover = true }
    override func mouseExited(with e: NSEvent) { hover = false }
    // Texts and the icon belong to the row.
    override func hitTest(_ p: NSPoint) -> NSView? { let v = super.hitTest(p); return v is NSButton ? v : v == nil ? nil : self }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func mouseDown(with e: NSEvent) {}
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { panel?.act(item) } }
    override func accessibilityPerformPress() -> Bool { panel?.act(item); return true }

    @objc func tapFirst() {
        if item.running { Downloads.shared.cancel(item) }
        else if item.d.state == .done && item.exists { panel?.act(item) }
        else if item.canRetry && item.d.state != .done { panel?.retry(item) }
        else { Downloads.shared.remove(item) }
    }
    @objc func tapSecond() { panel?.open(item) }

    override func menu(for e: NSEvent) -> NSMenu? {
        let m = NSMenu()
        func add(_ t: String, _ s: Selector) { m.addItem(withTitle: t, action: s, keyEquivalent: "").target = self }
        if item.running { add("Cancel", #selector(tapFirst)) }
        if item.d.state == .done && item.exists { add("Show in Finder", #selector(tapFirst)); add("Open", #selector(tapSecond)) }
        if !item.running && item.canRetry { add(item.d.state == .done ? "Download Again" : "Try Again", #selector(again)) }
        if item.d.url != nil { add("Copy Download Link", #selector(copyLink)) }
        if !item.running { m.addItem(.separator()); add("Remove from List", #selector(drop)) }
        return m
    }
    @objc private func again() { panel?.retry(item) }
    @objc private func copyLink() { if let u = item.d.url { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u, forType: .string) } }
    @objc private func drop() { Downloads.shared.remove(item) }
}
