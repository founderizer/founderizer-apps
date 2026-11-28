import FleetCore
import Foundation
import Testing
@testable import Founderizer

/// **A press of Give on a card for a key signs that key's grant, for the card's agent at the card's level, and no other
/// press signs one** (card-give-owner-key-design.md): the hub gives a key only while the central vault holds the
/// owner's signed grant of it (`need_give_unsigned`), so the Mac signs it before the press (`GrantSigning.cardGive`).
@Suite struct CardKeyGiveTests {
    private static let key = "bws://21111111-2222-4333-8444-55555555555b"

    private static func need(_ give: [String: Any]?) throws -> OwnerNeed {
        let row: [String: Any] = ["id": 7, "title": "Let Nova use STRIPE_KEY", "why": "It refunds orders.", "todo": "",
                                  "raised": 1_800_000_000, "by": "manager", "give": give ?? NSNull()]
        return try JSONDecoder().decode(OwnerNeed.self, from: JSONSerialization.data(withJSONObject: row))
    }

    /// The bugs that this catches: a press of No that signs the grant, so the vault seals the key that the owner
    /// refused; a Give of a mailbox or a repository that signs a key; a statement for the whole resource id
    /// (`secret:bws://...`), which the vault names no key by, or for a level or an agent that the card does not give.
    @Test func onlyThePressOfGiveOnAKeyCardSignsAndItSignsThatKeyForThatAgent() throws {
        let use = try Self.need(["agent": "nova", "level": "use", "repos": [String](), "resources": ["secret:\(Self.key)"]])
        let signed = GrantSigning.cardKey(use, choice: 0)
        #expect(signed?.login == Self.key && signed?.level == .use && signed?.agent == "nova")
        #expect(GrantSigning.cardKey(use, choice: 1) == nil)
        let read = try Self.need(["agent": "nova", "level": "read", "repos": [String](),
                                  "resources": ["secret:\(Self.key)"]])
        #expect(GrantSigning.cardKey(read, choice: 0)?.level == .read)
        let others: [[String: Any]?] = [
            ["agent": "nova", "level": "read", "repos": [String](), "resources": ["gmail:support@shop.test"]],
            ["agent": "nova", "level": "write", "repos": ["acme/web"]],
            ["agent": "nova", "level": "admin", "repos": [String](), "resources": ["secret:\(Self.key)"]],
            nil]
        for other in others {
            #expect(GrantSigning.cardKey(try Self.need(other), choice: 0) == nil)
        }
    }
}
