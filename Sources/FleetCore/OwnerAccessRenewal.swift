import Foundation

/// **The rotation of the owner's access key under the hood** (R01; the owner's answer to Q-R01 of 2 December 2026, on a
/// card that said "Either option below also adds automated SSH key rotation"). An older app put the fleet's key into
/// each copy that it kept (`owner-access.key`, in plain text), and the key's line is root's on each Linux server of the
/// fleet. So this Mac rotates each such key once, by itself, with nothing on a page: the access sweep
/// (`OwnerAccessModel.sweep`, a job of `OwnerSigningCoordinator`) runs one `pass` for its fleet before it puts the active
/// key's line on the servers that lack it, so no server gets the line of such a key from this Mac any more.
///
///   - **Which key.** The active key, unless this Mac knows that no copy holds it (`clean`, in the app's defaults): a key
///     that this app made (`OwnerAccessKeychain.kept`, `made`), or the new key of a rotation. A key from before this
///     version is never `clean`, so it goes once. A Mac that lost its defaults rotates once more, never once less.
///   - **Where.** On every server of the hub's list that this Mac puts the line on (the hub's own and each Linux server),
///     through `OwnerAccess.rotateOwnerAccess`, which keeps the old key aside until each of them ended its phases. A
///     server that this Mac can name no connection for now (`target` throws) counts as one that did not end them.
///   - **An open rotation** (a key aside that is not the active one) is ended first, with no other new key, at each pass,
///     until every server of the list ended it: a server that was off, and a server that never held the old key and gets
///     the new key's line from the sweep's install after this pass, end it at a later pass. Then the old key is retired
///     on this Mac and `aside` goes, and the next pass finds the active key `clean`: no rotation more.
///   - **A keychain that cannot say now** whether a key is aside starts and ends nothing (`notNow`).
///
/// A server that leaves the hub's list during an open rotation is not waited for, and keeps the old key's line. A
/// server whose root takes no key login (`PermitRootLogin no`) ends no rotation: the rotation stays open, and the old
/// line opens nothing there while root takes no key.
public enum OwnerAccessRenewal {
    /// What one pass did.
    public enum Outcome: Equatable, Sendable {
        /// No copy holds the active key, and no rotation is open: nothing.
        case clean
        /// The keychain could not say now which key is active or aside: nothing started or ended.
        case notNow(String)
        /// A rotation was due, and this Mac could name a connection to no server of the list now: nothing started.
        case unreached([String: String])
        /// The rotation ran (`RotationOutcome`): it ended when `ok`, else it stays open for the next pass.
        case rotated(OwnerAccess.RotationOutcome)
        /// The rotation stopped before it reached a server, in these words.
        case stopped(String)
    }

    /// **One pass for the fleet** (the type's own words). `servers` are the names of the hub's servers that this Mac puts
    /// the line on; `target` gives the connection to one of them, or throws; `rotate` is `OwnerAccess.rotateOwnerAccess`
    /// over those connections, with the servers that had none and the new key (nil: end the open rotation). `clean` is
    /// the fingerprint of the key that no copy holds, and `keepClean` keeps a new one before a rotation to it starts.
    public static func pass(
        fleet: String,
        servers: [String],
        clean: String?,
        keepClean: @Sendable (String) -> Void,
        readActive: @Sendable (String) -> OwnerAccessKey? = OwnerAccessKeychain.key,
        readAside: @Sendable (String) throws -> OwnerAccessKey? = OwnerAccessKeychain.asideKey,
        make: @Sendable () throws -> OwnerAccessKey = { try OwnerAccessKey.make() },
        target: @Sendable (String) async throws -> InstallTarget,
        rotate: @Sendable (_ hosts: [InstallTarget], _ unreached: [String: String], _ newKey: OwnerAccessKey?) async throws
            -> OwnerAccess.RotationOutcome
    ) async -> Outcome {
        let aside: OwnerAccessKey?
        do { aside = try readAside(fleet) } catch { return .notNow(String(describing: error)) }
        guard let active = readActive(fleet) else { return .notNow("this Mac's keychain gave no access key of the fleet") }
        let open = aside.map { $0 != active } ?? false
        guard open || clean != active.fingerprint else { return .clean }

        var hosts: [InstallTarget] = [], unreached: [String: String] = [:]
        for server in servers {
            do { hosts.append(try await target(server)) } catch { unreached[server] = String(describing: error) }
        }
        guard !hosts.isEmpty else { return .unreached(unreached) }
        let next: OwnerAccessKey?
        if open {
            next = nil
            keepClean(active.fingerprint)       // the new key of a rotation of this version, which no copy holds
        } else {
            do { next = try make() } catch { return .stopped(String(describing: error)) }
            if let next { keepClean(next.fingerprint) }
        }
        do {
            return .rotated(try await rotate(hosts, unreached, next))
        } catch {
            return .stopped(String(describing: error))
        }
    }

    /// The key of the app's defaults that holds, for each fleet, the fingerprint of the key that no copy holds.
    static let cleanKey = "ownerAccessNoCopy"

    /// The fingerprint of the fleet's key that no copy holds, as this Mac knows it, or nil.
    public static func clean(fleet: String, defaults: UserDefaults = AppDefaults.store) -> String? {
        (defaults.dictionary(forKey: cleanKey) as? [String: String])?[fleet]
    }

    /// Keeps the fingerprint of the fleet's key that no copy holds.
    public static func keepClean(_ fingerprint: String, fleet: String, defaults: UserDefaults = AppDefaults.store) {
        var all = (defaults.dictionary(forKey: cleanKey) as? [String: String]) ?? [:]
        guard all[fleet] != fingerprint else { return }
        all[fleet] = fingerprint
        defaults.set(all, forKey: cleanKey)
    }
}
