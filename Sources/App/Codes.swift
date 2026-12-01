import AppKit

/// The quick Authenticator: one click on the toolbar shield opens it, a second click on a code copies it
/// (and fills it when the page is asking for one), ready to paste.
final class CodesPopover: NSViewController {
    static let width: CGFloat = 340
    weak var browser: BrowserWindowController?
    let popover = NSPopover()
    private let list = NSStackView()
    private let scroll = NSScrollView()
    private let search = NSSearchField()
    private let empty = NSStackView()
    private var rows: [CodeRow] = []
    private var timer: Timer?

    init(browser: BrowserWindowController) {
        self.browser = browser
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = self
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: CodesPopover.width, height: 200))
        let icon = NSImageView(image: sym("lock.shield.fill", 15, .semibold) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        let title = label("Authenticator", size: 14, weight: .semibold)
        let hint = label("Click a code to copy", size: 11, color: .secondaryLabelColor)
        search.placeholderString = "Search"
        search.controlSize = .small
        search.font = .systemFont(ofSize: 12)
        search.target = self; search.action = #selector(reload)
        search.sendsSearchStringImmediately = true

        list.orientation = .vertical
        list.spacing = 2
        list.alignment = .leading
        list.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 6, right: 8)
        let doc = FlippedView()
        doc.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: doc.topAnchor), list.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor), list.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        scroll.documentView = doc
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay

        let none = label("No 2FA accounts yet", size: 13, weight: .medium)
        let noneInfo = label("Add one with the QR code a site shows you, or its setup key.", size: 11, color: .secondaryLabelColor)
        noneInfo.lineBreakMode = .byWordWrapping; noneInfo.maximumNumberOfLines = 2; noneInfo.alignment = .center
        noneInfo.preferredMaxLayoutWidth = CodesPopover.width - 60
        let add = NSButton(title: "Add Account…", target: self, action: #selector(manage))
        add.bezelStyle = .rounded; add.controlSize = .small
        empty.orientation = .vertical; empty.spacing = 6
        [none, noneInfo, add].forEach(empty.addArrangedSubview)

        let sep = NSBox(); sep.boxType = .separator
        let manage = HoverButton(title: "Manage accounts…", target: self, action: #selector(manage))
        manage.isBordered = false
        manage.font = .systemFont(ofSize: 12)
        manage.contentTintColor = .controlAccentColor
        let shortcut = label("⌥⌘O", size: 11, color: .tertiaryLabelColor)

        for x in [icon, title, hint, search, scroll, empty, sep, manage, shortcut] as [NSView] { x.translatesAutoresizingMaskIntoConstraints = false; v.addSubview(x) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16), icon.topAnchor.constraint(equalTo: v.topAnchor, constant: 15),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7), title.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            hint.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16), hint.centerYAnchor.constraint(equalTo: icon.centerYAnchor),
            search.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 14), search.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -14),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            empty.centerXAnchor.constraint(equalTo: v.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            sep.topAnchor.constraint(equalTo: scroll.bottomAnchor), sep.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12), sep.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            manage.topAnchor.constraint(equalTo: sep.bottomAnchor, constant: 4), manage.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 8),
            manage.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -6), manage.heightAnchor.constraint(equalToConstant: 26),
            shortcut.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16), shortcut.centerYAnchor.constraint(equalTo: manage.centerYAnchor),
        ])
        doc.translatesAutoresizingMaskIntoConstraints = false
        view = v
    }

    func toggle(from b: NSView) {
        if popover.isShown { popover.performClose(nil); return }
        _ = view
        search.stringValue = ""
        reload()
        popover.show(relativeTo: b.bounds, of: b, preferredEdge: .maxY)
        view.window?.makeFirstResponder(nil)
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    override func viewDidDisappear() { super.viewDidDisappear(); timer?.invalidate(); timer = nil }

    @objc func reload() {
        if !Vault.shared.ready { Vault.shared.unlock { [weak self] in self?.reload() } }
        let q = search.stringValue.lowercased()
        let host = browser?.current?.host
        let all = OTPQuick.ordered(Vault.shared.data.otps, host: host)
        let shown = all.filter { q.isEmpty || $0.issuer.lowercased().contains(q) || $0.account.lowercased().contains(q) }
        rows.forEach { $0.removeFromSuperview() }
        rows = shown.map { e in
            let r = CodeRow(entry: e, here: host.map { HostMatch.issuer(e.issuer, matches: $0) } ?? false)
            r.onPick = { [weak self] e in self?.pick(e) }
            return r
        }
        for r in rows {
            list.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -16).isActive = true
        }
        empty.isHidden = !all.isEmpty
        search.isHidden = all.count < 5
        let listH = CGFloat(max(1, min(shown.count, 6))) * (CodeRow.height + 2) + 8
        let h = 44 + (search.isHidden ? 0 : 30) + (all.isEmpty ? 110 : listH) + 38
        scroll.isHidden = all.isEmpty
        preferredContentSize = NSSize(width: CodesPopover.width, height: h)
        // With few accounts the search field is hidden and the list moves up into its place.
        scrollTop?.isActive = false
        scrollTop = search.isHidden ? scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: 44) : scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8)
        scrollTop?.isActive = true
        tick()
    }
    private var scrollTop: NSLayoutConstraint?

    private func tick() { rows.forEach { $0.refresh() } }

    private func pick(_ e: OTPEntry) {
        let code = TOTP.code(e)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(code, forType: .string)
        if browser?.current?.hasOTPField == true { browser?.current?.fillOTP(e) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in self?.popover.performClose(nil) }
    }

    @objc func manage() { popover.performClose(nil); browser?.app.showAuthenticator() }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

/// One account: a colour tile, the issuer and account, the big code and a countdown ring.
final class CodeRow: NSView {
    static let height: CGFloat = 58
    let entry: OTPEntry
    var onPick: ((OTPEntry) -> Void)?
    private let tile = NSImageView()
    private let issuer = NSTextField(labelWithString: "")
    private let account = NSTextField(labelWithString: "")
    private let code = NSTextField(labelWithString: "")
    private let ring = CAShapeLayer(), track = CAShapeLayer()
    private let ringView = NSView()
    private let secs = NSTextField(labelWithString: "")
    private var hover = false, copiedUntil = Date.distantPast
    private var area: NSTrackingArea?

    init(entry: OTPEntry, here: Bool) {
        self.entry = entry
        super.init(frame: NSRect(x: 0, y: 0, width: CodesPopover.width - 16, height: CodeRow.height))
        wantsLayer = true
        layer?.cornerRadius = 9
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: CodeRow.height).isActive = true
        let name = entry.issuer.isEmpty ? entry.account : entry.issuer
        tile.image = CodeRow.tile(name)
        issuer.stringValue = name
        issuer.font = .systemFont(ofSize: 12.5, weight: .semibold)
        issuer.lineBreakMode = .byTruncatingTail
        account.stringValue = here ? "This site · \(entry.account)" : entry.account
        account.font = .systemFont(ofSize: 11)
        account.textColor = here ? .controlAccentColor : .secondaryLabelColor
        account.lineBreakMode = .byTruncatingMiddle
        code.font = .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        code.alignment = .right
        ringView.wantsLayer = true
        for l in [track, ring] {
            l.fillColor = nil; l.lineWidth = 2.5; l.lineCap = .round
            // From 12 o'clock, clockwise; strokeEnd shrinks it as time runs out.
            let p = CGMutablePath()
            p.addArc(center: CGPoint(x: 11, y: 11), radius: 9.5, startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
            l.path = p
            ringView.layer?.addSublayer(l)
        }
        secs.font = .monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
        secs.textColor = .secondaryLabelColor
        secs.alignment = .center
        for x in [tile, issuer, account, code, ringView, secs] as [NSView] { addSubview(x) }
        toolTip = "Copy \(name) code"
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(name) code")
    }
    required init?(coder: NSCoder) { fatalError() }

    static func tile(_ name: String) -> NSImage {
        let s: CGFloat = 32
        let img = NSImage(size: NSSize(width: s, height: s))
        img.lockFocus()
        let hue = CGFloat(OTPQuick.hue(name))
        let g = NSGradient(starting: NSColor(hue: hue, saturation: 0.55, brightness: 0.88, alpha: 1), ending: NSColor(hue: hue, saturation: 0.7, brightness: 0.68, alpha: 1))
        g?.draw(in: NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: s, height: s), xRadius: 8, yRadius: 8), angle: -90)
        let ch = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased() as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 15, weight: .bold), .foregroundColor: NSColor.white]
        let sz = ch.size(withAttributes: attrs)
        ch.draw(at: NSPoint(x: (s - sz.width) / 2, y: (s - sz.height) / 2), withAttributes: attrs)
        img.unlockFocus()
        return img
    }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        tile.frame = NSRect(x: 10, y: (h - 32) / 2, width: 32, height: 32)
        ringView.frame = NSRect(x: w - 32, y: (h - 22) / 2, width: 22, height: 22)
        secs.frame = NSRect(x: w - 33, y: (h - 11) / 2 - 0.5, width: 24, height: 11)
        code.sizeToFit()
        let cw = max(code.frame.width, 96)
        code.frame = NSRect(x: w - 42 - cw, y: (h - 26) / 2, width: cw, height: 26)
        let tx: CGFloat = 52, tw = max(20, w - 42 - cw - tx - 8)
        issuer.frame = NSRect(x: tx, y: h / 2 + 1, width: tw, height: 16)
        account.frame = NSRect(x: tx, y: h / 2 - 16, width: tw, height: 14)
    }

    func refresh() {
        let left = TOTP.remaining(entry), period = max(1, entry.period)
        let copied = Date() < copiedUntil
        code.stringValue = copied ? "Copied" : OTPQuick.pretty(TOTP.code(entry))
        code.font = copied ? .systemFont(ofSize: 15, weight: .semibold) : .monospacedDigitSystemFont(ofSize: 21, weight: .semibold)
        code.textColor = copied ? .systemGreen : left <= 5 ? .systemRed : .labelColor
        secs.stringValue = "\(left)"
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.track.strokeColor = NSColor.labelColor.withAlphaComponent(0.1).cgColor
            self.ring.strokeColor = (left <= 5 ? NSColor.systemRed : NSColor.controlAccentColor).cgColor
            let dark = self.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            self.layer?.backgroundColor = (self.hover ? NSColor.labelColor.withAlphaComponent(dark ? 0.1 : 0.06) : .clear).cgColor
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        ring.strokeEnd = CGFloat(left) / CGFloat(period)
        CATransaction.commit()
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let a = area { removeTrackingArea(a) }
        area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area!)
    }
    override func cursorUpdate(with e: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with e: NSEvent) { hover = true; refresh() }
    override func mouseExited(with e: NSEvent) { hover = false; refresh() }
    override func mouseUp(with e: NSEvent) {
        guard bounds.contains(convert(e.locationInWindow, from: nil)) else { return }
        copiedUntil = Date().addingTimeInterval(1.5)
        refresh()
        onPick?(entry)
    }
    override func mouseDown(with e: NSEvent) {}
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }
}
