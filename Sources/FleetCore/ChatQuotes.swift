import Foundation

/// **One quoted excerpt from an agent's reply and the owner's inline reply to it** (owner's approval of 2 December 2026:
/// `~/dev/founderizer-plans/chat-quote-reply-2026-12-02/answers/`).
///
/// The owner highlights part of a reply, presses **Quote**, types an optional inline reply beside the highlight and
/// presses Return: both land as a compact chip inside the composer capsule. One message can hold several chips before
/// it goes; at send time `compose(_:message:)` serializes them into clean Markdown blockquotes so the hub, every agent
/// runtime, task threads, chat history and every client render and understand them with no wire change.
public struct ChatQuote: Identifiable, Equatable, Sendable, Codable {
    public let id: UUID
    /// The selected excerpt, normalized to one clean line so Markdown block syntax never splits a single quote.
    public let quote: String
    /// The owner's inline reply to this excerpt; empty when they quoted without typing an inline note.
    public var reply: String

    public init(id: UUID = UUID(), quote: String, reply: String = "") {
        self.id = id
        self.quote = Self.normalizeExcerpt(quote)
        self.reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Creates a quote when `quote` holds visible characters; returns nil for empty or whitespace-only selections.
    public static func make(id: UUID = UUID(), quote: String, reply: String = "") -> ChatQuote? {
        let clean = normalizeExcerpt(quote)
        guard !clean.isEmpty else { return nil }
        return ChatQuote(id: id, quote: clean, reply: reply)
    }

    /// Collapses internal line breaks and repeated whitespace into single spaces so one highlighted passage always
    /// stays one `> …` block and one compact chip line.
    public static func normalizeExcerpt(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Composes staged quote chips and the main composer's message into the final Markdown text sent to the hub.
    ///
    /// - With no quotes, returns the trimmed `message` unchanged.
    /// - With one quote-only chip (empty inline reply) and a main message, pairs them directly (`> quote\nmessage`).
    /// - Otherwise pairs each quote with its inline reply (`> quote\nreply`), separates entries by a blank line, and
    ///   appends any non-empty overall `message` after a blank line.
    public static func compose(_ quotes: [ChatQuote], message: String) -> String {
        let overall = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = quotes.filter { !$0.quote.isEmpty }
        guard !valid.isEmpty else { return overall }
        if valid.count == 1, valid[0].reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !overall.isEmpty {
            return "> \(valid[0].quote)\n\(overall)"
        }
        let blocks = valid.map { item -> String in
            let note = item.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            return note.isEmpty ? "> \(item.quote)" : "> \(item.quote)\n\(note)"
        }
        let body = blocks.joined(separator: "\n\n")
        return overall.isEmpty ? body : "\(body)\n\n\(overall)"
    }

    /// The words that the owner typed themselves (inline replies plus the main message), without quoted agent text.
    /// Used by the pasted/typed key guard (`KeyInText`) so a secret typed in an inline reply is still caught without
    /// falsely firing on words quoted from an agent's reply.
    public static func ownerTypedText(_ quotes: [ChatQuote], message: String) -> String {
        var parts = quotes.map { $0.reply.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let overall = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !overall.isEmpty { parts.append(overall) }
        return parts.joined(separator: "\n")
    }

    /// Whether a composer holding `quotes`, `message` and `filesCount` ready files can send within `limit` characters.
    public static func canSend(quotes: [ChatQuote], message: String, filesCount: Int = 0, limit: Int = 16_000) -> Bool {
        let composed = compose(quotes, message: message)
        return composed.count <= limit && (!composed.isEmpty || filesCount > 0)
    }

    /// Whether the composed message exceeds the hub's character limit (`16_000` for chats, `4_000` for task guidance).
    public static func exceedsLimit(quotes: [ChatQuote], message: String, limit: Int = 16_000) -> Bool {
        compose(quotes, message: message).count > limit
    }
}
