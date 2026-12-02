import Foundation
import Testing
@testable import FleetCore

/// Protects `ChatQuote` excerpt normalization, Markdown composition, key-guard text extraction and send limits.
struct ChatQuotesTests {
    @Test func emptyOrWhitespaceExcerptMakesNoQuote() {
        #expect(ChatQuote.make(quote: "") == nil)
        #expect(ChatQuote.make(quote: "   \n\t  ") == nil)
        let built = ChatQuote.make(quote: "  Line one\n\n  line\ttwo  ", reply: "  Keep it short  ")
        #expect(built?.quote == "Line one line two")
        #expect(built?.reply == "Keep it short")
    }

    @Test func composePairsSingleQuoteOnlyWithMainMessage() {
        let q = ChatQuote(quote: "default to annual billing")
        #expect(ChatQuote.compose([q], message: "  Keep monthly as default  ")
                == "> default to annual billing\nKeep monthly as default")
    }

    @Test func composeStacksMultipleQuotesWithRepliesAndOverallMessage() {
        let q1 = ChatQuote(quote: "default to annual billing", reply: "Keep monthly as default.")
        let q2 = ChatQuote(quote: "send on Thursday at 10:00", reply: "Move to Tuesday morning.")
        let composed = ChatQuote.compose([q1, q2], message: "Point 3 looks good.")
        #expect(composed == """
            > default to annual billing
            Keep monthly as default.

            > send on Thursday at 10:00
            Move to Tuesday morning.

            Point 3 looks good.
            """)
        let blocks = MessageBlock.parse(composed)
        #expect(blocks.map(\.kind) == [.quote, .paragraph, .quote, .paragraph, .paragraph])
        #expect(blocks[0].text == "default to annual billing")
        #expect(blocks[1].text == "Keep monthly as default.")
        #expect(blocks[2].text == "send on Thursday at 10:00")
        #expect(blocks[3].text == "Move to Tuesday morning.")
        #expect(blocks[4].text == "Point 3 looks good.")
    }

    @Test func composeAllowsSendingChipsWithoutOverallMessage() {
        let q = ChatQuote(quote: "keep legacy banner for 30 days", reply: "Make it 14 days instead.")
        #expect(ChatQuote.compose([q], message: "   ") == "> keep legacy banner for 30 days\nMake it 14 days instead.")
        #expect(ChatQuote.canSend(quotes: [q], message: ""))
        #expect(!ChatQuote.canSend(quotes: [], message: "   "))
        #expect(ChatQuote.canSend(quotes: [], message: "", filesCount: 1))
    }

    @Test func composePreservesMultilineInlineReplyAsOneParagraph() {
        let q = ChatQuote(quote: "Pricing toggle", reply: "Line one\nLine two")
        let composed = ChatQuote.compose([q], message: "")
        let blocks = MessageBlock.parse(composed)
        #expect(blocks.map(\.kind) == [.quote, .paragraph])
        #expect(blocks[1].text == "Line one\nLine two")
    }

    @Test func ownerTypedTextChecksInlineRepliesAndIgnoresQuotedAgentWords() {
        let secret = "sk-ant-api03-1234567890abcdef1234567890abcdef"
        let fromAgent = ChatQuote(quote: "Example key \(secret)", reply: "Looks good")
        #expect(!KeyInText.contains(ChatQuote.ownerTypedText([fromAgent], message: "")))

        let typedInInline = ChatQuote(quote: "Paste the key", reply: "Use \(secret)")
        #expect(KeyInText.contains(ChatQuote.ownerTypedText([typedInInline], message: "")))
    }

    @Test func composeRespectsCharacterLimit() {
        let big = ChatQuote(quote: String(repeating: "a", count: 3_995), reply: "12345")
        #expect(ChatQuote.exceedsLimit(quotes: [big], message: "", limit: 4_000))
        #expect(!ChatQuote.canSend(quotes: [big], message: "", limit: 4_000))
        #expect(ChatQuote.canSend(quotes: [big], message: "", limit: 16_000))
    }
}
