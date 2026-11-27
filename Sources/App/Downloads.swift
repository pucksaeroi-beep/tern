import AppKit
import WebKit

final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()
    final class Item {
        let id = UUID()
        var name: String
        var dest: URL?
        var progress: Progress?
        var done = false
        var error: String?
        let started = Date()
        init(name: String) { self.name = name }
    }
    private(set) var items: [Item] = []
    private var map: [ObjectIdentifier: Item] = [:]
    var active: Bool { items.contains { !$0.done && $0.error == nil } }

    func track(_ d: WKDownload) {
        d.delegate = self
        let it = Item(name: d.originalRequest?.url?.lastPathComponent ?? "download")
        it.progress = d.progress
        map[ObjectIdentifier(d)] = it
        items.insert(it, at: 0)
        if items.count > 50 { items.removeLast() }
        changed()
    }

    private func changed() { NotificationCenter.default.post(name: .ternDownloads, object: nil) }

    func download(_ d: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let u = Store.shared.unique(suggestedFilename.isEmpty ? "download" : suggestedFilename, in: Store.shared.downloads)
        if let it = map[ObjectIdentifier(d)] { it.name = u.lastPathComponent; it.dest = u }
        changed()
        completionHandler(u)
    }

    func downloadDidFinish(_ d: WKDownload) {
        guard let it = map.removeValue(forKey: ObjectIdentifier(d)) else { return }
        it.done = true
        if let p = it.dest?.path { DistributedNotificationCenter.default().post(name: Notification.Name("com.apple.DownloadFileFinished"), object: p) }
        changed()
    }

    func download(_ d: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let it = map.removeValue(forKey: ObjectIdentifier(d)) else { return }
        it.error = error.localizedDescription
        changed()
    }

    func clearFinished() { items.removeAll { $0.done || $0.error != nil }; changed() }
}

/// The list shown from the toolbar's downloads button.
final class DownloadsView: NSViewController {
    private let stack = NSStackView()
    private var timer: Timer?

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 120))
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: v.leadingAnchor), stack.trailingAnchor.constraint(equalTo: v.trailingAnchor),
                                     stack.topAnchor.constraint(equalTo: v.topAnchor), stack.bottomAnchor.constraint(equalTo: v.bottomAnchor), v.widthAnchor.constraint(equalToConstant: 340)])
        view = v
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternDownloads, object: nil)
        reload()
    }
    override func viewWillAppear() { timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.reload() } }
    override func viewWillDisappear() { timer?.invalidate() }

    @objc func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let head = NSStackView(); head.orientation = .horizontal
        head.addArrangedSubview(label("Downloads", size: 13, weight: .semibold))
        head.addArrangedSubview(NSView())
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearDone)); clear.bezelStyle = .inline
        let open = NSButton(title: "Open folder", target: self, action: #selector(openFolder)); open.bezelStyle = .inline
        head.addArrangedSubview(clear); head.addArrangedSubview(open)
        stack.addArrangedSubview(head)
        head.widthAnchor.constraint(equalToConstant: 316).isActive = true
        if Downloads.shared.items.isEmpty { stack.addArrangedSubview(label("Nothing downloaded yet.", color: .secondaryLabelColor)) }
        for it in Downloads.shared.items.prefix(8) {
            let row = NSStackView(); row.orientation = .horizontal; row.spacing = 8
            let icon = NSImageView(image: it.dest.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? (sym("doc") ?? NSImage()))
            icon.widthAnchor.constraint(equalToConstant: 28).isActive = true; icon.heightAnchor.constraint(equalToConstant: 28).isActive = true
            let col = NSStackView(); col.orientation = .vertical; col.alignment = .leading; col.spacing = 2
            col.addArrangedSubview(label(it.name, size: 12, weight: .medium))
            if let e = it.error { col.addArrangedSubview(label("Failed: \(e)", size: 11, color: .systemRed)) }
            else if it.done { col.addArrangedSubview(label(ByteCountFormatter.string(fromByteCount: it.progress?.totalUnitCount ?? 0, countStyle: .file), size: 11, color: .secondaryLabelColor)) }
            else {
                let bar = NSProgressIndicator(); bar.style = .bar; bar.isIndeterminate = (it.progress?.totalUnitCount ?? -1) <= 0
                bar.minValue = 0; bar.maxValue = 1; bar.doubleValue = it.progress?.fractionCompleted ?? 0
                if bar.isIndeterminate { bar.startAnimation(nil) }
                bar.widthAnchor.constraint(equalToConstant: 220).isActive = true
                col.addArrangedSubview(bar)
            }
            row.addArrangedSubview(icon); row.addArrangedSubview(col); row.addArrangedSubview(NSView())
            if it.done, let d = it.dest {
                let b = iconButton("magnifyingglass", "Show in Finder", self, #selector(reveal(_:)))
                b.identifier = NSUserInterfaceItemIdentifier(d.path)
                row.addArrangedSubview(b)
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalToConstant: 316).isActive = true
        }
    }
    @objc func reveal(_ b: NSButton) { if let p = b.identifier?.rawValue { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) } }
    @objc func clearDone() { Downloads.shared.clearFinished() }
    @objc func openFolder() { NSWorkspace.shared.open(Store.shared.downloads) }
}
