import CryptoKit
import Darwin
import Foundation

/// Tells this Mac and account apart from others that share a folder or a copied
/// data folder. Only a one-way hash is ever written, never the identifier itself.
enum MachineIdentity {
    /// The same on every launch, and different on a Mac set up from this one.
    /// Nil when macOS does not say which Mac this is.
    static func fingerprint(for purpose: String) -> String? {
        var bytes = [UInt8](repeating: 0, count: 16)
        var wait = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&bytes, &wait) == 0, bytes.contains(where: { $0 != 0 }) else { return nil }
        let digest = SHA256.hash(data: Data(bytes) + Data("\(getuid())|\(purpose)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Written in each backup, so Macs that share a folder clean up only their own.
    static let backupID = fingerprint(for: "daybook-backup")
}
