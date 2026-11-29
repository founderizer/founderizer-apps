import CryptoKit
import Foundation

/// **The contract of a member's link, on the member's side** (Founderizer for Teams, design 4, piece 5a; the contract is
/// agent-sharing-spec.md 3.1 to 3.5, with design 4's corrections). The hub's copy is `teams_links.py`; both are held to
/// the one file of test vectors, `app/vectors/agent-sharing-vectors.json`, which the hub's, this app's and the Windows
/// app's tests read.
///
/// X25519 (RFC 7748), HKDF-SHA256 (RFC 5869) and ChaCha20-Poly1305 (RFC 8439) are CryptoKit's. A sealed message is
/// `nonce ‖ sealed bytes ‖ tag`, as `ChaChaPoly.SealedBox.combined` writes it and `push.seal` in the hub.
///
/// **What comes from the other side is data.** A name, an agent's id, a code word and a text are checked here and drawn
/// as text; no path, no key of a store and no sentence in the app's own voice is made from any of them (spec 6.2).
public enum SharedLinkWire {
    /// The start of each label of HKDF: the ASCII text `fz-link/1 `, with its one space at the end.
    public static let label = Data("fz-link/1 ".utf8)
    /// A plain text is padded with spaces up to a multiple of this many bytes before it is sealed.
    public static let padStep = 256
    /// What a seal adds: a nonce of 12 bytes and a tag of 16.
    public static let sealBytes = 28
    /// The bytes of one sealed message at most.
    public static let sealedMost = 20480
    /// Levels of arrays and objects in an opened message at most (the hub's DEPTH_MOST).
    public static let depthMost = 32
    /// Code points of a message's text at most (`too_long` past it). The hub counts code points as Python's `len` does,
    /// so the app counts `unicodeScalars`, never `String.count` (graphemes) or UTF-16 units.
    public static let textMost = 4000
    /// The highest number that the mailbox (JavaScript) writes exactly.
    public static let nMost = (1 << 53) - 1

    // ------------------------------------------------------------------------------------------- encodings (3.1)

    /// base64url with no padding (RFC 4648, 5).
    public static func b64u(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The bytes of a b64u text that holds exactly `length` bytes, in its one form (no padding, no other alphabet, no
    /// stray bits); nil for any other text.
    public static func unb64u(_ text: String, length: Int = 32) -> Data? {
        guard text.utf8.allSatisfy({ isB64u($0) }) else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), data.count == length, b64u(data) == text else { return nil }
        return data
    }

    /// The bytes of a text in standard base64 with its padding, read strictly: no space, no line break and only its
    /// one form (the hub writes `proof`, a message's `data` and a logo's PNG so).
    public static func unbase64(_ text: String) -> Data? {
        guard let data = Data(base64Encoded: text), data.base64EncodedString() == text else { return nil }
        return data
    }

    private static func isB64u(_ byte: UInt8) -> Bool {
        (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || (0x30...0x39).contains(byte) || byte == 0x2d
            || byte == 0x5f
    }

    /// Lower-case hex.
    public static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// The fleet's id of a licence (`fleet` of `list` and of the offer): 16 lower-case hex characters, or nil.
    public static func fleetID(_ text: String?) -> String? {
        guard let text, text.utf8.count == 16,
              text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else { return nil }
        return text
    }

    /// True for a box id: 32 lower-case hex characters.
    public static func isBox(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    // ------------------------------------------------------------------------------------------- the primitives

    /// HKDF-SHA256 of RFC 5869.
    public static func hkdf(salt: Data, ikm: Data, info: Data, length: Int) -> Data {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info,
                               outputByteCount: length).withUnsafeBytes { Data($0) }
    }

    /// `dh`: X25519 of our private key and the other end's public key; nil for a public key that CryptoKit refuses, and
    /// for a shared secret of 32 zero bytes (RFC 7748, 6.1), which a key of small order gives: then the link key would
    /// come from public values alone.
    public static func shared(private privateKey: Data, public publicKey: Data) -> Data? {
        guard privateKey.count == 32, publicKey.count == 32,
              let mine = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey),
              let theirs = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: publicKey),
              let secret = try? mine.sharedSecretFromKeyAgreement(with: theirs)
        else { return nil }
        let dh = secret.withUnsafeBytes { Data($0) }
        return dh.count == 32 && dh.contains(where: { $0 != 0 }) ? dh : nil
    }

    /// The public key of an X25519 private key of 32 bytes.
    public static func publicKey(_ privateKey: Data) -> Data? {
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKey))?.publicKey.rawRepresentation
    }

    // ------------------------------------------------------------------------------------------- the link's keys (3.3)
    //
    // The keys of a link after its join, as today's hub and vectors make them. The join that makes `K` (Teams' new
    // handshake, a-join-wire.md) is a later piece: its `ts` takes the place of `inv` as the salt in 5a-join, after Chat and
    // files' a2 puts its vectors on main. Until then nothing here changes.

    /// `K`, the key of one device's link, from the secret, the salt (`inv`), `dh` and the device's public key.
    public static func linkKey(secret: Data, inv: Data, dh: Data, deviceKey: Data) -> Data {
        hkdf(salt: secret, ikm: dh, info: label + Data("link".utf8) + inv + deviceKey, length: 32)
    }

    /// The keys and the boxes of one link, from `K`.
    public struct LinkKeys: Equatable, Sendable {
        public let up: Data, down: Data, end: Data
        public let boxUp: String, boxDown: String
    }

    public static func linkKeys(inv: Data, k: Data) -> LinkKeys {
        func key(_ info: String, _ length: Int) -> Data { hkdf(salt: inv, ikm: k, info: label + Data(info.utf8), length: length) }
        return LinkKeys(up: key("app to hub", 32), down: key("hub to app", 32), end: key("ended", 32),
                        boxUp: hex(key("box app to hub", 16)), boxDown: hex(key("box hub to app", 16)))
    }

    // ------------------------------------------------------------------------------------------- seal and open (3.1)

    /// The bytes that are sealed: the JSON's bytes, then spaces up to the next multiple of `padStep`.
    public static func pad(_ json: String) -> Data {
        var data = Data(json.utf8)
        data.append(contentsOf: [UInt8](repeating: 0x20, count: (padStep - data.count % padStep) % padStep))
        return data
    }

    /// The bytes of a message once it is padded and sealed: what `sealedMost` bounds.
    public static func sealedSize(_ json: String) -> Int { pad(json).count + sealBytes }

    public enum SealError: Error, Equatable { case tooLarge }

    /// One message, padded and sealed with `key` and a new random nonce. A message over `sealedMost` throws before any
    /// work of the cipher (the code `too_long` for a member's text).
    public static func seal(_ key: Data, _ json: String) throws -> Data { try seal(key, json, nonce: nil) }

    /// `seal` with a given nonce: only a test's, which holds the bytes to the vectors.
    static func seal(_ key: Data, _ json: String, nonce: Data?) throws -> Data {
        let data = pad(json)
        guard data.count + sealBytes <= sealedMost else { throw SealError.tooLarge }
        let box = try nonce.map { try ChaChaPoly.seal(data, using: SymmetricKey(data: key), nonce: ChaChaPoly.Nonce(data: $0)) }
            ?? ChaChaPoly.seal(data, using: SymmetricKey(data: key))
        return box.combined
    }

    /// The message (a JSON object) that `key` opens from `data`; nil for bytes that are too many, that this key does not
    /// open, or that hold no JSON object of the contract (no UTF-8, more than `depthMost` levels). The size is checked
    /// first, and no word is read before the tag.
    public static func open(_ key: Data, _ data: Data) -> SharedLinkMessage? {
        openBytes(key, data).flatMap { SharedLinkMessage(json: $0) }
    }

    /// The padded plain bytes that `key` opens from `data`, or nil.
    static func openBytes(_ key: Data, _ data: Data) -> Data? {
        guard data.count <= sealedMost, data.count > sealBytes,
              let box = try? ChaChaPoly.SealedBox(combined: data) else { return nil }
        return try? ChaChaPoly.open(box, using: SymmetricKey(data: key))
    }

    /// True when the JSON has more than `depthMost` levels of arrays and objects outside its strings: read before the
    /// parser, which would build each level.
    static func tooDeep(_ bytes: Data) -> Bool {
        var depth = 0, quoted = false, escaped = false
        for byte in bytes {
            if quoted {
                if escaped { escaped = false } else if byte == 0x5c { escaped = true } else if byte == 0x22 { quoted = false }
            } else if byte == 0x22 {
                quoted = true
            } else if byte == 0x5b || byte == 0x7b {
                depth += 1
                if depth > depthMost { return true }
            } else if byte == 0x5d || byte == 0x7d {
                depth -= 1
            }
        }
        return false
    }

    /// A member's text as the hub takes it: not empty, at most `textMost` code points (spec 3.6: `not_text`,
    /// `too_long`). The sealed size is the second limit, which `seal` checks.
    public static func textProblem(_ text: String) -> String? {
        if text.isEmpty { return "not_text" }
        return text.unicodeScalars.count > textMost ? "too_long" : nil
    }
}

// ----------------------------------------------------------------------------------------------- the JSON of the wire

/// **A message to write**, with its keys in the protocol's order, written as the hub writes it: UTF-8 with no escape of
/// a character that is not ASCII and none of `/`, no space, and Python's escapes of the rest (spec 3.1). Foundation's
/// writers order keys their own way and escape `/`, so the app writes its messages here, and the vectors' entries of
/// `write_and_compare` hold it to the hub's bytes.
public indirect enum SharedLinkJSON: Sendable {
    case text(String)
    case number(Int)
    case flag(Bool)
    case null
    case list([SharedLinkJSON])
    case object([(String, SharedLinkJSON)])

    public var written: String {
        switch self {
        case .text(let text): return Self.quoted(text)
        case .number(let number): return String(number)
        case .flag(let flag): return flag ? "true" : "false"
        case .null: return "null"
        case .list(let items): return "[" + items.map(\.written).joined(separator: ",") + "]"
        case .object(let fields): return "{" + fields.map { Self.quoted($0.0) + ":" + $0.1.written }.joined(separator: ",") + "}"
        }
    }

    /// A JSON string as Python's `json.dumps(..., ensure_ascii=False)` writes it.
    static func quoted(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            default:
                if scalar.value < 0x20 {
                    out += String(format: "\\u%04x", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

/// **A message that was opened**: a JSON object, read by its keys. A key that the app does not know is ignored (spec
/// 3.1), and each value is read strictly: a whole number is no flag and no fraction, a text is a text.
public struct SharedLinkMessage: @unchecked Sendable {
    let fields: [String: Any]

    /// The object of a JSON text with its trailing spaces (the padding), or nil.
    public init?(json: Data) {
        var bytes = json
        while bytes.last == 0x20 { bytes.removeLast() }
        guard !SharedLinkWire.tooDeep(bytes), String(data: bytes, encoding: .utf8) != nil,
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { return nil }
        fields = object
    }

    init(fields: [String: Any]) { self.fields = fields }

    public func text(_ key: String) -> String? { fields[key] as? String }

    /// A whole number from 0 to 2^53 − 1; nil for a flag, a fraction or anything else.
    public func whole(_ key: String) -> Int? { Self.whole(fields[key]) }

    public func flag(_ key: String) -> Bool? {
        guard let number = fields[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }

    public func object(_ key: String) -> SharedLinkMessage? {
        (fields[key] as? [String: Any]).map { SharedLinkMessage(fields: $0) }
    }

    public func objects(_ key: String) -> [SharedLinkMessage]? {
        (fields[key] as? [Any]).map { $0.compactMap { ($0 as? [String: Any]).map { SharedLinkMessage(fields: $0) } } }
    }

    public func has(_ key: String) -> Bool { fields[key] != nil }

    public func isNull(_ key: String) -> Bool { fields[key] is NSNull }

    static func whole(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, !(number is NSDecimalNumber), CFGetTypeID(number) == CFNumberGetTypeID(),
              !CFNumberIsFloatType(number)
        else { return nil }
        let value = number.int64Value
        guard value >= 0, value <= Int64(SharedLinkWire.nMost), number == NSNumber(value: value) else { return nil }
        return Int(value)
    }
}

// ----------------------------------------------------------------------------------------------- names (3.4, 6.2; D75)

/// **A name from the other side, and how the app shows an agent of a link.**
public enum SharedLinkNames {
    /// Characters of a name from the other side (`from`, `name`, `role`, a person's and a company's name).
    public static let most = 60
    /// Characters of an agent's id in `list`, which the app keeps as text and makes no path or key from.
    public static let agentMost = 64

    /// **True for a name as the spec takes it** (3.4, 6.2): 1 to `most` code points, not only spaces, and none of them a
    /// control, format or direction character, nor a separator of lines or paragraphs, a surrogate, a private one or
    /// one with no meaning yet. Such a name is refused, never cleaned: the hub's `name_ok` is the same rule.
    public static func ok(_ text: String, most: Int = most) -> Bool {
        let scalars = text.unicodeScalars
        guard (1...most).contains(scalars.count), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return scalars.allSatisfy { scalar in
            switch scalar.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned: false
            default: true
            }
        }
    }

    /// A role from the other side: empty, or a name.
    public static func roleOK(_ text: String) -> Bool { text.isEmpty || ok(text) }

    /// An agent's id from `list`: 1 to `agentMost` code points with no control, format or direction character.
    public static func agentOK(_ text: String) -> Bool { ok(text, most: agentMost) }
}

/// **What runs an agent** (`ai` of an agent of `list` and of the offer; agent-sharing-spec.md 3.6 notes, b9-phone-members
/// 10.8): `{"maker":"own"|"anthropic"|"openai"|"xai"|"google"|"none"}`, or a maker of the eight (or null) with `via`, a
/// route of the three. The app turns it into its own words; a value that it does not know reads as `{"maker":"none"}`.
public struct SharedAgentAI: Codable, Equatable, Sendable {
    /// The maker, or nil for a route that names none.
    public let maker: String?
    /// The route, or nil.
    public let via: String?

    public init(maker: String?, via: String?) {
        self.maker = maker
        self.via = via
    }

    /// A value that the app does not know.
    public static let unknown = SharedAgentAI(maker: "none", via: nil)
    static let alone: Set<String> = ["own", "anthropic", "openai", "xai", "google", "none"]
    static let makers: Set<String> = ["anthropic", "openai", "google", "xai", "deepseek", "meta", "mistral", "qwen"]
    static let routes: Set<String> = ["openrouter", "ollama-cloud", "opencode-go"]

    /// The `ai` of an entry: nil when the entry has none (a hub before it), `unknown` for a value of another form.
    public static func of(_ entry: SharedLinkMessage) -> SharedAgentAI? {
        guard entry.has("ai") else { return nil }
        guard let ai = entry.object("ai") else { return .unknown }
        if ai.has("via") {
            guard let via = ai.text("via"), routes.contains(via) else { return .unknown }
            if ai.isNull("maker") { return SharedAgentAI(maker: nil, via: via) }
            guard let maker = ai.text("maker"), makers.contains(maker) else { return .unknown }
            return SharedAgentAI(maker: maker, via: via)
        }
        guard let maker = ai.text("maker"), alone.contains(maker) else { return .unknown }
        return SharedAgentAI(maker: maker, via: nil)
    }
}

/// **An agent of a link, as the member reads it** (the coordinator's decisions D75 and D78, the owner's F16): in a list
/// or a header its name with its role in grey ("Atlas · Customer Support"), and in a sentence "Name (Role)"
/// ("Atlas (Customer Support)"); the name alone for an agent with no role, and the role alone where one word of the role
/// is the name ("Studio Ops" for Studio), as the hub's `label` reads it. The app makes both from the two fields `name`
/// and `role`, and never draws the other side's text as a sentence of its own.
public struct SharedAgentName: Equatable, Sendable, Codable {
    public let name: String
    public let role: String

    public init(name: String, role: String) {
        self.name = name
        self.role = role
    }

    /// Where the role holds the name, the role stands alone.
    var roleSaysName: Bool {
        !role.isEmpty && role.lowercased().split { !$0.isLetter && !$0.isNumber }.contains(Substring(name.lowercased()))
    }

    /// The words in the line of a list or a header, in the primary colour.
    public var title: String { roleSaysName ? role : name }
    /// The role after the middle dot, in grey; nil when there is none to show.
    public var grey: String? { role.isEmpty || roleSaysName ? nil : role }
    /// "Name · Role" as one text, for a place that has one colour (an accessibility label).
    public var line: String { grey.map { title + " · " + $0 } ?? title }
    /// "Name (Role)", for a sentence.
    public var sentence: String { grey.map { title + " (" + $0 + ")" } ?? title }
}

// ----------------------------------------------------------------------------------------------- a member's ping (B9)

/// **A ping to a member's phone, in its member form** (B9's m1, `member` of `app/vectors/agent-sharing-vectors.json`):
/// the open part is `{"aps":{"alert":{"loc-key":"shared-reply"},"mutable-content":1},"sealed":…}` with no other key (our
/// side may add `aps.sound` with the value `default`, and never a badge: no hub sets the number on a member's icon),
/// and the sealed part, which the seal key of one link opens, says `{"t":"news","agent","n"}`: what a tap needs to
/// open that chat (B9 10.7, the platform's MEMBER_APS, and the iPhone's `PingForm`).
///
/// **The rule that tells the two forms apart** (the vectors' `forms`): the link keys are tried on the member form only,
/// and what one opens is read in the member form only: an agent and a number, never a `need`, an option or a title,
/// whatever the part holds, so a company's hub can make a member's phone show no button and send nothing. The owner's
/// form (`need` and `db` beside `aps`, the alert's title "Needs you") never meets a link key. The phone's own words show
/// for each member ping ("New reply in a shared chat"), also when no key opens it.
public enum SharedLinkPing {
    /// The alert's word of a member ping, which the phone's own table turns into its sentence.
    public static let word = "shared-reply"

    /// A new row of one chat of one link.
    public struct News: Equatable, Sendable {
        public let link: UUID
        public let agent: String
        public let n: Int
    }

    /// The news of a payload in the member form that one of `keys` (each link's seal key) opens; nil for the owner's
    /// form, for any other form, and for a part that no key opens.
    public static func open(_ payload: Data, keys: [(link: UUID, seal: Data)]) -> News? {
        guard let top = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              Set(top.keys) == ["aps", "sealed"], let aps = top["aps"] as? [String: Any],
              Set(aps.keys).isSubset(of: ["alert", "mutable-content", "sound"]),
              aps["sound"] == nil || aps["sound"] as? String == "default",
              let alert = aps["alert"] as? [String: Any], alert.count == 1, alert["loc-key"] as? String == word,
              SharedLinkMessage.whole(aps["mutable-content"]) == 1,
              let text = top["sealed"] as? String, let sealed = SharedLinkWire.unbase64(text) else { return nil }
        for (link, seal) in keys where seal.count == 32 {
            guard let message = SharedLinkWire.open(seal, sealed) else { continue }
            guard message.text("t") == "news", let agent = message.text("agent"), SharedLinkNames.agentOK(agent),
                  let n = message.whole("n"), n >= 1 else { return nil }
            return News(link: link, agent: agent, n: n)
        }
        return nil
    }
}

// ----------------------------------------------------------------------------------------------- the join's offer

/// **The offer of Teams' join, as the device reads it** (`a-join-wire.md` section 5, step 2; its section 10 for this
/// client): the hub's answer to a device's `hello` in the code's box. Only the model is here: the join's own client half
/// (its states, its `hello`, `accept` and number) is a later piece, after Chat and files' a1 and a2, and it gives what
/// it holds to `SharedLinks.adopt(_:now:)`.
///
/// An offer is taken only when it names this device's own key in `to` and its own `commit`, and says the owner's
/// `digits` (10, `SharedLinkOffer.digits`). Its
/// `role` and `person` can be null (a person's code, a role's code, a device code); `agents` are the names of the agents
/// that the code reaches, 16 at most, each with its role, which can be empty. The device keeps the offer's bytes as they
/// opened (`bytes`, its pad's spaces taken off), because the keys of the join hash them (`oh`) and the JSON is never
/// written again.
public struct SharedLinkOffer: Equatable, Sendable {
    public enum Purpose: String, Sendable { case join, device }

    /// The hub's key of this ask.
    public let hubKey: Data
    /// `r_h`, the hub's value of this ask.
    public let value: Data
    public let purpose: Purpose
    /// The owner's name.
    public let from: String
    /// The role of a role's code, or nil.
    public let role: String?
    /// The person of a person's code and of a device code, or nil.
    public let person: String?
    public let agents: [Agent]
    public let company: SharedLinkCompany?
    /// The fleet's id of its licence, which a phone seals its push value for: nil while the fleet holds no licence
    /// (agent-sharing-spec.md 3.6 notes).
    public let fleet: String?

    /// An agent of the offer: its name and role, and what runs it.
    public struct Agent: Equatable, Sendable {
        public let words: SharedAgentName
        public let ai: SharedAgentAI?
    }
    /// The sign-in that the code asks for, or nil.
    public let signin: String?
    /// The offer's plain bytes as they opened, with the pad's spaces taken off their end.
    public let bytes: Data

    /// The agents of an offer at most.
    public static let agentsMost = 16
    /// The length of the number that the owner types (the owner's answer to q29 of 28 November 2026: "B: 10 digits,
    /// "48291 37506""; a-join-wire.md 3): the device refuses an offer with any other `digits`.
    public static let digits = 10
    /// Digit characters (Nd, Nl, No) that one text of the join page holds at most (a-join-wire.md 10): so no number of
    /// the owner's length can stand in a name, and "Studio 54", "Level 2" and "Studio 2024" pass.
    public static let digitsInText = 4

    /// True for a text of the join page: at most 60 code points, and at most `digitsInText` digit characters.
    public static func pageText(_ text: String) -> Bool {
        text.unicodeScalars.count <= SharedLinkNames.most && text.unicodeScalars.filter { scalar in
            switch scalar.properties.generalCategory {
            case .decimalNumber, .letterNumber, .otherNumber: true
            default: false
            }
        }.count <= digitsInText
    }

    /// The offer of the opened plain bytes `plain`, for the device whose public key is `deviceKey` and whose `hello`
    /// sent `commit`; nil for each other message, for an offer that names another device or another commit, and for an
    /// offer one of whose texts (the company, the owner's name, the role, the person, each agent's name, role and label)
    /// breaks the names' rule or `pageText`: a bad part refuses the whole offer, as the join trusts what this gives.
    public init?(plain: Data, deviceKey: Data, commit: Data) {
        var bytes = plain
        while bytes.last == 0x20 { bytes.removeLast() }
        guard let message = SharedLinkMessage(json: bytes), message.text("t") == "offer",
              message.text("to") == SharedLinkWire.b64u(deviceKey), message.text("commit") == SharedLinkWire.b64u(commit),
              message.whole("digits") == Self.digits,
              let hubKey = message.text("key").flatMap({ SharedLinkWire.unb64u($0) }),
              let value = message.text("value").flatMap({ SharedLinkWire.unb64u($0) }),
              let purpose = message.text("for").flatMap({ Purpose(rawValue: $0) }),
              let from = message.text("from"), SharedLinkNames.ok(from), Self.pageText(from),
              let role = Self.nameOrNull(message, "role"), let person = Self.nameOrNull(message, "person"),
              !message.has("fleet") || message.isNull("fleet") || SharedLinkWire.fleetID(message.text("fleet")) != nil,
              let list = message.objects("agents"),
              message.isNull("signin") || ["google", "microsoft"].contains(message.text("signin") ?? "")
        else { return nil }
        guard list.count <= Self.agentsMost, (message.fields["agents"] as? [Any])?.count == list.count else { return nil }
        var agents: [Agent] = []
        for entry in list {
            // the label joins name and role (up to 123 characters) and is never drawn: the page's rule is for the name and
            // the role (an agent "Ops 2024" with the role "Team 12" passes)
            guard let name = entry.text("name"), SharedLinkNames.ok(name), Self.pageText(name),
                  let agentRole = entry.text("role"), SharedLinkNames.roleOK(agentRole), Self.pageText(agentRole) else {
                return nil
            }
            agents.append(Agent(words: SharedAgentName(name: name, role: agentRole), ai: SharedAgentAI.of(entry)))
        }
        // the company: an object or null; a name that is there must be a name of the page
        let company: SharedLinkCompany?
        if message.isNull("company") {
            company = nil
        } else {
            guard let object = message.object("company") else { return nil }
            if let name = object.fields["name"], !(name is NSNull) {
                guard let text = name as? String, SharedLinkNames.ok(text), Self.pageText(text) else { return nil }
            }
            company = SharedLinkCompany.read(object)
        }
        self.hubKey = hubKey
        self.value = value
        self.purpose = purpose
        self.from = from
        self.role = role.value
        self.person = person.value
        self.agents = agents
        self.company = company
        self.fleet = SharedLinkWire.fleetID(message.text("fleet"))
        self.signin = message.text("signin")
        self.bytes = bytes
    }

    /// A key that holds a name or null: `.some(nil)` for null, `.some(name)` for a name, nil for anything else and for
    /// a key that is not there.
    struct Named { let value: String? }

    static func nameOrNull(_ message: SharedLinkMessage, _ key: String) -> Named? {
        if message.isNull(key) { return Named(value: nil) }
        guard let text = message.text(key), SharedLinkNames.ok(text), pageText(text) else { return nil }
        return Named(value: text)
    }
}
