import Foundation

/// **The app's own words of the member's links and of the owner's join item**, in the device's language
/// (`app/Localization/`; the Spanish of design 4, 4.5). The other fleet gives names and codes, never a sentence: each
/// line here is the app's, with a name of the other side as its one value.
public enum SharedLinkWords {
    /// The line under a member's message that did not go, by the code of the hub's answer (spec 7.2). `newer` and
    /// `slow` have no line: the app reads the newer reply, or sends the message again. The line of `cannot_chat` is
    /// approved; the owner sees the lines of `too_long`, `limit` and `secret` before a view draws them (spec 7.2).
    public static func notSent(_ code: String, agent: SharedAgentName) -> String? {
        switch code {
        case "newer", "slow": nil
        case "cannot_chat": String(l10n: "Not sent. \(agent.sentence) cannot chat now.")
        case "too_long": String(l10n: "Not sent. The limit is 4,000 characters.")
        case "limit": String(l10n: "Not sent. You reached today's limit.")
        case "secret": String(l10n: "Not sent. The message held a saved secret.")
        default: String(l10n: "Not sent.")
        }
    }

    /// The word of a task's state in the member's task list, for its mark's hover and for VoiceOver (design 4, 4.3):
    /// words that the app has.
    public static func state(_ state: SharedJob.State) -> String {
        switch state {
        case .working: String(l10n: "Working")
        case .done: String(l10n: "Done")
        case .failed: String(l10n: "Failed")
        case .canceled: String(l10n: "Canceled")
        }
    }
}

/// **The owner's join item in the device's language** (the coordinator's D12, with the area Needs-you and the manager):
/// the hub writes a join item's words in English, and an app that knows the kind `join` draws its own from the item's
/// `join` field (the person's name), as it draws each word of its own. The answer words too ("Allowed", "Refuse",
/// "Ended"), so a Spanish owner never reads "Ended" in English on an answered card. What goes back to the hub stays the
/// hub's: the option's index, and the code that the owner types.
public struct NeedJoinWords: Equatable, Sendable {
    public let title: String
    public let why: String

    /// The words of an item of kind `join` whose `join` names its person; nil for each other item, which keeps the hub's.
    public init?(_ need: OwnerNeed) {
        // only today's form: an ended item (a told code, or R14's "<name> did not join") also names its person, and it
        // asks nothing now; an item of an ask (v19's `ask`) asks for a number, not a code: the hub's own words stand
        guard need.kind == "join", need.join?.ended != true, need.join?.ask == nil, let person = need.join?.person,
              !person.isEmpty else { return nil }
        title = String(l10n: "\(person)'s device asks to join")
        why = String(l10n: "Type the code that \(person) sees in Founderizer.")
    }

    /// An option of the item as the card shows it: the hub's one option, Refuse, in the device's language.
    public func option(_ option: String) -> String { option == "Refuse" ? String(l10n: "Refuse") : option }

    /// The item's answer as the answered card shows it: the hub's three words (Allowed, Refuse, Ended) in the device's
    /// language. The hub never stores the code itself as the answer.
    public func answer(_ answer: String) -> String {
        switch answer {
        case "Allowed": String(l10n: "Allowed")
        case "Refuse": String(l10n: "Refuse")
        case "Ended": String(localized: "Ended (a join item)", defaultValue: "Ended", bundle: Localized.bundle,
                             locale: Localized.digits)
        default: answer
        }
    }
}

/// **The field `join` of an owner's item of kind `join`** (owner API, Teams design 4, D12): today's hub gives the person
/// whose device asks (`{"person": name}`); the hub of a-join-wire.md v19 (section 8) gives one item for each ask, with
/// no `person`: `{"ask","name","role","kind","asked","alone","digits","licence":{"counts","free"},"proved","on"}`, and
/// after the let-in `confirm`; its ended items name the person: `{"ended":true,"person","role","day"}` (a told code)
/// and the same with `check` (R14's "<name> did not join"). **Each field is read on its own and is nil when it is absent or of another shape, and a
/// `join` that is no object gives no field:** one item never stops the read of the owner's state (the validator's
/// T5a-M4), and it draws no join part of its own (`NeedJoinWords` is nil with no `person`, so the hub's words stand).
public struct NeedJoin: Codable, Equatable, Sendable {
    /// Today's hub: the person whose device asks.
    public var person: String?
    /// v19: the ask's id, the name that the asker gave, the role of the code, and the device's kind (`mac`, ...).
    public var ask: String?, name: String?, role: String?, kind: String?
    /// v19: when the device asked.
    public var asked: Double?
    /// v19: false when two asks of the code were alive at one time (the app then shows the kind and the time).
    public var alone: Bool?
    /// v19: the length of the number that the owner types (the owner's 10).
    public var digits: Int?
    /// v19: whether the let-in takes a seat, and how many are free.
    public var licence: Licence?
    /// v19: the work account's proof, or nil.
    public var proved: Proof?
    /// v19: `role` for an ask on a group's code, `person` for one on the person's own code.
    public var on: String?
    /// v19, section 5b: the check's digits after the let-in.
    public var confirm: String?
    /// The hub of v19: true on an ended item (a told code, or a join that failed its check), which asks nothing now.
    public var ended: Bool?

    public struct Licence: Codable, Equatable, Sendable {
        public var counts: Bool?, free: Int?

        /// It throws only when the value is no object, so that `NeedJoin` reads it as nil.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            counts = (try? c.decodeIfPresent(Bool.self, forKey: .counts)) ?? nil
            free = (try? c.decodeIfPresent(Int.self, forKey: .free)) ?? nil
        }
    }

    public struct Proof: Codable, Equatable, Sendable {
        /// The sign-in that proved it (`google`, `microsoft`), when, and the address that was proved.
        public var by: String?, at: Double?, address: String?

        enum CodingKeys: String, CodingKey { case by, at, address = "for" }

        /// It throws only when the value is no object, so that `NeedJoin` reads it as nil.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            by = (try? c.decodeIfPresent(String.self, forKey: .by)) ?? nil
            at = (try? c.decodeIfPresent(Double.self, forKey: .at)) ?? nil
            address = (try? c.decodeIfPresent(String.self, forKey: .address)) ?? nil
        }
    }

    public init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        func soft<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? { c.flatMap { (try? $0.decodeIfPresent(type, forKey: key)) ?? nil } }
        person = soft(String.self, .person)
        ask = soft(String.self, .ask)
        name = soft(String.self, .name)
        role = soft(String.self, .role)
        kind = soft(String.self, .kind)
        asked = soft(Double.self, .asked)
        alone = soft(Bool.self, .alone)
        digits = soft(Int.self, .digits)
        licence = soft(Licence.self, .licence)
        proved = soft(Proof.self, .proved)
        on = soft(String.self, .on)
        confirm = soft(String.self, .confirm)
        ended = soft(Bool.self, .ended)
    }
}

// ----------------------------------------------------------------------------------------------- the 4-digit step

/// **The 4-digit step of a person's own Connect** (the owner's yes of 26 November 2026 to the Channels page, question
/// 2): in a member's own app, Connect of a chat app shows a code that the person sends from that chat app to the agent;
/// the agent's answer there says four digits, which the person types back in the app, so the account is proved theirs.
///
/// **The seam.** The hub's ops of this step come with Chat and files' Channels piece 1, which is not passed yet, so no
/// request of it goes: `ops` is nil until their names are known, and then the step sends them through the link's own
/// request path (`SharedLinks.ask(_:op:fields:now:)`, whose answer `SharedLinks.answer(_:request:)` gives), with no
/// change of the engine. What needs no op is here now: the four digits as the person types them.
public enum SharedLinkConnect {
    /// The names of the hub's ops of the step, once Chat and files' piece 1 gives them.
    public struct Ops: Equatable, Sendable {
        /// The op that starts a Connect for one chat app, and answers its code and its time.
        public let start: String
        /// The op that carries the four digits, and answers whether the account is the person's now.
        public let digits: String
    }

    /// nil: no op of the step is known yet, and the app sends none.
    public static let ops: Ops? = nil

    /// Chat apps that no member app offers at the launch (B9 10.21, point 4).
    public static let outAtLaunch: Set<String> = ["discord"]

    /// The chat apps of the hub's list that Connect offers, in its order: each but those out at the launch.
    public static func offered(_ apps: [String]) -> [String] { apps.filter { !outAtLaunch.contains($0.lowercased()) } }

    /// The language of the app's own screens, which Connect sends (B9 10.21, point 5): `es` while the screens are in
    /// Spanish, else `en`, as the system picks it from the build's languages and the person's own.
    public static var language: String {
        language(localizations: Localized.bundle.localizations, preferences: Locale.preferredLanguages)
    }

    static func language(localizations: [String], preferences: [String]) -> String {
        let shown = Bundle.preferredLocalizations(from: localizations, forPreferences: preferences).first ?? "en"
        return shown.lowercased().hasPrefix("es") ? "es" : "en"
    }

    /// The four digits that the person typed, or nil: four ASCII digits, with spaces taken out (a digit of another
    /// script is no digit here).
    public static func digits(_ typed: String) -> String? {
        let kept = typed.unicodeScalars.filter { !$0.properties.isWhitespace }
        guard kept.count == 4, kept.allSatisfy({ (0x30...0x39).contains($0.value) }) else { return nil }
        return String(String.UnicodeScalarView(kept))
    }
}

// ----------------------------------------------------------------------------------------------- the link rule

/// **The link rule of a shared chat** (agent-sharing-spec.md 6.2): a link in a text of the other fleet opens only when it
/// is `http` or `https` with a host and no user part, and the chat shows its full address in place of other words (the
/// view's half). Today's chat opens any address behind any words (`MessageBlock.inline`), which a shared chat must not.
public enum SharedChatLinks {
    public static func opens(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return false }
        return parts.user == nil && parts.password == nil
    }
}
