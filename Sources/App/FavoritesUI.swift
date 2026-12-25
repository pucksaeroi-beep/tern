import AppKit

extension NSPasteboard.PasteboardType {
    /// A favorite dragged inside Tern (its id).
    static let ternFavorite = NSPasteboard.PasteboardType("local.tern.favorite")
    static let urlName = NSPasteboard.PasteboardType("public.url-name")
}

/// Name/URL text fields in a sheet (used by the favorites bar and the manager).
func askFields(_ title: String, _ fields: [(String, String)], window: NSWindow?, done: @escaping ([String]) -> Void) {
    let a = NSAlert(); a.messageText = title
    let stack = NSStackView(frame: NSRect(x: 0, y: 0, width: 320, height: CGFloat(fields.count) * 30)); stack.orientation = .vertical; stack.spacing = 6
    let tfs = fields.map { (ph, v) -> NSTextField in let t = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24)); t.placeholderString = ph; t.stringValue = v; stack.addArrangedSubview(t); return t }
    a.accessoryView = stack
    a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel")
    a.window.initialFirstResponder = tfs.first
    guard let w = window else { if a.runModal() == .alertFirstButtonReturn { done(tfs.map { $0.stringValue }) }; return }
    a.beginSheetModal(for: w) { r in if r == .alertFirstButtonReturn { done(tfs.map { $0.stringValue }) } }
}

// MARK: - Star popover

/// What the star (⌘D) opens, like Edge: the page is saved at once, and here you rename it, pick its folder or remove it.
final class FavoritePopover: NSViewController, NSPopoverDelegate, NSTextFieldDelegate {
    static let lastFolderKey = "favorites.lastFolder"
    let popover = NSPopover()
    private var favID = ""
    private var removed = false
    /// The folder chosen before "New folder…": the new folder is made inside it (nil = on the bar).
    private var newParent: String?
    private let heading = label("", size: 14, weight: .semibold)
    private let name = NSTextField()
    private let folder = NSPopUpButton()
    private let newName = NSTextField()
    private var grid: NSGridView!

    init() {
        super.init(nibName: nil, bundle: nil)
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = self
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        name.placeholderString = "Name"
        name.lineBreakMode = .byTruncatingTail
        name.cell?.usesSingleLineMode = true
        name.delegate = self
        newName.placeholderString = "New folder name"
        newName.delegate = self
        folder.target = self; folder.action = #selector(folderPicked)
        let remove = NSButton(title: "Remove", target: self, action: #selector(removeIt))
        remove.bezelStyle = .rounded
        let done = NSButton(title: "Done", target: self, action: #selector(finish))
        done.bezelStyle = .rounded; done.keyEquivalent = "\r"
        let buttons = NSStackView(views: [remove, NSView(), done]); buttons.distribution = .fill
        let icon = NSImageView(image: sym("star.fill", 14, .semibold) ?? NSImage()); icon.contentTintColor = .systemYellow
        let head = NSStackView(views: [icon, heading]); head.spacing = 6
        grid = NSGridView(views: [
            [head, NSGridCell.emptyContentView],
            [label("Name", size: 12, color: .secondaryLabelColor), name],
            [label("Folder", size: 12, color: .secondaryLabelColor), folder],
            [NSGridCell.emptyContentView, newName],
            [buttons, NSGridCell.emptyContentView],
        ])
        grid.rowSpacing = 10; grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 0).mergeCells(in: NSRange(location: 0, length: 2)); grid.cell(atColumnIndex: 0, rowIndex: 0).xPlacement = .leading
        grid.row(at: 4).mergeCells(in: NSRange(location: 0, length: 2)); grid.cell(atColumnIndex: 0, rowIndex: 4).xPlacement = .fill
        grid.row(at: 4).topPadding = 4
        [name, folder, newName].forEach { $0.widthAnchor.constraint(equalToConstant: 230).isActive = true }
        grid.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 16), grid.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -14),
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16), grid.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
        ])
        view = v
    }

    func show(for f: Favorite, isNew: Bool, from anchor: NSView) {
        _ = view
        favID = f.id; removed = false
        heading.stringValue = isNew ? "Favorite added" : "Edit favorite"
        name.stringValue = f.title
        fillFolders(selected: Favorites.location(of: f.id, in: Store.shared.favorites)?.parent)
        newName.stringValue = ""
        grid.row(at: 3).isHidden = true
        fit()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        view.window?.makeFirstResponder(name)
        name.currentEditor()?.selectAll(nil)
    }

    private func fillFolders(selected: String?) {
        folder.removeAllItems()
        let m = folder.menu!
        let bar = NSMenuItem(title: "Favorites bar", action: nil, keyEquivalent: ""); bar.image = sym("star", 12); m.addItem(bar)
        for f in Favorites.folders(Store.shared.favorites) {
            let i = NSMenuItem(title: f.title.isEmpty ? "Untitled folder" : f.title, action: nil, keyEquivalent: "")
            i.image = sym("folder", 12); i.indentationLevel = f.depth + 1; i.representedObject = f.id
            m.addItem(i)
            if f.id == selected { folder.select(i) }
        }
        m.addItem(.separator())
        let nf = NSMenuItem(title: "New folder…", action: nil, keyEquivalent: ""); nf.image = sym("folder.badge.plus", 12); nf.tag = 1
        m.addItem(nf)
        if selected == nil { folder.selectItem(at: 0) }
        newParent = selected
    }

    private func fit() { view.layoutSubtreeIfNeeded(); popover.contentSize = view.fittingSize }

    /// Scripted runs: choose a folder by title, or "New folder…" with a name.
    func pick(folder title: String, newName n: String?) {
        if let n = n {
            if !title.isEmpty, let i = folder.itemArray.first(where: { $0.title == title }) { folder.select(i); folderPicked() }
            folder.selectItem(at: folder.numberOfItems - 1); newName.stringValue = n
        } else if let i = folder.itemArray.first(where: { $0.title == title }) { folder.select(i) }
        folderPicked()
    }

    @objc private func folderPicked() {
        let isNew = folder.selectedItem?.tag == 1
        if !isNew { newParent = folder.selectedItem?.representedObject as? String }
        let inName = newParent.flatMap { Favorites.node($0, in: Store.shared.favorites)?.title }
        newName.placeholderString = inName.map { "New folder in “\($0)”" } ?? "New folder on the favorites bar"
        grid.row(at: 3).isHidden = !isNew
        fit()
        if isNew { view.window?.makeFirstResponder(newName) }
    }

    @objc private func removeIt() {
        removed = true
        Favorites.remove(favID, from: &Store.shared.favorites)
        popover.performClose(nil)
    }

    @objc private func finish() { popover.performClose(nil) }

    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(NSResponder.insertNewline(_:)) { finish(); return true }
        return false
    }

    /// Changes are saved when the popover closes, by Done, Return, Esc or a click elsewhere (Edge works the same).
    func popoverDidClose(_ n: Notification) {
        guard !removed, Favorites.node(favID, in: Store.shared.favorites) != nil else { return }
        var list = Store.shared.favorites
        let title = name.stringValue.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { Favorites.update(favID, in: &list) { $0.title = title } }
        var target: String? = folder.selectedItem?.representedObject as? String
        if folder.selectedItem?.tag == 1 {
            let n = newName.stringValue.trimmingCharacters(in: .whitespaces)
            let nf = Favorite(title: n.isEmpty ? "New folder" : n, children: [])
            if !Favorites.insert(nf, into: newParent, in: &list) { list.append(nf) }
            target = nf.id
        }
        if Favorites.location(of: favID, in: list)?.parent != target { Favorites.move(favID, to: target, in: &list) }
        UserDefaults.standard.set(target, forKey: FavoritePopover.lastFolderKey)
        if list != Store.shared.favorites { Store.shared.favorites = list }
    }
}

// MARK: - Draggable bar button

/// A favorites-bar button: click opens it (or its folder menu), press and drag moves it.
final class FavButton: HoverButton, NSDraggingSource {
    var favID = ""
    var url: String?
    var isFolder = false
    /// Its natural width, measured once per title.
    var fit: CGFloat?
    var fitting: CGFloat { if let f = fit { return f }; let w = fittingSize.width; fit = w; return w }

    override func mouseDown(with e: NSEvent) {
        guard let w = window, isEnabled else { return super.mouseDown(with: e) }
        let start = e.locationInWindow
        highlight(true)
        while let ev = w.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if ev.type == .leftMouseUp {
                highlight(false)
                if bounds.contains(convert(ev.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            if hypot(ev.locationInWindow.x - start.x, ev.locationInWindow.y - start.y) > 4 { highlight(false); startDrag(e); return }
        }
    }

    private func startDrag(_ e: NSEvent) {
        let item = NSPasteboardItem()
        item.setString(favID, forType: .ternFavorite)
        if let u = url { item.setString(u, forType: .URL); item.setString(u, forType: .string); item.setString(title, forType: .urlName) }
        let di = NSDraggingItem(pasteboardWriter: item)
        let img = NSImage(size: bounds.size)
        if let rep = bitmapImageRepForCachingDisplay(in: bounds) { cacheDisplay(in: bounds, to: rep); img.addRepresentation(rep) }
        di.setDraggingFrame(bounds, contents: img)
        hover = false
        alphaValue = 0.35
        beginDraggingSession(with: [di], event: e, source: self)
    }

    func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation {
        c == .withinApplication ? .move : .copy
    }
    func draggingSession(_ s: NSDraggingSession, endedAt p: NSPoint, operation: NSDragOperation) { alphaValue = 1 }
}

// MARK: - Manage favorites window

/// All favorites as a tree: drag to sort or to move between folders, inside folders too.
final class FavoritesManager: NSWindowController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
    unowned let app: AppDelegate
    let outline = NSOutlineView()
    /// One NSString per id so the outline keeps its expanded rows across reloads.
    private var keys: [String: NSString] = [:]

    init(app: AppDelegate) {
        self.app = app
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        w.title = "Favorites"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 380, height: 300)
        super.init(window: w)

        let col = NSTableColumn(identifier: .init("t")); col.resizingMask = .autoresizingMask
        outline.addTableColumn(col); outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .inset
        outline.rowHeight = 26
        outline.dataSource = self; outline.delegate = self
        outline.registerForDraggedTypes([.ternFavorite, .URL])
        outline.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.draggingDestinationFeedbackStyle = .sourceList
        outline.target = self; outline.doubleAction = #selector(openClicked)
        outline.menu = NSMenu(); outline.menu?.delegate = self
        outline.autosaveExpandedItems = false
        let scroll = NSScrollView(); scroll.documentView = outline; scroll.hasVerticalScroller = true; scroll.drawsBackground = false

        let hint = label("Drag to sort, or drop on a folder to move into it.", size: 11, color: .secondaryLabelColor)
        let add = NSButton(title: "New Folder", target: self, action: #selector(newFolder)); add.bezelStyle = .rounded
        add.image = sym("folder.badge.plus", 12); add.imagePosition = .imageLeading
        let del = NSButton(title: "Delete", target: self, action: #selector(deleteSelected)); del.bezelStyle = .rounded
        let bottom = NSStackView(views: [hint, NSView(), add, del]); bottom.spacing = 8

        let v = NSView()
        [scroll, bottom].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; v.addSubview($0) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.topAnchor), scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10), bottom.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -12),
            bottom.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16), bottom.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -16),
        ])
        w.contentView = v
        w.center()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .ternFavorites, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(iconChanged), name: .ternFavicon, object: nil)
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    func show() { showWindow(nil); window?.makeKeyAndOrderFront(nil); reload() }

    @objc func reload() { outline.reloadData() }
    @objc private func iconChanged() { if window?.isVisible == true { reload() } }

    private func key(_ id: String) -> NSString { if let k = keys[id] { return k }; let k = id as NSString; keys[id] = k; return k }
    private func fav(_ item: Any?) -> Favorite? { (item as? NSString).flatMap { Favorites.node($0 as String, in: Store.shared.favorites) } }
    private func kids(_ item: Any?) -> [Favorite] { item == nil ? Store.shared.favorites : fav(item)?.children ?? [] }

    func outlineView(_ o: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int { kids(item).count }
    func outlineView(_ o: NSOutlineView, child i: Int, ofItem item: Any?) -> Any { key(kids(item)[i].id) }
    func outlineView(_ o: NSOutlineView, isItemExpandable item: Any) -> Bool { fav(item)?.isFolder ?? false }

    func outlineView(_ o: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        guard let f = fav(item) else { return nil }
        let c = (o.makeView(withIdentifier: .init("cell"), owner: self) as? NSTableCellView) ?? {
            let c = NSTableCellView(); c.identifier = .init("cell")
            let iv = NSImageView(), tf = label("", size: 13), sub = label("", size: 11, color: .tertiaryLabelColor)
            sub.identifier = .init("sub")
            [iv, tf, sub].forEach { $0.translatesAutoresizingMaskIntoConstraints = false; c.addSubview($0) }
            tf.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            sub.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            NSLayoutConstraint.activate([
                iv.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 2), iv.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                iv.widthAnchor.constraint(equalToConstant: 16), iv.heightAnchor.constraint(equalToConstant: 16),
                tf.leadingAnchor.constraint(equalTo: iv.trailingAnchor, constant: 7), tf.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                sub.leadingAnchor.constraint(equalTo: tf.trailingAnchor, constant: 8), sub.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                sub.trailingAnchor.constraint(lessThanOrEqualTo: c.trailingAnchor, constant: -6),
            ])
            c.imageView = iv; c.textField = tf
            return c
        }()
        c.textField?.stringValue = f.title.isEmpty ? (f.url ?? "Untitled") : f.title
        c.imageView?.image = f.isFolder ? sym("folder", 13) : (Favicons.shared.icon(for: f.url.flatMap(URL.init)).map(FavoritesBar.small) ?? Favicons.placeholder(f.title, size: 14))
        c.imageView?.contentTintColor = .secondaryLabelColor
        let sub = c.subviews.first { $0.identifier?.rawValue == "sub" } as? NSTextField
        sub?.stringValue = f.isFolder ? "\(f.children?.count ?? 0)" : (f.url.flatMap { URL(string: $0)?.host } ?? "")
        c.toolTip = f.isFolder ? f.title : "\(f.title)\n\(f.url ?? "")"
        return c
    }

    // drag and drop
    func outlineView(_ o: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let f = fav(item) else { return nil }
        let p = NSPasteboardItem()
        p.setString(f.id, forType: .ternFavorite)
        if let u = f.url { p.setString(u, forType: .URL); p.setString(u, forType: .string) }
        return p
    }

    func outlineView(_ o: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        if let f = fav(item), !f.isFolder {
            // Dropped on a page: put it next to that page instead.
            guard let loc = Favorites.location(of: f.id, in: Store.shared.favorites) else { return [] }
            o.setDropItem(loc.parent.map(key), dropChildIndex: loc.index + 1)
        }
        if let id = info.draggingPasteboard.string(forType: .ternFavorite) {
            guard let dragged = Favorites.node(id, in: Store.shared.favorites) else { return [] }
            if let target = fav(item), target.id == id || Favorites.node(target.id, in: dragged.children ?? []) != nil { return [] }
            return .move
        }
        return info.draggingPasteboard.string(forType: .URL) != nil ? .copy : []
    }

    func outlineView(_ o: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        let parent = fav(item)?.id
        let at: Int? = index == NSOutlineViewDropOnItemIndex ? nil : index
        if let id = info.draggingPasteboard.string(forType: .ternFavorite) {
            let ok = Favorites.move(id, to: parent, at: at, in: &Store.shared.favorites)
            if let p = parent, ok { o.expandItem(key(p)) }
            return ok
        }
        return FavoritesBar.dropURL(info.draggingPasteboard, into: parent, at: at)
    }

    // actions
    private var clicked: Favorite? { fav(outline.item(atRow: outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow)) }

    @objc func openClicked() {
        guard let f = clicked else { return }
        if f.isFolder { let k = key(f.id); outline.isItemExpanded(k) ? outline.collapseItem(k) : outline.expandItem(k); return }
        if let s = f.url, let u = URL(string: s) {
            let b = app.frontBrowser(includePrivate: false) ?? app.newWindow(isPrivate: false, blank: true)
            b.openTab(u, background: false, after: nil); b.window?.makeKeyAndOrderFront(nil)
        }
    }
    @objc func editClicked() {
        guard let f = clicked else { return }
        askFields(f.isFolder ? "Rename folder" : "Edit favorite", f.isFolder ? [("Name", f.title)] : [("Name", f.title), ("URL", f.url ?? "")], window: window) { v in
            Favorites.update(f.id, in: &Store.shared.favorites) { x in x.title = v[0]; if !f.isFolder, v.count > 1 { x.url = v[1] } }
        }
    }
    @objc func deleteSelected() {
        let rows = outline.clickedRow >= 0 && !outline.selectedRowIndexes.contains(outline.clickedRow) ? IndexSet(integer: outline.clickedRow) : outline.selectedRowIndexes
        let ids = rows.compactMap { fav(outline.item(atRow: $0))?.id }
        guard !ids.isEmpty else { return }
        var list = Store.shared.favorites
        for id in ids { Favorites.remove(id, from: &list) }
        Store.shared.favorites = list
    }
    @objc func newFolder() {
        // Inside the selected folder, or next to the selected page.
        var parent: String? = nil
        if let f = fav(outline.item(atRow: outline.selectedRow)) { parent = f.isFolder ? f.id : Favorites.location(of: f.id, in: Store.shared.favorites)?.parent }
        askFields("New folder", [("Name", "")], window: window) { v in
            Favorites.insert(Favorite(title: v[0].isEmpty ? "New folder" : v[0], children: []), into: parent, in: &Store.shared.favorites)
            if let p = parent { self.outline.expandItem(self.key(p)) }
        }
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ t: String, _ s: Selector) { m.addItem(withTitle: t, action: s, keyEquivalent: "").target = self }
        if let f = fav(outline.item(atRow: outline.clickedRow)) {
            if !f.isFolder { add("Open in New Tab", #selector(openClicked)) }
            add(f.isFolder ? "Rename…" : "Edit…", #selector(editClicked))
            add("Delete", #selector(deleteSelected))
            m.addItem(.separator())
        }
        add("New Folder…", #selector(newFolder))
    }

    override func keyDown(with e: NSEvent) {
        if e.keyCode == 51 || e.keyCode == 117 { deleteSelected() } else { super.keyDown(with: e) }
    }
}
