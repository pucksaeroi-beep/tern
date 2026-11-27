import Foundation
import CryptoKit

/// RFC 4648 base32, the encoding authenticator secrets use.
public enum Base32 {
    static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func decode(_ s: String) -> Data? {
        let clean = s.uppercased().filter { !" -=\n\t".contains($0) }
        if clean.isEmpty { return nil }
        var bits = 0, value = 0
        var out = Data()
        for c in clean {
            guard let i = alphabet.firstIndex(of: c) else { return nil }
            value = (value << 5) | i
            bits += 5
            if bits >= 8 {
                out.append(UInt8((value >> (bits - 8)) & 0xff))
                bits -= 8
                value &= (1 << bits) - 1
            }
        }
        return out
    }

    public static func encode(_ d: Data) -> String {
        var out = "", bits = 0, value = 0
        for b in d {
            value = (value << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
                value &= (1 << bits) - 1
            }
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }
}

/// One account in the built-in authenticator.
public struct OTPEntry: Codable, Equatable {
    public var id: String
    public var issuer: String
    public var account: String
    public var secret: String        // base32
    public var digits: Int
    public var period: Int
    public var algorithm: String     // SHA1 | SHA256 | SHA512

    public init(id: String = UUID().uuidString, issuer: String, account: String, secret: String, digits: Int = 6, period: Int = 30, algorithm: String = "SHA1") {
        self.id = id; self.issuer = issuer; self.account = account
        self.secret = secret.uppercased().filter { !" -=".contains($0) }
        self.digits = digits; self.period = period; self.algorithm = algorithm.uppercased()
    }

    /// Parses `otpauth://totp/Issuer:account?secret=...&issuer=...&digits=6&period=30&algorithm=SHA1`.
    public static func parse(uri: String) -> OTPEntry? {
        guard let c = URLComponents(string: uri.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme?.lowercased() == "otpauth", c.host?.lowercased() == "totp" else { return nil }
        var q: [String: String] = [:]
        for item in c.queryItems ?? [] { q[item.name.lowercased()] = item.value ?? "" }
        guard let secret = q["secret"], Base32.decode(secret) != nil else { return nil }
        var label = c.path
        if label.hasPrefix("/") { label.removeFirst() }
        label = label.removingPercentEncoding ?? label
        var issuer = q["issuer"] ?? "", account = label
        if let r = label.range(of: ":") {
            let pre = String(label[..<r.lowerBound]).trimmingCharacters(in: .whitespaces)
            account = String(label[r.upperBound...]).trimmingCharacters(in: .whitespaces)
            if issuer.isEmpty { issuer = pre }
        }
        let digits = Int(q["digits"] ?? "") ?? 6
        let period = Int(q["period"] ?? "") ?? 30
        return OTPEntry(issuer: issuer, account: account, secret: secret, digits: [6, 7, 8].contains(digits) ? digits : 6,
                        period: period > 0 ? period : 30, algorithm: q["algorithm"] ?? "SHA1")
    }

    public var uri: String {
        var c = URLComponents()
        c.scheme = "otpauth"; c.host = "totp"
        c.path = "/" + (issuer.isEmpty ? account : "\(issuer):\(account)")
        c.queryItems = [URLQueryItem(name: "secret", value: secret), URLQueryItem(name: "issuer", value: issuer),
                        URLQueryItem(name: "digits", value: String(digits)), URLQueryItem(name: "period", value: String(period)),
                        URLQueryItem(name: "algorithm", value: algorithm)]
        return c.string ?? ""
    }
}

public enum TOTP {
    public static func hotp(key: Data, counter: UInt64, digits: Int = 6, algorithm: String = "SHA1") -> String {
        var big = counter.bigEndian
        let msg = Data(bytes: &big, count: 8)
        let k = SymmetricKey(data: key)
        let mac: Data
        switch algorithm.uppercased() {
        case "SHA256": mac = Data(HMAC<SHA256>.authenticationCode(for: msg, using: k))
        case "SHA512": mac = Data(HMAC<SHA512>.authenticationCode(for: msg, using: k))
        default: mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: k))
        }
        let off = Int(mac[mac.count - 1] & 0x0f)
        let bin = (UInt32(mac[off] & 0x7f) << 24) | (UInt32(mac[off + 1]) << 16) | (UInt32(mac[off + 2]) << 8) | UInt32(mac[off + 3])
        var mod: UInt32 = 1
        for _ in 0..<digits { mod *= 10 }
        let s = String(bin % mod)
        return String(repeating: "0", count: max(0, digits - s.count)) + s
    }

    public static func code(_ e: OTPEntry, at date: Date = Date()) -> String {
        guard let key = Base32.decode(e.secret) else { return "------" }
        let counter = UInt64(max(0, date.timeIntervalSince1970) / Double(e.period))
        return hotp(key: key, counter: counter, digits: e.digits, algorithm: e.algorithm)
    }

    /// Seconds left before the code changes.
    public static func remaining(_ e: OTPEntry, at date: Date = Date()) -> Int {
        let t = Int(date.timeIntervalSince1970)
        return e.period - (t % e.period)
    }
}
