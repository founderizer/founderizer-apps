import CryptoKit
import FleetCore
import Foundation

/// **The phone's push token, sealed for one company** (B9 10.7, "The exact form of `push`"; piece m4; the one vector
/// file `app/vectors/member-token-vectors.json`, which the hub, the phone, the platform and the Android app follow).
/// Each `device` of each link seals the token again, to the platform's member-token key with HPKE in base mode
/// (DHKEM(X25519, HKDF-SHA256), HKDF-SHA256, ChaCha20Poly1305: CryptoKit's `Curve25519_SHA256_ChachaPoly`) and a new
/// ephemeral key each time, with the company's fleet's id inside the value and in `info`. So two companies' records of
/// one phone share no value, a value works only under its own company's licence, and the hub never holds the token.
///
/// `push` = `v1.` + the key id (8 of `[a-z0-9]`) + `.` + base64url with no padding of `enc` (32 bytes) and the sealed
/// bytes (288 + 16): 460 characters for every kind.
enum CompanyLinkPush {
    static let label = Data("founderizer member-token v1".utf8)
    static let version = "v1"
    static let plainSize = 288
    static let pushLength = 460

    /// The token's kind (byte 1): Apple's production or development service. A phone has no FCM token.
    enum Kind: UInt8, Sendable {
        case apnsProduction = 0
        case apnsDevelopment = 1

        /// This build's: Xcode's builds are signed for development, a TestFlight or App Store build for production.
        static var build: Kind { PushRegistration.environment == "production" ? .apnsProduction : .apnsDevelopment }
    }

    /// One of the platform's member-token keys: its id and the public half of its X25519 pair.
    struct Key: Equatable, Sendable {
        let id: String
        let publicKey: Data
    }

    /// **The key that this build seals for.** None is made yet: the platform's `MEMBER_TOKEN_APP_KEYS` is empty (its
    /// public half comes in a release of the site first, then its private half into the site's secrets, then an app
    /// build that carries it here). With none, no link sends a `device`, so no company gets this phone's pings.
    static let current: Key? = nil

    /// The value of one `device`, or nil: a key or a fleet's id that is not of its form, or a token that is not an
    /// APNs token's bytes (32 to 100).
    static func seal(token: Data, kind: Kind = .build, fleet: String, key: Key) -> String? {
        guard let plain = plaintext(token: token, kind: kind, fleet: fleet), let info = info(keyID: key.id, fleet: fleet),
              let recipient = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: key.publicKey),
              var sender = try? HPKE.Sender(recipientKey: recipient, ciphersuite: .Curve25519_SHA256_ChachaPoly, info: info),
              let sealed = try? sender.seal(plain, authenticating: aad(keyID: key.id)) else { return nil }
        let push = "\(version).\(key.id)." + SharedLinkWire.b64u(sender.encapsulatedKey + sealed)
        return push.utf8.count == pushLength ? push : nil
    }

    /// The token's bytes of a hex text as iOS gives it (`didRegisterForRemoteNotificationsWithDeviceToken`), or nil.
    static func tokenBytes(_ hex: String) -> Data? {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0, (64...200).contains(digits.count) else { return nil }
        var bytes = Data()
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let high = nibble(digits[index]), let low = nibble(digits[index + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    /// **The plain text**, 288 bytes for every kind: 0x01 (the layout's version), the kind, the fleet's id (16 ASCII
    /// characters of `[0-9a-f]`), L, the token's L bytes, then 0x00 to the end.
    static func plaintext(token: Data, kind: Kind, fleet: String) -> Data? {
        guard SharedLinkWire.fleetID(fleet) != nil, (32...100).contains(token.count) else { return nil }
        var plain = Data([0x01, kind.rawValue]) + Data(fleet.utf8) + Data([UInt8(token.count)]) + token
        plain.append(Data(repeating: 0, count: plainSize - plain.count))
        return plain
    }

    /// `info`, 53 bytes: the label, 0x00, the key id, 0x00, the fleet's id.
    static func info(keyID: String, fleet: String) -> Data? {
        guard isKeyID(keyID), SharedLinkWire.fleetID(fleet) != nil else { return nil }
        return label + Data([0]) + Data(keyID.utf8) + Data([0]) + Data(fleet.utf8)
    }

    /// `aad`: the ASCII prefix `v1.<key id>.`.
    static func aad(keyID: String) -> Data { Data("\(version).\(keyID).".utf8) }

    /// A key id: exactly 8 of `[a-z0-9]`.
    static func isKeyID(_ text: String) -> Bool {
        text.utf8.count == 8 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7a).contains($0) }
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: byte - 0x30
        case 0x61...0x66: byte - 0x61 + 10
        case 0x41...0x46: byte - 0x41 + 10
        default: nil
        }
    }
}
