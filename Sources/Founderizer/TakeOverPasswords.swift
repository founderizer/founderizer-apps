import FleetCore
import Foundation

/// **A Mac's screen password for the take-over card** (the owner's "Yes, build it" of 21 November 2026 to
/// `superbot-ideas/09-take-over-modal-design.md`, section 3.3): the password of the account that a Mac agent's screen
/// signs in with, which the card asks for the first time and keeps for the next. Screen Sharing kept it in its own
/// Keychain item before; the card keeps it in one of this app's.
///
/// A generic password of this app for each machine (its account and address) through `FleetKeychainItem`, kept in the
/// Data Protection Keychain (`ThisDeviceOnly`, never in iCloud or backups) when provisioned and migrated from
/// `login.keychain-db`, with fallback to the login keychain before provisioning. Only the app as its Developer ID
/// signed it touches the item; a build signed ad hoc keeps nothing, and the card asks each time. It is kept only after
/// a sign-in that it opened, and dropped when a screen refuses it.
enum TakeOverPasswords {
    private static let service = "com.founderizer.app.take-over-screen"

    private static func item(_ way: ScreenSharingConnection) -> FleetKeychainItem {
        FleetKeychainItem(service: service, label: "take over \(way.user)")
    }

    private static func account(_ way: ScreenSharingConnection) -> String {
        "\(way.user)@\(way.address)"
    }

    static func read(_ way: ScreenSharingConnection) -> String? {
        item(way).read(fleet: account(way)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func save(_ password: String, for way: ScreenSharingConnection) {
        guard let data = password.data(using: .utf8) else { return }
        try? item(way).keep(data, fleet: account(way))
    }

    static func forget(_ way: ScreenSharingConnection) {
        item(way).remove(fleet: account(way))
    }
}
