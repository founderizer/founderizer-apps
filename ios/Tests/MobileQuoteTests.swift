import FleetCore
import Foundation
import Testing
@testable import FleetMobile

/// Protects iPhone `MobileStore` staged quote chips (isolation per agent, inline edit, removal, composed send, and
/// key-hold protection on inline replies).
@Suite(.serialized, .sharedPhoneState)
@MainActor struct MobileQuoteTests {
    @Test func stagedQuotesStayIsolatedPerAgentAndComposeOnSend() async throws {
        let store = MobileStore()
        store.startSample()
        defer { store.leaveSample() }
        await store.refresh()

        let q1 = try #require(ChatQuote.make(quote: "default to annual billing", reply: "Keep monthly"))
        let q2 = try #require(ChatQuote.make(quote: "send on Thursday", reply: "Move to Tuesday"))
        let other = try #require(ChatQuote.make(quote: "other agent text", reply: "Note"))

        store.addQuote(q1, to: "wren")
        store.addQuote(q2, to: "wren")
        store.addQuote(other, to: "theo")

        #expect(store.quotes(for: "wren").count == 2)
        #expect(store.quotes(for: "theo").count == 1)

        store.updateQuote(q1.id, reply: "  Keep monthly as default  ", in: "wren")
        #expect(store.quotes(for: "wren").first?.reply == "Keep monthly as default")

        store.removeQuote(q2.id, in: "wren")
        #expect(store.quotes(for: "wren").map(\.id) == [q1.id])

        store.setDraft("Ship it.", for: "wren")
        let hold = await store.send(to: "wren")
        #expect(hold == nil)
        #expect(store.pending?.text == "> default to annual billing\nKeep monthly as default\n\nShip it.")
        #expect(store.quotes(for: "wren").isEmpty)
        #expect(store.draft(for: "wren").isEmpty)
        #expect(store.quotes(for: "theo").count == 1)
    }

    @Test func keyTypedInInlineQuoteReplyIsHeldBeforeSending() async throws {
        let store = MobileStore()
        store.startSample()
        defer { store.leaveSample() }
        await store.refresh()

        let secret = "sk-ant-api03-1234567890abcdef1234567890abcdef"
        let quote = try #require(ChatQuote.make(quote: "Paste key", reply: "Use \(secret)"))
        store.addQuote(quote, to: "wren")

        let hold = await store.send(to: "wren")
        #expect(hold != nil)
        #expect(store.quotes(for: "wren").count == 1)
    }
}
