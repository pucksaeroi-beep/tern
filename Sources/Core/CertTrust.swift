import Foundation
import CryptoKit

/// Sites the user chose to open even though macOS doesn't trust their certificate
/// (self-signed, or signed by a company CA that isn't installed). Like Safari's "visit this website",
/// an exception is tied to that exact certificate: if the host later shows a different one, it is blocked again.
final class CertExceptions {
    /// Scripted and demo runs (TERN_USER_DATA) keep their exceptions apart from the real ones.
    static let shared = CertExceptions(defaults: (ProcessInfo.processInfo.environment["TERN_USER_DATA"] ?? "").isEmpty
        ? .standard : UserDefaults(suiteName: "local.tern.scripted")!)
    private let defaults: UserDefaults
    private let key = "certExceptions"

    init(defaults: UserDefaults) { self.defaults = defaults }

    /// SHA-256 of a certificate's DER bytes, lowercase hex.
    static func fingerprint(_ der: Data) -> String { SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined() }

    /// True for the URL errors a certificate problem can show up as. WebKit often reports an untrusted
    /// certificate as -1200 "secure connection failed" (with the peer trust attached), not as -1202.
    static func isCertError(_ e: NSError) -> Bool {
        guard e.domain == NSURLErrorDomain else { return false }
        if [NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
            NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid].contains(e.code) { return true }
        return e.code == NSURLErrorSecureConnectionFailed && e.userInfo[NSURLErrorFailingURLPeerTrustErrorKey] != nil
    }

    private var all: [String: [String]] { defaults.dictionary(forKey: key) as? [String: [String]] ?? [:] }

    var hosts: [String] { all.keys.sorted() }

    func allows(host: String, fingerprint: String) -> Bool { all[host.lowercased()]?.contains(fingerprint) ?? false }

    func allow(host: String, fingerprint: String) {
        var a = all, list = a[host.lowercased()] ?? []
        if !list.contains(fingerprint) { list.append(fingerprint) }
        a[host.lowercased()] = list
        defaults.set(a, forKey: key)
    }

    func clear() { defaults.removeObject(forKey: key) }
}
