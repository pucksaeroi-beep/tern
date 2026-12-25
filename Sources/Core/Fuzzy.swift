import Foundation

/// Matching for the quick switcher: every word typed has to be found, whole pieces before scattered letters.
public enum Fuzzy {
    /// Higher is better; nil when it doesn't match. An empty query matches everything equally.
    public static func score(_ query: String, _ text: String) -> Int? {
        let t = Array(text.lowercased())
        var total = 0
        for w in query.lowercased().split(separator: " ") {
            guard let s = word(Array(w), t) else { return nil }
            total += s
        }
        return total
    }

    /// The best of a title and an address; the title counts more.
    public static func score(_ query: String, title: String, detail: String) -> Int? {
        if let s = score(query, title) { return s + 20 }
        if let s = score(query, detail) { return s }
        // Words may be spread over both ("git readme" → title "README", address "github.com/…").
        return score(query, title + " " + detail).map { $0 - 10 }
    }

    private static func word(_ w: [Character], _ t: [Character]) -> Int? {
        guard !w.isEmpty else { return 0 }
        guard t.count >= w.count else { return nil }
        var best: Int?
        for i in 0...(t.count - w.count) where t[i] == w[0] && Array(t[i..<(i + w.count)]) == w {
            let s = i == 0 ? 100 : isStart(t, i) ? 80 : 50
            if s > best ?? 0 { best = s }
            if s >= 80 { break }
        }
        if let b = best { return b }
        // Letters in order ("ghb" → GitHub), only for words long enough to mean something and not strewn over a long text.
        guard w.count >= 2 else { return nil }
        var i = 0, first = -1, last = -1, starts = 0
        for (k, c) in t.enumerated() where i < w.count && c == w[i] {
            if first < 0 { first = k }
            if isStart(t, k) { starts += 1 }
            last = k; i += 1
        }
        guard i == w.count, last - first < w.count * 2 + 2 else { return nil }
        return 10 + starts * 6 - min(9, (last - first + 1 - w.count))
    }

    private static func isStart(_ t: [Character], _ i: Int) -> Bool { i == 0 || !(t[i - 1].isLetter || t[i - 1].isNumber) }
}

/// Two tabs side by side: how wide the left one is.
public enum SplitLayout {
    public static let gap: CGFloat = 8
    static let least: CGFloat = 200
    /// Both widths; neither gets too narrow to use while there is room for that.
    public static func widths(total: CGFloat, ratio: Double) -> (left: CGFloat, right: CGFloat) {
        let room = max(0, total - gap), m = min(least, room / 2)
        let l = min(room - m, max(m, (room * CGFloat(ratio)).rounded()))
        return (l, room - l)
    }
    public static func ratio(x: CGFloat, total: CGFloat) -> Double {
        let room = max(1, total - gap)
        return Double(min(0.85, max(0.15, (x - gap / 2) / room)))
    }
}

public enum MemoryText {
    public static func of(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1000 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb.rounded())) MB"
    }
}
