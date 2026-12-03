import Foundation

/// **The two agent apps that a prompt of the app can open with "Do it"** (the owner, 27 November 2026: "we could also
/// show some icons for claude code or codex with "Do it" and send a do it prompt to teh codex/claude apps on the
/// computer (we can detect if installed and only show if they are)", and his "Yes, build it" of 28 November 2026 to
/// their picture). The order of the cases is the order of their icons, after the copy icon. The raw value is the name
/// of the app's logo (`ProviderLogo`).
public enum DoItApp: String, CaseIterable, Sendable {
    case claude, codex

    /// The app's bundle identifier, which tells whether the app is on this Mac. On a Mac the Codex app can have the
    /// name "ChatGPT": its identifier stays `com.openai.codex`.
    public var bundleIdentifier: String {
        switch self {
        case .claude: "com.anthropic.claudefordesktop"
        case .codex: "com.openai.codex"
        }
    }
}

/// **The link that puts a prompt into a new session of an agent app**, and what a press does when the prompt is too
/// long for one. Nothing is sent: the app shows the prompt in its box, and the owner presses Send.
///
/// - Claude: `claude://code/new?q=<prompt>` opens a new Claude Code session with the prompt in its box.
/// - Codex: `codex://threads/new?prompt=<prompt>` opens a new chat with the prompt in its box.
///
/// The links name no folder (`folder`, `path`): the Claude app asks the owner to confirm each folder that a link
/// gives, and a request has no folder of its own. The prompt is one query value, percent-encoded byte for byte: each
/// character but the unreserved ones of RFC 3986 (letters, digits, `-`, `.`, `_`, `~`), so `+` reaches the app as `+`
/// and not as a space, and `&`, `#` and `=` cannot end the value.
///
/// **A prompt over `longest` UTF-16 units** (14,336: the Claude app cuts its `q` there, as its JavaScript counts a
/// string; the same limit for both apps) does not go in the link: the press copies it, and opens the app with an
/// empty box (`claude://code/new` with no `q`; the Codex app itself, because its `threads/new` needs a parameter).
public enum DoItLink {
    public static let longest = 14_336

    /// What a press of an app's icon does.
    public enum Press: Equatable, Sendable {
        /// Open this link: the app shows the prompt in its box.
        case open(URL)
        /// Copy the prompt, then open this link with an empty box; nil: open the app itself.
        case copyThenOpen(URL?)
    }

    public static func press(_ app: DoItApp, prompt: String) -> Press {
        let empty: URL? = switch app {
        case .claude: URL(string: "claude://code/new")
        case .codex: nil
        }
        guard prompt.utf16.count <= longest else { return .copyThenOpen(empty) }
        let start = switch app {
        case .claude: "claude://code/new?q="
        case .codex: "codex://threads/new?prompt="
        }
        guard let link = URL(string: start + value(prompt)) else { return .copyThenOpen(empty) }
        return .open(link)
    }

    /// The text as one query value: each UTF-8 byte that is not unreserved becomes `%` and two capital hex digits.
    static func value(_ text: String) -> String {
        let hex = Array("0123456789ABCDEF")
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"),
                 UInt8(ascii: "~"):
                out.append(Character(Unicode.Scalar(byte)))
            default:
                out.append("%")
                out.append(hex[Int(byte >> 4)])
                out.append(hex[Int(byte & 0x0F)])
            }
        }
        return out
    }
}
