import Crypto
import Foundation

/// The fingerprint kept figures are attributed by (`LastSuccessfulSnapshots`):
/// SHA-256 of a fixed domain separator followed by the identity — a vault
/// key, a login file's account id and email — written as the digest's first
/// 16 bytes in hex. One-way: the fingerprint reveals nothing usable, and no
/// plaintext identity or key is ever written to a file or a log.
public enum AttributionFingerprint {
    /// Separates this digest from every other use of SHA-256 over the same
    /// text — a plain hash of a known candidate does not match it.
    public static let domain = "liang-attribution-v1:"

    public static func of(_ identity: String) -> String {
        SHA256.hash(data: Data((domain + identity).utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}
