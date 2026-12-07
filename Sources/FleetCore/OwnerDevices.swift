import CryptoKit
import Foundation
import Network

/// One owner device of `GET /ui/owner/devices` (UI-API.md, "The owner's phone"; MOBILE-APP.md 6.5 and 7): a device of
/// the owner's own beside his Mac — today his phone — which reaches the hub over the private network with its own
/// address **and** its own key. The Mac keeps the rule of today: its address, and no key.
///
/// No field of this route is a secret: `key` is a flag, never the key or its SHA-256, and `code_expires` is a time,
/// never a code. The hub keeps neither a key nor a code, only their SHA-256.
public struct OwnerDevice: Decodable, Identifiable, Equatable, Sendable {
    public let device: String
    public let label: String
    public let address: String
    /// The device took a key and the hub holds its SHA-256.
    public let key: Bool
    /// When it took that key.
    public let since: Double?
    /// Its last read that passed the key check.
    public let last_seen: Double?
    /// Its last request of any kind, a refused one included, and the hub's answer to it (nil when that request
    /// passed). Together they tell a phone that never reached the hub from one that the hub refused: `last_seen`
    /// alone cannot, because the hub writes it only after the key check passes.
    public let last_contact: Double?
    public let last_answer: String?
    /// When the open enrollment code stops working, or nil without one.
    public let code_expires: Double?
    /// The caller is this device. The Mac app never sees it true, because `validate_team` refuses a device on the
    /// owner's own address; the phone reads the same route and does.
    public let this_device: Bool
    /// Whether this hub reports contacts at all. A hub from before them leaves the two fields out, and saying
    /// "it has not reached the hub yet" about an unreported fact would not be true.
    public let reportsContact: Bool
    /// Owner feature `door_calls` (API 1.81): the phone's own signing key and the HMAC that binds it to the one-time
    /// value of this Mac's QR, and whether the owner key certified it. nil and false for a device that sent none.
    public let signing_key: String?
    public let binding: String?
    public let certified: Bool
    /// Owner feature `recovery_copy` (API 1.95): the phone's second key, which this Mac seals the recovery code to once
    /// its binding to the QR's one-time value matched, and where that copy stands. nil for an older phone.
    public let recovery_key: String?
    public let recovery_binding: String?
    public let recovery: RecoveryCopyState?
    /// Owner API 1.149: the kind of app that took the device's key. nil for a device with no key, for a hub from before
    /// the kind, and for a kind that this app does not know: each of them stays a phone, as every device was before.
    public let kind: Kind?
    public var id: String { device }

    /// The apps that take a device's key: the iPhone app and Founderizer for Windows (`hub.py` `OWNER_DEVICE_KINDS`).
    public enum Kind: String, Equatable, Sendable {
        case iphone, windows
    }

    /// The SF Symbol of the device's tile in Your devices: a PC's for a device of Founderizer for Windows, and the
    /// phone's for every other device.
    public var symbol: String { kind == .windows ? "pc" : "iphone" }

    /// Where a phone's copy of the recovery code stands on the hub: a box waits for it, or it said that it holds it.
    public struct RecoveryCopyState: Decodable, Equatable, Sendable {
        public let sealed: Bool
        public let held: Double?
    }

    /// The phone sent a recovery key, and neither a box nor its copy is on the hub: this Mac seals one.
    public var wantsRecoveryCopy: Bool { recovery_key != nil && recovery_binding != nil && recovery == nil }

    enum CodingKeys: String, CodingKey {
        case device, label, address, key, since, last_seen, last_contact, last_answer, code_expires, this_device
        case signing_key, binding, certified, recovery_key, recovery_binding, recovery, kind
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        device = try values.decode(String.self, forKey: .device)
        label = try values.decode(String.self, forKey: .label)
        address = try values.decode(String.self, forKey: .address)
        key = try values.decode(Bool.self, forKey: .key)
        since = try values.decodeIfPresent(Double.self, forKey: .since)
        last_seen = try values.decodeIfPresent(Double.self, forKey: .last_seen)
        last_contact = try values.decodeIfPresent(Double.self, forKey: .last_contact)
        last_answer = try values.decodeIfPresent(String.self, forKey: .last_answer)
        code_expires = try values.decodeIfPresent(Double.self, forKey: .code_expires)
        this_device = try values.decodeIfPresent(Bool.self, forKey: .this_device) ?? false
        reportsContact = values.contains(.last_contact)
        signing_key = try values.decodeIfPresent(String.self, forKey: .signing_key)
        binding = try values.decodeIfPresent(String.self, forKey: .binding)
        certified = try values.decodeIfPresent(Bool.self, forKey: .certified) ?? false
        recovery_key = try values.decodeIfPresent(String.self, forKey: .recovery_key)
        recovery_binding = try values.decodeIfPresent(String.self, forKey: .recovery_binding)
        recovery = try values.decodeIfPresent(RecoveryCopyState.self, forKey: .recovery)
        // The kind chooses a symbol and nothing else, so a value of any other shape is no kind, never a list that
        // cannot be read.
        kind = (try? values.decodeIfPresent(String.self, forKey: .kind)).flatMap(Kind.init(rawValue:))
    }

    public var isValid: Bool {
        OwnerDevices.isName(device) && OwnerDevices.label(label) != nil && OwnerDevices.isAddress(address) &&
            [since, last_seen, last_contact, code_expires].allSatisfy { $0.map { $0.isFinite && $0 > 0 } ?? true } &&
            (last_answer?.count ?? 0) <= 64
    }

    /// An open enrollment code, or nil when none works now.
    public func openCode(now: Double) -> Double? { code_expires.flatMap { $0 > now ? $0 : nil } }

    /// What this device is now, in one line, and whether the owner has something to do about it. The one line says
    /// the most important fact: a refusal of the hub first, because that is what the owner must act on, then the key,
    /// an open code and the last read. A phone that never reached the hub reads differently from one that the hub
    /// refused — `last_seen` cannot say that, because the hub writes it only after the key check passes — and a
    /// refusal that this app does not know gets a neutral sentence, never a raw code.
    public func words(now: Double) -> (words: String, attention: Bool) {
        let when = last_contact.map { Servers.age($0, now: now) } ?? ""
        switch last_answer {
        case "device_not_enrolled": return (String(l10n: "It reached the hub \(when), without a key."), true)
        case "device_key_required": return (String(l10n: "It reached the hub \(when) and sent no key."), true)
        case "device_key_mismatch": return (String(l10n: "It sent a key that is not this device's, \(when)."), true)
        case "device_not_allowed": return (String(l10n: "It asked \(when) for a page that stays on this Mac."), false)
        case "key_not_expected": return (String(l10n: "It sent a key where the hub expects none, \(when)."), false)
        case .some: return (String(l10n: "The hub refused its last request, \(when)."), true)
        case .none: break
        }
        if !key {
            if let open = openCode(now: now) { return (String(l10n: "A code is open · \(OwnerDevices.left(open, now: now))"), false) }
            // Only a hub that reports contacts can say that the device never arrived.
            return (reportsContact && last_contact == nil ? String(l10n: "No key yet · it has not reached the hub") : String(l10n: "No key yet"), true)
        }
        guard let last_seen else { return (String(l10n: "Has its key · no read yet"), false) }
        return (String(l10n: "Last read \(Servers.age(last_seen, now: now))"), false)
    }

    /// **The same fact as one mark.** The owner, 20 October 2026: "not even sentences, just a check or a cross, and
    /// on hover probably show the detail?" So the row answers with a mark and the sentence above lives behind it.
    ///
    /// Whether this phone can reach the hub is a yes-or-no fact, which is what makes it a mark. The two refusals
    /// that are the hub doing its job — a page that stays on this Mac, a key where none is expected — are not
    /// failures of the device, so they warn instead of crossing it; a code that is open is work in progress.
    public func mark(now: Double) -> (state: MarkState, words: String, detail: String) {
        let said = words(now: now).words
        switch last_answer {
        case "device_not_enrolled": return (.bad, String(l10n: "No key"), said)
        case "device_key_required": return (.bad, String(l10n: "No key sent"), said)
        case "device_key_mismatch": return (.bad, String(l10n: "Wrong key"), said)
        case "device_not_allowed": return (.warn, String(l10n: "One page refused"), said)
        case "key_not_expected": return (.warn, String(l10n: "Key not expected"), said)
        case .some: return (.bad, String(l10n: "Refused"), said)
        case .none: break
        }
        if !key {
            return openCode(now: now) != nil ? (.working, String(l10n: "Code open"), said) : (.bad, String(l10n: "No key yet"), said)
        }
        return (.good, last_seen == nil ? String(l10n: "Has its key") : String(l10n: "Reaching the hub"), said)
    }
}

/// `GET /ui/owner/devices`: the owner's devices and how many the hub takes.
public struct OwnerDeviceList: Decodable, Sendable {
    public let db: String
    public let limit: Int
    public let devices: [OwnerDevice]

    public func validate(database: String) throws {
        guard db == database, limit > 0, limit <= 64, devices.count <= limit,
              Set(devices.map(\.device)).count == devices.count,
              Set(devices.map(\.address)).count == devices.count,
              devices.allSatisfy(\.isValid) else { throw HubError.invalidResponse }
    }

    public func device(_ name: String) -> OwnerDevice? { devices.first { $0.device == name } }
}

/// The rules of the owner's devices that the app checks before it sends, and the words that go with them. The hub
/// checks everything again (`validate_team`), and its refusal is what the form shows.
public enum OwnerDevices {
    /// The hub feature that carries this section, in `ui_features`.
    public static let feature = "mobile"
    /// The hub feature of Add device with no fields: the Mac shows a code and its QR at once, and the hub adds the phone
    /// that brings it with the address it calls from (the owner, 3 November 2026).
    public static let codeAlone = "device_by_code"
    /// A device name, as `team.json` takes it: 2 to 31 characters, a-z, 0-9 and -, starting with a letter.
    public static let namePattern = "^[a-z][a-z0-9-]{1,30}$"
    /// An enrollment code works for ten minutes, and once.
    public static let codeLife: Double = 600
    /// The side of a code's picture in Your devices, in points (F7 A6 of the owner's feedback of 22 November 2026).
    /// The link holds about 125 characters, a QR of 45 modules a side: at the 104 points of before, a module was about
    /// 0.4 mm on a MacBook screen, which a phone's camera may not read. It is the size that `QRCodeView` has by itself.
    public static let pictureSize: Double = 168

    public static func isName(_ text: String) -> Bool {
        text.range(of: namePattern, options: .regularExpression) != nil
    }

    /// A label as the hub takes it: 1 to 40 characters on one line, without spaces at the ends; else nil.
    public static func label(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...40).contains(value.count), !value.contains(where: \.isNewline) else { return nil }
        return value
    }

    /// The hub takes an IP address only, because the address is the device's identity.
    public static func isAddress(_ text: String) -> Bool {
        IPv4Address(text) != nil || IPv6Address(text) != nil
    }

    /// How long an enrollment code still works, in a few words.
    public static func left(_ until: Double, now: Double) -> String {
        let seconds = until - now
        if seconds <= 0 { return String(l10n: "expired") }
        if seconds < 90 { return String(l10n: "\(Int(seconds.rounded(.up))) seconds left") }
        return String(l10n: "\(Int((seconds / 60).rounded(.up))) minutes left")
    }

    /// What the picture of a code carries: the hub and the code, so that the phone's camera needs nothing else, as the
    /// link `https://founderizer.com/enroll#hub=…&code=…` (the owner's choice of 13 November 2026: one picture for a
    /// phone that has the iPhone app and one that does not). The app opens it through its associated domain, from
    /// iPhone 1.1; a phone without the app opens it in Safari, and the website's `/enroll` sends it to the App Store.
    /// The values ride in the fragment, which a browser never sends, so the website never gets the code or the hub's
    /// address. The app still opens `fleet://enroll?…`, the form of every Mac before this one.
    /// `bind` (owner feature `door_calls`): a one-time value that only the picture carries, which the phone never
    /// sends to the hub. The phone binds its own signing key to it (`DeviceBinding`), so this Mac can certify that key
    /// and the hub cannot slip in a key of its own.
    public static func enrollPayload(hub: URL, code: String, bind: String? = nil) -> String {
        var values = URLComponents()
        values.queryItems = [.init(name: "hub", value: hub.absoluteString), .init(name: "code", value: code)] +
            (bind.map { [.init(name: "bind", value: $0)] } ?? [])
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "founderizer.com"
        parts.path = "/enroll"
        // A query and a fragment allow the same characters, so the query's own encoding is a valid fragment.
        parts.percentEncodedFragment = values.percentEncodedQuery
        return parts.url?.absoluteString ?? code
    }

    /// **A phone took the code of Add device**, so its block goes. A device that the list did not hold when the code
    /// was made (`known`) is a new phone, as before. A device that it held and whose key is newer than the code took
    /// it too: since F7 A2 of the owner's feedback of 22 November 2026 the hub gives that code to a phone whose
    /// address is a device already, which then has a new key and no new row. A key from before the code keeps the
    /// block. `expires` is the code's time on the hub's clock (`since` is on that clock too), 0 when Founderizer did
    /// not get it: then only a new device counts.
    public static func codeTaken(by devices: [OwnerDevice], known: [String], expires: Double) -> Bool {
        devices.contains { device in
            guard known.contains(device.device) else { return true }
            guard expires > 0, let since = device.since else { return false }
            return since > expires - codeLife
        }
    }

    /// A code as the hub gives it: eight characters of its own alphabet, as `XXXX-XXXX`. Anything else is not a code
    /// of this hub, and the page says so instead of drawing a picture of it.
    public static func isCode(_ text: String) -> Bool {
        text.range(of: "^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}-[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{4}$",
                   options: .regularExpression) != nil
    }

    /// The name that `team.json` holds, from the label that the owner typed: a-z, 0-9 and -, starting with a letter,
    /// 2 to 31 characters (`isName`), and not one that another device has. The owner never types it: it is the key of
    /// an entry, not a name he uses. An accent goes ("Teléfono" is "telefono"), every other letter that is not a-z is a
    /// hyphen, and a label that leaves less than two characters is "device": a name that `isName` refuses stopped the
    /// form for good.
    public static func name(from label: String, taken: [String]) -> String {
        let plain = label.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        let letters = plain.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        var stem = String(String(letters).split(separator: "-").joined(separator: "-").prefix(31))
        while let first = stem.first, !first.isLetter { stem.removeFirst() }
        if stem.count < 2 { stem = "device" }
        guard taken.contains(stem) else { return stem }
        for number in 2...99 where !taken.contains("\(String(stem.prefix(28)))-\(number)") {
            return "\(String(stem.prefix(28)))-\(number)"
        }
        return stem
    }
}

/// One device as the owner saves it (`POST /ui/owner/devices`): its name, its label and its own address.
public struct OwnerDeviceInput: Codable, Equatable, Sendable {
    public var device: String
    public var label: String
    public var address: String

    public init(device: String = "", label: String = "", address: String = "") {
        self.device = device; self.label = label; self.address = address
    }

    public var normalized: Self {
        OwnerDeviceInput(device: device.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                         label: OwnerDevices.label(label) ?? label.trimmingCharacters(in: .whitespacesAndNewlines),
                         address: address.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The same device with the `team.json` name that its label gives it, when it has none of its own.
    public func named(taken: [String]) -> Self {
        var value = normalized
        guard value.device.isEmpty, OwnerDevices.label(value.label) != nil else { return value }
        value.device = OwnerDevices.name(from: value.label, taken: taken)
        return value
    }

    /// Why the hub would refuse this device, or nil. `existing` is the list that the page read.
    public func problem(existing: [OwnerDevice], limit: Int) -> String? {
        let value = normalized
        guard OwnerDevices.isName(value.device) else {
            return String(l10n: "Use a name of 2 to 31 characters: a-z, 0-9 and -, starting with a letter.")
        }
        guard !existing.contains(where: { $0.device == value.device }) else {
            return String(l10n: "A device with this name is in Founderizer. Open it instead, or use another name.")
        }
        guard OwnerDevices.label(value.label) != nil else { return String(l10n: "Give a label of 1 to 40 characters on one line.") }
        guard OwnerDevices.isAddress(value.address) else {
            return String(l10n: "Give the device's own address on your private network, for example 100.84.1.20.")
        }
        guard !existing.contains(where: { $0.address == value.address }) else {
            return String(l10n: "Another device has this address. Each device needs its own.")
        }
        guard existing.count < limit else { return String(l10n: "Founderizer takes \(limit) devices. Remove one before you add another.") }
        return nil
    }

    public func payload() throws -> String { String(decoding: try JSONEncoder().encode(normalized), as: UTF8.self) }
}

/// **The code that carries its hub** (F7 B3 of the owner's feedback of 22 November 2026, and the owner's answer of that day:
/// "The code carries the hub's address: 13 characters, nothing new leaves the fleet"). A phone that is in no fleet yet
/// does not know its hub, so a typed code of 8 characters cannot reach it. For a hub at
/// `http://<an IPv4 address in 100.64.0.0/10>:8765` (a hub on Tailscale, at the hub's port) the code is 13 characters,
/// `AAAAA-CCCC-CCCC`: 5 for the address, then the hub's own code of 8. The 5 hold 25 bits: the 22 bits of the address's
/// place in 100.64.0.0/10, then 3 check bits, the CRC-3 (x³ + x + 1) of those 22 bits and of the 40 bits of the code,
/// so that most typing faults in any of the 13 characters are refused before any request. A hub at another port, name
/// or address keeps the code of 8, and the picture is its way. The hub does not change: a device sends it the 8.
/// `app/vectors/join-code.json` (`makers/join_code.py`, a second writing of the same rule in Python) holds both
/// directions for the phone's and the PC's readers. (`JoinCode` in Servers.swift is another thing: a server's code to
/// join the fleet.)
public enum PairingCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    /// The hub's port, which the 13 characters do not carry.
    public static let port = 8765
    /// 100.64.0.0/10, Tailscale's addresses: the first 10 bits of each address in it.
    static let network: UInt32 = 100 << 24 | 64 << 16

    /// What a device types for `code` of the hub at `hub`: 13 characters for a hub that the rule takes, else `code`
    /// itself. A text that is no code of the hub (`OwnerDevices.isCode`) also stays as it is.
    public static func shown(hub: URL, code: String) -> String {
        guard OwnerDevices.isCode(code), let place = place(of: hub) else { return code }
        let values = code.compactMap { alphabet.firstIndex(of: $0) }
        let head = place << 3 | check(place, values)
        return String((0..<5).map { alphabet[Int(head >> (20 - 5 * UInt32($0)) & 31)] }) + "-" + code
    }

    /// What a person typed, read: hyphens and white space drop out, and a to z count as capitals.
    public enum Typed: Equatable, Sendable {
        /// 13 characters: the hub that they carry, and its code as `XXXX-XXXX`.
        case withHub(URL, code: String)
        /// 8 characters: a code for the hub that the device knows already, as `XXXX-XXXX`.
        case code(String)
    }

    /// The code points that `read` drops between the groups of a code: "-" and Unicode's White_Space characters, the
    /// set of .NET's `char.IsWhiteSpace` on the PC (PairingCode.cs) and of the vector's maker.
    static let gaps: Set<UInt32> = {
        var all: Set<UInt32> = [0x2D, 0x20, 0x85, 0xA0, 0x1680, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000]
        all.formUnion(0x09...0x0D)
        all.formUnion(0x2000...0x200A)
        return all
    }()
    /// The alphabet's code points, in its order.
    static let points: [UInt32] = alphabet.flatMap { $0.unicodeScalars.map(\.value) }

    /// The hub and the code that `typed` holds, or nil: a character outside the hub's alphabet, a length that is not
    /// 8 or 13, or 13 characters whose check bits do not match (a typing fault, which goes to no address). It reads one
    /// code point at a time, as the PC and the vector's maker do: `gaps` drop out, only a to z become capitals, and
    /// every other code point outside the alphabet is refused. A reader of Characters takes more: `uppercased()` makes
    /// the sharp s SS and the long s S, a Character compares by canonical equivalence (the Kelvin sign U+212A is K),
    /// and a space with a combining mark is one Character that `isWhitespace` drops.
    public static func read(_ typed: String) -> Typed? {
        var values: [Int] = []
        for scalar in typed.unicodeScalars where !gaps.contains(scalar.value) {
            let point = (0x61...0x7A).contains(scalar.value) ? scalar.value - 0x20 : scalar.value
            guard let value = points.firstIndex(of: point) else { return nil }
            values.append(value)
        }
        switch values.count {
        case 8:
            return .code(code(values))
        case 13:
            let head = values[0..<5].reduce(UInt32(0)) { $0 << 5 | UInt32($1) }
            let rest = Array(values[5...])
            guard head & 7 == check(head >> 3, rest) else { return nil }
            return .withHub(hub(head >> 3), code: code(rest))
        default:
            return nil
        }
    }

    /// The place of `hub`'s address in 100.64.0.0/10 (22 bits), or nil for a hub that the rule does not take. The rule
    /// takes only the text `http://<the address's own dotted form>:8765`, with one "/" at its end or none, as the PC
    /// and the vector's maker read it: no path, user, query or fragment, also an empty one. `URL` takes a
    /// percent-encoded host, the port 08765 and the path "//" as the same host, port and path, and the 13 characters
    /// would then give back another text: so the URL's whole text is compared, byte by byte.
    static func place(of hub: URL) -> UInt32? {
        guard let host = hub.host, let address = IPv4Address(host), address.rawValue.count == 4 else { return nil }
        let value = address.rawValue.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        let written = "http://\(dotted(value)):\(port)", text = hub.absoluteString.utf8
        guard text.elementsEqual(written.utf8) || text.elementsEqual((written + "/").utf8),
              value >> 22 == network >> 22 else { return nil }
        return value & 0x3F_FFFF
    }

    static func hub(_ place: UInt32) -> URL {
        URL(string: "http://\(dotted(network | place)):\(port)")!
    }

    static func dotted(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String(value >> UInt32($0) & 255) }.joined(separator: ".")
    }

    static func code(_ values: [Int]) -> String {
        let text = String(values.map { alphabet[$0] })
        return String(text.prefix(4)) + "-" + String(text.suffix(4))
    }

    /// The CRC-3 with the polynomial x³ + x + 1 of the address's 22 bits, then the 5 bits of each character of the
    /// code, each from its highest bit: the remainder of those bits, followed by three zeros, divided by 1011.
    static func check(_ place: UInt32, _ values: [Int]) -> UInt32 {
        var bits = (0..<22).map { place >> (21 - UInt32($0)) & 1 }
        for value in values { bits += (0..<5).map { UInt32(value) >> (4 - UInt32($0)) & 1 } }
        var remainder: UInt32 = 0
        for bit in bits + [0, 0, 0] {
            remainder = remainder << 1 | bit
            if remainder & 0b1000 != 0 { remainder ^= 0b1011 }
        }
        return remainder
    }
}

/// **A phone's signing key, bound to the Mac's QR** (owner feature `door_calls`, API 1.81). The QR carries `bind`, 32
/// random bytes in base64url, which only the picture holds. At enrollment the phone sends its own P-256 key with
/// HMAC-SHA256(key: bind, data: the key's 65 bytes), and this Mac, which kept `bind`, checks that HMAC before it signs
/// the key's certificate with the owner key. The hub never sees `bind`, so it can forge no binding of a key of its own.
public enum DeviceBinding {
    /// A new one-time value for one QR.
    public static func newBind() -> String {
        base64url(Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) }))
    }

    /// The binding of a public key (standard base64 of `04 || X || Y`) to `bind`, as standard base64, or nil for a
    /// value that is not one.
    public static func binding(bind: String, key: String) -> String? {
        guard let secret = unbase64url(bind), secret.count == 32, let point = Data(base64Encoded: key),
              point.count == 65, point.first == 0x04 else { return nil }
        let mac = HMAC<SHA256>.authenticationCode(for: point, using: SymmetricKey(data: secret))
        return Data(mac).base64EncodedString()
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func unbase64url(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while standard.count % 4 != 0 { standard += "=" }
        return Data(base64Encoded: standard)
    }
}

/// **The one-time values of the QRs that this Mac drew**, kept for an hour after their code stops working, so that a
/// phone that enrolled while the page was closed is certified the next time the page reads the hub. One is dropped once
/// it certified a key. They live in this Mac's preferences: whoever reads those holds the owner key already.
public enum DeviceBinds {
    static let key = "deviceBinds"

    public static func remember(_ bind: String, until: Double, in defaults: UserDefaults = AppDefaults.store) {
        var all = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        all[bind] = until
        defaults.set(all, forKey: key)
    }

    public static func all(now: Double = Date().timeIntervalSince1970, in defaults: UserDefaults = AppDefaults.store) -> [String] {
        let all = (defaults.dictionary(forKey: key) as? [String: Double] ?? [:]).filter { $0.value > now }
        defaults.set(all, forKey: key)
        return all.keys.sorted()
    }

    public static func forget(_ bind: String, in defaults: UserDefaults = AppDefaults.store) {
        var all = defaults.dictionary(forKey: key) as? [String: Double] ?? [:]
        all[bind] = nil
        defaults.set(all, forKey: key)
    }
}

