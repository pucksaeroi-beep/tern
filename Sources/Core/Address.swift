import Foundation

public struct SearchEngine {
    public let id: String
    public let name: String
    public let template: String      // %s = query
    public let suggest: String?      // returns ["q", ["s1", "s2"]]

    public static let all: [SearchEngine] = [
        SearchEngine(id: "google", name: "Google", template: "https://www.google.com/search?q=%s", suggest: "https://suggestqueries.google.com/complete/search?client=firefox&q=%s"),
        SearchEngine(id: "bing", name: "Bing", template: "https://www.bing.com/search?q=%s", suggest: "https://api.bing.com/osjson.aspx?query=%s"),
        SearchEngine(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s", suggest: "https://duckduckgo.com/ac/?type=list&q=%s"),
    ]
    public static func byId(_ id: String) -> SearchEngine { all.first { $0.id == id } ?? all[0] }

    public func url(for query: String) -> URL? { URL(string: template.replacingOccurrences(of: "%s", with: AddressInput.encodeQuery(query))) }
    public func suggestURL(for query: String) -> URL? { suggest.flatMap { URL(string: $0.replacingOccurrences(of: "%s", with: AddressInput.encodeQuery(query))) } }
}

/// Turns what the user typed in the address bar into a URL: a URL as is, a bare host gets https://, anything else is a search.
public enum AddressInput {
    static let schemes: Set<String> = ["http", "https", "file", "tern", "about", "data", "view-source", "mailto", "ftp"]

    public static func encodeQuery(_ q: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#?/")
        return q.addingPercentEncoding(withAllowedCharacters: allowed) ?? q
    }

    public static func resolve(_ raw: String, engine: SearchEngine = SearchEngine.all[0]) -> URL? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if let r = s.range(of: ":"), !s.contains(" ") {
            let scheme = s[..<r.lowerBound].lowercased()
            if schemes.contains(scheme), let u = URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") { return u }
        }
        if !s.contains(" "), looksLikeHost(s) {
            let local = isLocal(s)
            let str = (local ? "http://" : "https://") + s
            if let u = URL(string: str) ?? URL(string: str.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? "") { return u }
        }
        return engine.url(for: s)
    }

    static func hostPart(_ s: String) -> String {
        var h = s
        if let i = h.firstIndex(where: { "/?#".contains($0) }) { h = String(h[..<i]) }
        if let at = h.lastIndex(of: "@") { h = String(h[h.index(after: at)...]) }
        if h.hasPrefix("[") { return h }   // IPv6 literal
        if let c = h.lastIndex(of: ":") {
            let port = h[h.index(after: c)...]
            if !port.isEmpty, port.allSatisfy({ $0.isNumber }) { h = String(h[..<c]) } else if !port.isEmpty { return "" }
        }
        return h.lowercased()
    }

    static func isLocal(_ s: String) -> Bool {
        let h = hostPart(s)
        return h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") || isIPv4(h) || h.hasPrefix("[")
    }

    static func isIPv4(_ h: String) -> Bool {
        let p = h.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    static func looksLikeHost(_ s: String) -> Bool {
        let h = hostPart(s)
        if h.isEmpty { return false }
        if h == "localhost" || isIPv4(h) || h.hasPrefix("[") { return true }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last, tld.count >= 2, tld.allSatisfy({ $0.isLetter }) else { return false }
        return labels.allSatisfy { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" } }
    }

    /// The text shown in the address bar for a page (empty for the new tab page).
    public static func display(_ url: URL?) -> String {
        guard let u = url else { return "" }
        if u.scheme == "tern" && u.host == "newtab" { return "" }
        if u.absoluteString == "about:blank" { return "" }
        return u.absoluteString
    }
}

/// Host helpers for saved passwords and authenticator matching.
public enum HostMatch {
    public static func normalize(_ hostOrURL: String) -> String {
        var h = hostOrURL.lowercased().trimmingCharacters(in: .whitespaces)
        if h.contains("://"), let u = URL(string: h), let host = u.host { h = host }
        else if let i = h.firstIndex(where: { "/:?#".contains($0) }) { h = String(h[..<i]) }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// A login saved for `saved` can fill pages on that host and its subdomains.
    public static func matches(page: String, saved: String) -> Bool {
        let p = normalize(page), s = normalize(saved)
        if p.isEmpty || s.isEmpty { return false }
        return p == s || p.hasSuffix("." + s)
    }

    /// Does an authenticator issuer look like it belongs to this host? ("GitHub" ~ github.com)
    public static func issuer(_ issuer: String, matches host: String) -> Bool {
        let i = issuer.lowercased().filter { $0.isLetter || $0.isNumber }
        if i.count < 3 { return false }
        let labels = normalize(host).split(separator: ".").map { $0.filter { $0.isLetter || $0.isNumber } }
        return labels.contains { $0 == i || ($0.count >= 4 && i.hasPrefix($0)) }
    }
}
