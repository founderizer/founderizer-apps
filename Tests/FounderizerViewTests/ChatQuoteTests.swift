import Foundation
import FleetCore
import Testing
@testable import Founderizer

/// Protects staged quote chip management in `FleetStore` (isolation per composer, inline edit, removal) and
/// `MessageText(inBubble: true)` parsing of composed quote-plus-reply messages.
@MainActor struct ChatQuoteTests {
    @Test func stagedQuotesStayIsolatedPerComposerAndSupportEditAndRemove() async throws {
        struct Seen: Sendable {
            let chatCount, taskCount: Int
            let editedReply: String?
            let remainingIDs: [UUID]
            let q1ID: UUID
            let clearedEmpty: Bool
            let finalTaskCount: Int
        }
        let (seen, _) = try await ViewHost.onMainLoop { () throws -> Seen in
            let store = FleetStore()
            let chatKey = FleetStore.stageKey(agent: "atlas")
            let taskKey = FleetStore.stageKey(task: 42, database: "db-1")

            let q1 = try #require(ChatQuote.make(quote: "default to annual billing", reply: "Keep monthly"))
            let q2 = try #require(ChatQuote.make(quote: "send on Thursday", reply: "Move to Tuesday"))
            let taskQuote = try #require(ChatQuote.make(quote: "legacy banner", reply: "Hide it"))

            store.addQuote(q1, to: chatKey)
            store.addQuote(q2, to: chatKey)
            store.addQuote(taskQuote, to: taskKey)

            let chatCount = store.quotes(for: chatKey).count
            let taskCount = store.quotes(for: taskKey).count

            store.updateQuote(q1.id, reply: "  Keep monthly as default  ", in: chatKey)
            let editedReply = store.quotes(for: chatKey).first?.reply

            store.removeQuote(q2.id, in: chatKey)
            let remainingIDs = store.quotes(for: chatKey).map(\.id)

            store.clearQuotes(for: chatKey)
            return Seen(
                chatCount: chatCount,
                taskCount: taskCount,
                editedReply: editedReply,
                remainingIDs: remainingIDs,
                q1ID: q1.id,
                clearedEmpty: store.quotes(for: chatKey).isEmpty,
                finalTaskCount: store.quotes(for: taskKey).count
            )
        }

        #expect(seen.chatCount == 2)
        #expect(seen.taskCount == 1)
        #expect(seen.editedReply == "Keep monthly as default")
        #expect(seen.remainingIDs == [seen.q1ID])
        #expect(seen.clearedEmpty)
        #expect(seen.finalTaskCount == 1)
    }

    @Test func ownerBubbleParsesComposedQuotesAndRepliesIntoBlocks() throws {
        let q1 = try #require(ChatQuote.make(quote: "Pricing toggle", reply: "Default to monthly"))
        let q2 = try #require(ChatQuote.make(quote: "Email sequence", reply: "Send Tuesday"))
        let composed = ChatQuote.compose([q1, q2], message: "Go ahead with staging.")

        let view = MessageText(text: composed, chat: true, asWritten: true, inBubble: true)
        #expect(view.blocks.map(\.kind) == [.quote, .paragraph, .quote, .paragraph, .paragraph])
        #expect(view.blocks[0].text == "Pricing toggle")
        #expect(view.blocks[1].text == "Default to monthly")
        #expect(view.blocks[2].text == "Email sequence")
        #expect(view.blocks[3].text == "Send Tuesday")
        #expect(view.blocks[4].text == "Go ahead with staging.")
    }
}
