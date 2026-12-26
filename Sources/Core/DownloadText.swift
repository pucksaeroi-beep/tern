import Foundation

/// One line of the downloads list, kept in downloads.json.
public struct SavedDownload: Codable, Equatable {
    public enum State: String, Codable { case running, done, failed, canceled }
    public var id: String, name: String, path: String?, url: String?
    public var size: Int64, date: Date, state: State, note: String?
    public init(id: String = UUID().uuidString, name: String, path: String? = nil, url: String? = nil, size: Int64 = 0, date: Date = Date(), state: State = .running, note: String? = nil) {
        self.id = id; self.name = name; self.path = path; self.url = url
        self.size = size; self.date = date; self.state = state; self.note = note
    }
}

public enum DownloadText {
    public static let keep = 200

    /// What was running when Tern quit or crashed didn't finish.
    public static func restored(_ l: [SavedDownload]) -> [SavedDownload] {
        l.prefix(keep).map { var d = $0; if d.state == .running { d.state = .failed; d.note = "Stopped when Tern closed" }; return d }
    }

    public static func bytes(_ n: Int64) -> String {
        if n < 1000 { return "\(max(0, n)) bytes" }
        var v = Double(n) / 1000
        for u in ["KB", "MB"] {
            if v < 999.5 { return (v < 9.95 && u != "KB" ? String(format: "%.1f", v) : "\(Int(v.rounded()))") + " " + u }
            v /= 1000
        }
        return String(format: "%.2f GB", v)
    }

    public static func left(_ s: Double) -> String {
        if s < 60 { return "\(max(1, Int(s.rounded(.up)))) s left" }
        if s < 3600 { return "\(Int((s / 60).rounded(.up))) min left" }
        return String(format: "%.1f h left", s / 3600)
    }

    /// "12 MB of 80 MB · 4.1 MB/s · 17 s left". `total` is 0 or less when the server didn't say.
    public static func running(got: Int64, total: Int64, speed: Double) -> String {
        if got <= 0 && speed <= 0 { return "Starting…" }
        var p = [total > 0 ? "\(bytes(got)) of \(bytes(total))" : bytes(got)]
        if speed >= 1 {
            p.append(bytes(Int64(speed)) + "/s")
            if total > got { p.append(left(Double(total - got) / speed)) }
        }
        return p.joined(separator: " · ")
    }

    /// 0…1 over everything that is running; nil when no size is known.
    public static func fraction(_ l: [(got: Int64, total: Int64)]) -> Double? {
        let k = l.filter { $0.total > 0 }
        let t = k.reduce(0.0) { $0 + Double($1.total) }
        guard t > 0 else { return nil }
        return min(1, k.reduce(0.0) { $0 + Double(min($1.got, $1.total)) } / t)
    }

    /// A page asked for this file and got an error page instead: saving that as the file would look like success.
    public static func problem(status: Int, disposition: String?) -> String? {
        guard status >= 400, disposition?.lowercased().hasPrefix("attachment") != true else { return nil }
        return status == 404 || status == 410 ? "The file is no longer on the site (\(status))"
            : status == 401 || status == 403 ? "The site refused (\(status)); you may need to sign in" : "The site answered with an error (\(status))"
    }

    /// A server that asks for a download means it, also inside a hidden frame.
    public static func isAttachment(_ disposition: String?) -> Bool {
        (disposition ?? "").trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment")
    }
}
