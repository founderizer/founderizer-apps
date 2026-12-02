import FleetCore
import Foundation
import Security

/// Where the Tailscale credential lives: **this Mac's own keychain, and nowhere else.**
///
/// It never goes to the hub, it is never written to a file of the app's, it stands in no argument, and the install
/// puts it in its redaction list so it cannot reach a line the app shows or keeps. Tailscale lets a client secret
/// be used as an auth key on its own, so it is as dangerous as a key and is kept like one.
///
/// A generic password of this app (`FleetKeychainItem`), kept in the Data Protection Keychain (`ThisDeviceOnly`,
/// never in iCloud or backups) when provisioned and migrated from `login.keychain-db`, with fallback to the login
/// keychain before provisioning. Like the owner key, only the app as its Developer ID signed it touches the item: a
/// copy signed ad hoc would cost the owner his login password at every build.
enum NetworkCredentialStore {
    static var item: FleetKeychainItem { FleetKeychainItem.privateNetwork }
    private static var account: String { FleetKeychainItem.privateNetworkAccount }

    /// The credential this Mac holds, or nil.
    static func read() -> NetworkCredential? {
        item.read(fleet: account).flatMap(NetworkCredential.init(stored:))
    }

    /// Keeps the credential, replacing whatever was there.
    static func save(_ credential: NetworkCredential) throws {
        guard FleetKeychainItem.developerIDSigned else { throw NetworkStoreError.keychain(errSecInteractionNotAllowed) }
        let data = try credential.stored()
        do {
            try item.keep(data, fleet: account)
        } catch let failure as FleetKeychainItem.Failure {
            throw NetworkStoreError.keychain(failure.status)
        }
    }

    /// Ends it on this Mac. Tailscale's own copy is ended in Tailscale, which the screen offers beside this.
    static func forget() throws {
        guard FleetKeychainItem.developerIDSigned else { throw NetworkStoreError.keychain(errSecInteractionNotAllowed) }
        do {
            try item.delete(fleet: account)
        } catch let failure as FleetKeychainItem.Failure {
            throw NetworkStoreError.keychain(failure.status)
        }
    }
}

enum NetworkStoreError: LocalizedError {
    case keychain(OSStatus)
    var errorDescription: String? {
        switch self {
        case .keychain(let status):
            String(l10n: "This Mac's keychain refused (\(Int(status))). Nothing was kept.")
        }
    }
}
