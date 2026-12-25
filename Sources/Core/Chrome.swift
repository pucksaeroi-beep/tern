import Foundation

/// Movement past this many points turns a click on a title-bar button into a window drag.
enum WindowDrag {
    static let threshold: CGFloat = 4
    static func isDrag(from a: NSPoint, to b: NSPoint) -> Bool { hypot(b.x - a.x, b.y - a.y) > threshold }
}

/// The second line of the hover card on a collapsed tab: the site, without "www.".
enum TabPeekText {
    static func site(_ url: URL?, asleep: Bool) -> String {
        var s: String
        if let u = url {
            if u.scheme == "tern" { s = "Tern" }
            else if let h = u.host, !h.isEmpty { s = h.hasPrefix("www.") ? String(h.dropFirst(4)) : h }
            else { s = u.absoluteString }
        } else { s = "New tab" }
        if asleep { s += " · sleeping" }
        return s
    }
}

/// How the quick Authenticator popover shows and orders codes.
public enum OTPQuick {
    /// "257819" → "257 819", "12345678" → "1234 5678": easier to read and type.
    public static func pretty(_ code: String) -> String {
        guard code.count >= 6, code.count % 2 == 0 || code.count % 3 == 0 else { return code }
        let n = code.count % 3 == 0 ? 3 : code.count / 2
        var out = "", i = 0
        for c in code { if i > 0 && i % n == 0 { out += " " }; out.append(c); i += 1 }
        return out
    }
    /// Accounts for the current site first, then alphabetical by issuer.
    public static func ordered(_ all: [OTPEntry], host: String?) -> [OTPEntry] {
        func here(_ e: OTPEntry) -> Bool { guard let h = host, !h.isEmpty else { return false }; return HostMatch.issuer(e.issuer, matches: h) }
        return all.enumerated().sorted { a, b in
            let ha = here(a.element), hb = here(b.element)
            if ha != hb { return ha }
            let c = a.element.issuer.localizedCaseInsensitiveCompare(b.element.issuer)
            return c == .orderedSame ? a.offset < b.offset : c == .orderedAscending
        }.map { $0.element }
    }
    /// A colour hue for an issuer that stays the same between launches (String.hashValue does not).
    public static func hue(_ s: String) -> Double {
        var h: UInt32 = 2166136261
        for b in s.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Double(h % 360) / 360
    }
}

/// Sizes of the window chrome around the page card.
public enum ChromeLayout {
    /// Width of the collapsed tab strip (icons only).
    public static let railWidth: CGFloat = 44
    /// Gap between the page card and the window edges, kept thin like Edge.
    public static let cardMargin: CGFloat = 4
    /// Left edge of a tab row's highlight, collapsed or not (the 32pt square is centred in the rail), so icons keep their place when the strip opens.
    public static let rowInset: CGFloat = 6
    /// Width the page has to leave free for the tabs. A hover-expanded strip floats over the page, so it reserves only the rail.
    public static func reserved(collapsed: Bool, width: Double) -> CGFloat {
        collapsed ? railWidth : CGFloat(width)
    }
    /// Width the tab strip is drawn at.
    public static func shown(collapsed: Bool, peeking: Bool, width: Double) -> CGFloat {
        collapsed && !peeking ? railWidth : CGFloat(width)
    }
    /// Height of the tab list: just its rows, so "+" can sit right under the last tab, but never more than the room there is.
    public static func tabListHeight(rows: Int, rowHeight: CGFloat, available: CGFloat) -> CGFloat {
        max(0, min(CGFloat(rows) * rowHeight + 2, available))
    }
}

/// Which single row a list gained: lets the tab list insert or remove one row instead of rebuilding all of them.
public enum TabRows {
    /// The index of the one element `new` has more than `old` (same order otherwise); nil if more than that changed.
    public static func inserted<T: Equatable>(_ old: [T], _ new: [T]) -> Int? {
        guard new.count == old.count + 1 else { return nil }
        var i = 0
        while i < old.count && old[i] == new[i] { i += 1 }
        return Array(old[i...]) == Array(new[(i + 1)...]) ? i : nil
    }
}
